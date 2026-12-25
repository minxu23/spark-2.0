"""Private source registry. This operation never fetches a URL or edits library files."""
from ipaddress import IPv6Address
import re
from urllib.parse import urlsplit, urlunsplit

from .workspace import Problem, require, string, uid

OPERATIONS = ("subscription_sources", "subscription_save", "subscription_unsubscribe")
# A dead feed, two sites that show their text only after running scripts, and one that answers feeds with
# a verification page. Checked in Spark 1.0 and on 2026-12-22.
UNREADABLE = ("skyfall.dev", "chadnauseam.com", "danielwirtz.com", "venturebeat.com")
# These feeds open, but the sites often refuse to serve the articles.
LIMITED = ("fastcompany.com", "towardsai.net")
FIELDS = 'id, revision, name, kind, url, group_name AS "group"'
# A meeting is a podcast whose talks belong together. Clients that do not know it keep showing a podcast.
SCHEMA = """
CREATE TABLE IF NOT EXISTS meetings(source TEXT PRIMARY KEY);
-- Where a talk stands in the agenda of its meeting.
CREATE TABLE IF NOT EXISTS meeting_talks(
    source TEXT NOT NULL, video TEXT NOT NULL, track TEXT NOT NULL, number INTEGER NOT NULL, PRIMARY KEY(source,video));
CREATE INDEX IF NOT EXISTS talk_places ON meeting_talks(video);
"""


def address(data):
    url = string(data, "url", 2048)
    require("#" not in url and "\\" not in url and url.isprintable()
            and not any(char.isspace() for char in url))
    require(not re.search(r'%(?![0-9a-fA-F]{2})|[<>"^`{|}]', url))
    try:
        parts = urlsplit(url)
        port = parts.port
        host = parts.hostname or ""
        require(parts.scheme == "https" and host and parts.username is None
                and "%" not in host and port != 0 and not parts.netloc.endswith(":"))
        if "[" in parts.netloc:
            require(re.fullmatch(r"\[[0-9a-fA-F:.]+\](?::[0-9]+)?", parts.netloc))
            host = f"[{IPv6Address(host)}]"
        else:
            if not host.isascii():
                encoded = host.encode("idna")
                # Never silently map a Unicode hostname to a different spelling.
                require(encoded.decode("idna") == host)
                host = encoded.decode("ascii")
            host = host.removesuffix(".")
            require(len(host) <= 253 and all(
                re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                for label in host.split(".")))
    except ValueError as error:
        raise Problem(400, "invalid_request") from error
    if port and port != 443:
        host += f":{port}"
    return urlunsplit(("https", host, parts.path or "/", parts.query, ""))


def _belongs(url, sites):
    host = (urlsplit(url).hostname or "").removesuffix(".")
    return any(host == site or host.endswith("." + site) for site in sites)


def readable(url):
    """Refuse a new subscription whose articles cannot be collected. Existing ones stay."""
    require(not _belongs(url, UNREADABLE), 409, "source_unreadable")
    return url


def limited(url):
    return _belongs(url, LIMITED)


def is_meeting(c, key):
    return c.execute("SELECT 1 FROM meetings WHERE source=?", (key,)).fetchone() is not None


def shown(c, row):
    return dict(row, meeting=is_meeting(c, row["id"]))


def _mark(c, owner, key, meeting):
    """Gather the talks of this source as a meeting, or as episodes again. Those already here follow."""
    if meeting:
        c.execute("INSERT OR IGNORE INTO meetings VALUES(?)", (key,))
    else:
        c.execute("DELETE FROM meetings WHERE source=?", (key,))
        c.execute("DELETE FROM meeting_talks WHERE source=?", (key,))
    c.execute("""UPDATE material_labels SET category=? WHERE kind='job' AND category=?
                 AND source=(SELECT name FROM subscription_sources WHERE id=?)
                 AND id IN (SELECT j.id FROM jobs j JOIN feed_items i ON i.source=? AND i.video<>''
                            AND i.video=CASE WHEN json_valid(j.payload) THEN json_extract(j.payload,'$.video') END
                            WHERE j.owner=?)""",
              (*(("会议", "播客") if meeting else ("播客", "会议")), key, key, owner))


def manage(c, op, owner, data):
    if op == "subscription_sources":
        require(not data)
        rows = c.execute(f"SELECT {FIELDS} FROM subscription_sources WHERE owner=? AND active "
                         "ORDER BY group_name, name, id", (owner,))
        return {"sources": [shown(c, row) for row in rows.fetchall()]}

    editing = "id" in data or op == "subscription_unsubscribe"
    if editing:
        key = string(data, "id")
        row = c.execute("SELECT revision,kind FROM subscription_sources WHERE owner=? AND id=? AND active",
                        (owner, key)).fetchone()
        require(row, 404, "source_not_found")
        revision = data.get("revision")
        require(type(revision) is int and revision == row["revision"], 409, "revision_conflict")
        if op == "subscription_unsubscribe":
            require(set(data) == {"id", "revision"})
            c.execute("UPDATE subscription_sources SET active=0, revision=revision+1 WHERE owner=? AND id=?",
                      (owner, key))
            return {"unsubscribed": True}

    name = string(data, "name").strip()
    group = data.get("group", "")
    require(name.isprintable() and isinstance(group, str) and len(group) <= 128 and group.isprintable())
    if editing:
        require(set(data) - {"meeting"} == {"id", "revision", "name", "group"})
        if "meeting" in data:
            require(type(data["meeting"]) is bool and (row["kind"] == "podcast" or not data["meeting"]))
            if data["meeting"] != is_meeting(c, key):
                _mark(c, owner, key, data["meeting"])
        c.execute("UPDATE subscription_sources SET name=?,group_name=?,revision=revision+1 WHERE owner=? AND id=?",
                  (name, group.strip(), owner, key))
    else:
        require(data.keys() <= {"name", "kind", "url", "group", "meeting"})
        kind = data.get("kind")
        require(kind in ("podcast", "info"))
        meeting = data.get("meeting", False)
        require(type(meeting) is bool and (kind == "podcast" or not meeting))
        url = readable(address(data))
        key = uid()
        saved = c.execute("INSERT INTO subscription_sources(id,owner,name,kind,url,group_name) "
                          "VALUES(?,?,?,?,?,?) ON CONFLICT(owner,kind,url) WHERE active DO NOTHING",
                          (key, owner, name, kind, url, group.strip()))
        require(saved.rowcount == 1, 409, "duplicate_source")
        if meeting:
            c.execute("INSERT INTO meetings VALUES(?)", (key,))
    return shown(c, c.execute(f"SELECT {FIELDS} FROM subscription_sources WHERE owner=? AND id=?",
                              (owner, key)).fetchone())
