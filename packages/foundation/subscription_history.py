"""Member-scoped feed history. Network discovery runs outside SQLite transactions."""
from datetime import datetime, timezone
import json
import re
import sqlite3
from urllib.parse import parse_qs, urlsplit

from .subscription_sources import address, limited, manage
from .workspace import Problem, fingerprint, require

SCHEMA = """
CREATE TABLE IF NOT EXISTS feed_rules(
    source TEXT PRIMARY KEY, minutes INTEGER NOT NULL, collect INTEGER NOT NULL, due INTEGER NOT NULL,
    revision INTEGER NOT NULL, enabled_at INTEGER NOT NULL, outcome TEXT DEFAULT '', queued INTEGER DEFAULT 0);
CREATE INDEX IF NOT EXISTS feed_due ON feed_rules(due) WHERE minutes>0;
CREATE TABLE IF NOT EXISTS feed_single(owner TEXT,source TEXT PRIMARY KEY,kind TEXT,UNIQUE(owner,kind));
CREATE TABLE IF NOT EXISTS feed_checks(
    source TEXT PRIMARY KEY, checked INTEGER NOT NULL, error TEXT NOT NULL, generation INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS feed_items(
    source TEXT, id TEXT, guid TEXT, title TEXT, url TEXT, published TEXT, video TEXT,
    initial TEXT, PRIMARY KEY(source,id));
CREATE TABLE IF NOT EXISTS feed_audio(
    source TEXT, id TEXT, audio TEXT NOT NULL, captions TEXT NOT NULL, form TEXT NOT NULL,
    duration INTEGER NOT NULL, page TEXT NOT NULL, PRIMARY KEY(source,id));
CREATE INDEX IF NOT EXISTS feed_guid ON feed_items(source,guid);
CREATE TABLE IF NOT EXISTS feed_guid_aliases(
    source TEXT, id TEXT, guid TEXT, PRIMARY KEY(source,id,guid));
CREATE INDEX IF NOT EXISTS feed_alias_lookup ON feed_guid_aliases(source,guid);
CREATE TRIGGER IF NOT EXISTS remember_feed_guid BEFORE UPDATE OF guid ON feed_items
WHEN OLD.video='' AND OLD.guid<>'' AND OLD.guid<>NEW.guid BEGIN
    INSERT INTO feed_guid_aliases VALUES(OLD.source,OLD.id,OLD.guid) ON CONFLICT DO NOTHING;
END;
CREATE TRIGGER IF NOT EXISTS forget_feed_guids AFTER DELETE ON feed_items BEGIN
    DELETE FROM feed_guid_aliases WHERE source=OLD.source AND id=OLD.id;
END;
CREATE TABLE IF NOT EXISTS feed_reuploads(
    source TEXT, id TEXT, first_id TEXT NOT NULL, PRIMARY KEY(source,id));
CREATE TRIGGER IF NOT EXISTS forget_reupload AFTER DELETE ON feed_items BEGIN
    DELETE FROM feed_reuploads WHERE source=OLD.source AND id=OLD.id;
END;
-- Playlists that were once read to their end. What turns up there later is new.
CREATE TABLE IF NOT EXISTS feed_whole(source TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS feed_history(
    owner TEXT, id TEXT, ignored INTEGER DEFAULT 0, document TEXT DEFAULT '', failed INTEGER DEFAULT 0,
    PRIMARY KEY(owner,id));
-- The article address that a document names in its first lines, for the text it has since that revision.
-- If header_item changes, give this table a new name.
CREATE TABLE IF NOT EXISTS doc_links(doc TEXT PRIMARY KEY, since INTEGER NOT NULL, item TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS feed_plans(
    owner TEXT, id TEXT PRIMARY KEY, created INTEGER, version TEXT, changes TEXT,
    confirmed INTEGER DEFAULT 0, receipt TEXT);
"""

# Feeds often list an item some time after its stated publication time.
LATE = 7 * 86400
# Sources whose discovery outlived the request that started it. Process memory only.
CHECKING = set()
# Channels whose list could not be read to its end the last time it was asked for. Process memory only.
PARTIAL = set()
# A feed that invents new entries at every check must not fill the disk. The oldest records go first.
ITEMS_KEPT = 20_000


def video_id(url):
    parts = urlsplit(url)
    host = parts.hostname
    path = parts.path.strip("/").split("/")
    if host == "youtu.be":
        key = path[0]
    elif host in {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"}:
        if path == ["watch"]:
            key = parse_qs(parts.query).get("v", [""])[0]
        elif len(path) == 2 and path[0] in ("shorts", "live", "embed"):
            key = path[1]
        else:
            return ""
    else:
        return ""
    return key if re.fullmatch(r"[A-Za-z0-9_-]{11}", key) else ""


def identity(url):
    video = video_id(url)
    return ("yt:" + video if video else "url:" + fingerprint(url)), video


def timestamp(value):
    try:
        date = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if date.tzinfo is None:
            date = date.replace(tzinfo=timezone.utc)
        return int(date.timestamp())
    except (OverflowError, ValueError, OSError):
        return None


def header_item(header):
    """Identify an article from its explicit source line. A mention in a paragraph isn't evidence."""
    if header.startswith("---\n"):
        header = header[4:].partition("\n---")[0]
    else:
        header = header.split("\n", 1)[0]
    match = re.search(r'''(?im)^(?:链接|原文链接|url|source_url|link)[:：]\s*["']?(https?://[^\s"'<>]+)''', header)
    if match:
        try:
            return identity(address({"url": match[1].split("#")[0]}))[0]
        except Problem:
            pass
    return ""


def library(c, owner):
    found = {}
    # Of two articles with one address the one written last counts.
    # An older version of the service may have replaced the text without noting its address. Then the text decides.
    for row in c.execute("""SELECT d.id,l.item,CASE WHEN l.item IS NULL THEN substr(d.body,1,4096) END AS header
                            FROM docs d LEFT JOIN doc_texts t ON t.doc=d.id
                            LEFT JOIN doc_links l ON l.doc=d.id AND l.since=t.since WHERE d.owner=? ORDER BY d.rowid""", (owner,)):
        key = header_item(row["header"]) if row["item"] is None else row["item"]
        if key:
            found[key] = row["id"]
    return found


def remember_link(c, doc, body):
    """Called for every new text, after `reading.text_replaced`. Like substr in SQLite, this ends at a NUL."""
    c.execute("INSERT OR REPLACE INTO doc_links SELECT doc,since,? FROM doc_texts WHERE doc=?", (header_item(body[:4096].partition("\0")[0]), doc))


def initialize(c):
    for row in c.execute("""SELECT doc FROM doc_texts t WHERE NOT EXISTS (
                            SELECT 1 FROM doc_links WHERE doc=t.doc AND since=t.since)""").fetchall():
        for text in c.execute("SELECT substr(body,1,4096) FROM docs WHERE id=?", (row["doc"],)).fetchall():
            remember_link(c, row["doc"], text[0])


def jobs(c, owner):
    from .reading import filled
    result = {}
    rank = {"failed": 0, "processing": 1, "collected": 2}
    for row in c.execute(f"SELECT id,state,payload,{filled('transcript')} AS written FROM jobs WHERE owner=? ORDER BY rowid", (owner,)):
        payload = json.loads(row["payload"])
        key = payload.get("episode") or "yt:" + payload["video"]
        state = row["state"]
        status = ("collected" if state == "done" else "failed" if state in ("failed","cancelled")
                  else "processing")
        if key not in result or rank[status] >= rank[result[key][0]]:
            # A podcast that brought nothing can be chosen again, with other permissions or for the text of its page.
            result[key] = status, "" if status == "failed" and "episode" in payload and not row["written"] else row["id"]
    return result


def clip(c, owner, data):
    urls = data.get("urls")
    require(set(data) == {"urls"} and type(urls) is list and 0 < len(urls) <= 100)
    keys = []
    for raw in urls:
        url = address({"url":raw})
        key, video = identity(url)
        keys.append(key)
        kind = "podcast" if video else "info"
        c.execute("INSERT OR IGNORE INTO feed_single VALUES(?,?,?)", (owner, "single-" + fingerprint(owner+kind),kind))
        source = c.execute("SELECT source FROM feed_single WHERE owner=? AND kind=?",(owner,kind)).fetchone()[0]
        c.execute("INSERT OR IGNORE INTO feed_items VALUES(?,?,?,?,?,?,?,?)",
                  (source,key,"",url[:500],url,"",video,"unknown"))
    return list(dict.fromkeys(keys))


# Where the entries of a member come from. Only podcasts have episodes: an article may also carry a sound file.
_MEDIA = """feed_audio a JOIN (SELECT id FROM subscription_sources WHERE owner=? AND active AND kind='podcast'
                               UNION ALL SELECT source FROM feed_single WHERE owner=?) s ON s.id=a.source"""


def media(c, owner, key):
    """The addresses of an episode that has no YouTube number. Two sources may each know a part."""
    rows = c.execute(f"SELECT a.* FROM {_MEDIA} WHERE a.id=? ORDER BY a.source", (owner, owner, key)).fetchall()
    if not rows:
        return None
    text = next((row for row in rows if row["captions"]), rows[0])
    return dict(audio=next((row["audio"] for row in rows if row["audio"]), ""), captions=text["captions"], form=text["form"],
                duration=max(row["duration"] for row in rows), page=next((row["page"] for row in rows if row["page"]), ""))


def title_of(c, owner, key):
    """The title in the member's own sources. Another member's feed may name the same address differently."""
    row = c.execute(f"SELECT i.title FROM {_MEDIA} JOIN feed_items i ON i.source=a.source AND i.id=a.id WHERE a.id=? ORDER BY a.source",
                    (owner, owner, key)).fetchone()
    return row["title"] if row else ""


def is_episode(item, changes):
    """Whether this entry becomes a task. A podcast without permission to listen gives the text of its page instead."""
    return bool(item["video"] or changes.get("podcasts") and (item.get("captions") or item.get("audio") and changes["allowAudio"]))


def request(item):
    return dict(video=item["video"]) if item["video"] else dict(video="", episode=item["id"])


def inbox(c, owner, space):
    sources = manage(c, "subscription_sources", owner, {})["sources"]
    for row in c.execute("SELECT source,kind FROM feed_single WHERE owner=? ORDER BY kind", (owner,)):
        sources.append(dict(id=row["source"],kind=row["kind"],group="单次收录",name="单次收录 · "+
                            ("播客" if row["kind"]=="podcast" else "信息"),url="",revision=1,meeting=False))
    from .automation import describe
    checks = []
    for source in sources:
        if not source["id"].startswith("single-"):
            source.update(describe(c,source["id"]))
        row = c.execute("SELECT * FROM feed_checks WHERE source=?", (source["id"],)).fetchone()
        checks.append(row["generation"] if row else 0)
        source["generation"] = checks[-1]
        source["limited"] = limited(source["url"])
        source.update(checked=row["checked"] if row else 0, error=row["error"] if row else "")
    history = {row["id"]: row for row in c.execute("SELECT * FROM feed_history WHERE owner=?", (owner,))}
    documents = library(c, owner)
    tasks = jobs(c, owner)
    items = {}
    # Only the worker of this server can fetch from a podcast.
    sound = {row["id"]: row for row in c.execute(f"SELECT a.id,max(a.audio!='') AS audio,max(a.captions!='') AS captions FROM {_MEDIA} GROUP BY a.id",
                                                 (owner, owner))} if space.enabled and space.own_models else {}
    rows = c.execute("""SELECT i.* FROM feed_items i JOIN
                        (SELECT id,kind,url FROM subscription_sources WHERE owner=? AND active
                         UNION ALL SELECT source,kind,'' FROM feed_single WHERE owner=?) s
                        ON i.source=s.id
                        ORDER BY (i.video<>'' AND s.kind='podcast') DESC,
                                 i.published DESC, (s.url=''), s.url, i.id""", (owner,owner))
    for row in rows:
        key = row["id"]
        if key in items:
            continue
        record = history.get(key, {})
        doc = (record["document"] if record else "") or documents.get(key, "")
        state, job = tasks.get(key, (row["initial"], ""))
        if doc:
            state = "collected"
        elif state not in ("collected", "processing") and record:
            if record["ignored"]:
                state = "ignored"
            elif record["failed"]:
                state = "failed"
        items[key] = dict(id=key, source=row["source"], url=row["url"], video=row["video"],
                          title=row["title"], published=row["published"], state=state, job=job, document=doc)
        if key in sound and not row["video"]:
            items[key].update(audio=bool(sound[key]["audio"]) and space.listening, captions=bool(sound[key]["captions"]))
    # Collapse only the presentation. History, receipts and in-flight jobs keep their video IDs.
    groups = {}
    for source, key, first in c.execute("""SELECT r.source,r.id,r.first_id FROM feed_reuploads r
        JOIN subscription_sources s ON s.id=r.source WHERE s.owner=? AND s.active AND s.kind='podcast'""", (owner,)):
        if key in items and items[key]["source"] == source:
            groups.setdefault((source, first), []).append(key)
    rank = {"collected": 0, "processing": 1, "ignored": 2, "failed": 3}
    for (_, first), group in groups.items():
        winner = min(group, key=lambda key: (rank.get(items[key]["state"], 4), key != first, key))
        for key in group:
            if key != winner and items[key]["state"] not in ("processing", "collected"):
                del items[key]
    result = dict(sources=sources, items=sorted(items.values(), key=lambda item: item["published"], reverse=True), service=space.mode, episode=space.enabled)
    result["version"] = fingerprint(json.dumps([checks, result], sort_keys=True))
    # Progress is not part of the version: a plan stays valid until results are recorded.
    result["checking"] = [source["id"] for source in sources if source["id"] in CHECKING]
    result["partial"] = [source["id"] for source in sources if source["id"] in PARTIAL]
    return result


def check_targets(snapshot, data):
    ids = data.get("ids")
    require(set(data) == {"ids"} and type(ids) is list and 0 < len(ids) <= 500
            and all(isinstance(key, str) for key in ids) and len(set(ids)) == len(ids))
    by_id = {source["id"]: source for source in snapshot["sources"]}
    require(all(key in by_id for key in ids), 404, "source_not_found")
    return [by_id[key] for key in ids if not key.startswith("single-")]


def same_entry(c, source, keys, guid, title):
    """Pick the stored entry among those that share a page. Without this every check would add the item again."""
    title = " ".join(title.split())[:500]
    stored = [row for row in c.execute("SELECT id,guid,title FROM feed_items WHERE source=? AND video='' ORDER BY rowid", (source,))
              if row["id"] in keys]
    found = [row["id"] for row in stored if guid and row["guid"] == guid] or [
        row["id"] for row in stored if row["title"] == title and not (guid and row["guid"])]
    return set(found[:1])


def ingest(c, target, rows, now):
    source = target["id"]
    # The state only applies to items this source has not listed before.
    boundary = enabled = dict(target).get("enabled_at", 0)
    if target["checked"]:
        boundary = target["checked"] - LATE
        if enabled:
            boundary = min(boundary, enabled)
    whole_before = bool(c.execute("SELECT 1 FROM feed_whole WHERE source=?", (source,)).fetchone())
    accepted = 0
    previous = None
    first = None
    # Reserve current links before resolving moves, independent of feed order.
    links = {}
    occupied = set()
    for key, url in c.execute("SELECT id,url FROM feed_items WHERE source=? AND video=''", (source,)):
        occupied.add(key)
        links.setdefault(url, set()).add(key)
    batch = []
    guid_links = {}
    reserved = set()
    videos = set()
    pairs = []
    for position, item in enumerate(rows):
        try:
            url = address({"url": item["url"].partition("#")[0]})
        except Problem:
            continue
        own = item.get("identity")
        if not own and item.get("audio") and len(links.get(url, ())) > 1:
            # The show gave one page to several episodes before. A single one of them no longer shows that in the feed.
            own = item["audio"]
        try:
            key, video = identity(address({"url": own.partition("#")[0]}) if own else url)
        except Problem:
            continue
        guid = item.get("guid") or ""
        if len(guid) > 2048:
            guid = ""  # A shared prefix is not an identity.
        current = set()
        if video:
            videos.add(key)
        else:
            # Shared podcast pages use an explicit audio identity.
            current = ({key} if key in occupied else set()) if own else links.get(url, set())
            if own and not current and not item.get("identity"):
                # Its sound moved. Look for it by its mark among the entries of this page.
                current = same_entry(c, source, links.get(url, set()), guid, item["title"])
            if len(current) > 1:
                current = same_entry(c, source, current, guid, item["title"])
            reserved.update(current)
            if guid:
                guid_links.setdefault(guid, set()).add((url, key))
        batch.append((position, item, url, key, video, guid, current))

    last_position = -2
    resolved = {}
    for position, item, url, key, video, guid, current in batch:
        prior_signature = previous if position == last_position + 1 else None
        previous = None
        last_position = position
        if not video:
            link = (url, key)
            if link in resolved:
                key = resolved[link]
            elif len(current) == 1:
                key = next(iter(current))
            else:
                matches = []
                if not current and guid and len(guid_links[guid]) == 1:
                    matches = c.execute("""SELECT id FROM feed_items WHERE source=? AND guid=? AND video=''
                                           UNION SELECT id FROM feed_guid_aliases WHERE source=? AND guid=?
                                           LIMIT 2""", (source, guid, source, guid)).fetchall()
                if len(matches) == 1 and matches[0]["id"] not in reserved:
                    key = matches[0]["id"]
                else:
                    # A moved item's original URL hash can still be occupied.
                    while key in occupied:
                        key = "url:" + fingerprint(key + url)
            resolved[link] = key
            occupied.add(key)
            reserved.add(key)
        published = (item.get("published") or "")[:80]
        if "track" in item and not published:
            # An agenda does not say when the recording came. What it did not list before came since the last check.
            prior = c.execute("SELECT published FROM feed_items WHERE source=? AND id=?", (source, key)).fetchone()
            published = prior["published"] if prior else datetime.fromtimestamp(now, timezone.utc).isoformat() if target["checked"] else ""
        if item.get("listed"):
            # The page of a list gives no date. What it did not name before came since it was last read to its end.
            prior = c.execute("SELECT published,url FROM feed_items WHERE source=? AND id=?", (source, key)).fetchone()
            published = prior["published"] if prior else datetime.fromtimestamp(now, timezone.utc).isoformat() if whole_before else ""
            # The feed may have named it as a short one, which its address tells.
            url = prior["url"] if prior else url
        at = timestamp(published)
        if item.get("listed") and not published:
            initial = "backlog"
        elif item.get("listed") and whole_before:
            initial = "new"
        elif at is None or at > now + 300:
            initial = "unknown"
        elif boundary and at > boundary:
            initial = "new"
        else:
            initial = "backlog"
        title = " ".join(item["title"].split())[:500] or url[:500]
        c.execute("""INSERT INTO feed_items VALUES(?,?,?,?,?,?,?,?)
                     ON CONFLICT(source,id) DO UPDATE SET title=excluded.title,url=excluded.url,
                     guid=CASE WHEN excluded.video='' AND excluded.guid<>'' THEN excluded.guid ELSE feed_items.guid END,
                     published=excluded.published""", (source, key, guid, title, url, published, video, initial))
        seconds = item.get("duration")
        if (video and dict(target).get("kind") == "podcast" and "track" not in item
                and type(seconds) is int and seconds > 0 and 0 < len(item["title"].strip()) <= 500):
            previous = (title.lower(), seconds)
            if previous != prior_signature:
                first = key
            else:
                pairs.append((first, key))
        if not video and guid:
            c.execute("DELETE FROM feed_guid_aliases WHERE source=? AND id=? AND guid=?", (source, key, guid))
            c.execute("""DELETE FROM feed_guid_aliases WHERE rowid IN (
                         SELECT rowid FROM feed_guid_aliases WHERE source=? AND id=?
                         ORDER BY rowid DESC LIMIT -1 OFFSET 16)""", (source, key))
        if video and "track" in item:
            c.execute("INSERT OR REPLACE INTO meeting_talks VALUES(?,?,?,?)", (source, video, item["track"][:200], item["number"]))
        if not video and (item.get("audio") or item.get("captions")):
            # The address of the sound may carry the key of a private feed, so it never counts as the page.
            c.execute("INSERT OR REPLACE INTO feed_audio VALUES(?,?,?,?,?,?,?)",
                      (source, key, item.get("audio", ""), item.get("captions", ""), item.get("form", ""), item.get("duration", 0),
                       "" if url == item.get("audio") else url))
        elif not video:
            c.execute("DELETE FROM feed_audio WHERE source=? AND id=?", (source, key))
        accepted += 1
    if len(videos) > 1:
        groups = {}
        for member, leader in c.execute("SELECT id,first_id FROM feed_reuploads WHERE source=?", (source,)):
            groups.setdefault(leader, set()).add(member)
        # A partial feed with only one member gives no evidence of separation.
        for leader, members in groups.items():
            if len(members & videos) >= 2:
                c.execute("DELETE FROM feed_reuploads WHERE source=? AND first_id=?", (source, leader))
        for leader, member in pairs:
            c.executemany("INSERT OR REPLACE INTO feed_reuploads VALUES(?,?,?)",
                          [(source, key, leader) for key in (leader, member)])
    require(not rows or accepted, 400, "invalid_feed")
    if any(item.get("whole") for item in rows):
        c.execute("INSERT OR IGNORE INTO feed_whole VALUES(?)", (source,))
    c.execute("""DELETE FROM feed_items WHERE source=? AND rowid IN (
                 SELECT rowid FROM feed_items WHERE source=? ORDER BY rowid DESC LIMIT -1 OFFSET ?)""",
              (source, source, ITEMS_KEPT))
    c.execute("DELETE FROM feed_audio WHERE source=? AND id NOT IN (SELECT id FROM feed_items WHERE source=?)", (source, source))
    c.execute("DELETE FROM meeting_talks WHERE source=? AND video NOT IN (SELECT video FROM feed_items WHERE source=?)", (source, source))


def record_check(c, target, rows, now, failure="check_failed"):
    error = ""
    if rows is not None:
        from . import investment
        known = investment.known_items(c, target["id"])
        c.execute("SAVEPOINT feed_check")
        try:
            ingest(c, target, rows, now)
            investment.discovered(c, target, known, now)
        except sqlite3.OperationalError:
            # The database is locked or the disk is full. That says nothing about the feed.
            raise
        except Exception as problem:
            # One malformed feed must not hold up the other sources. Keep nothing of a half-read one.
            c.execute("ROLLBACK TO feed_check")
            if not isinstance(problem, Problem):
                print("订阅记录异常", type(problem).__name__, flush=True)
            error = "invalid_feed"
        c.execute("RELEASE feed_check")
    else:
        error = failure
    checked = target["checked"] if error else now
    c.execute("""INSERT INTO feed_checks VALUES(?,?,?,1) ON CONFLICT(source) DO UPDATE SET
                 checked=excluded.checked,error=excluded.error,generation=generation+1""",
              (target["id"], checked, error))
