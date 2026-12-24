"""Member-only review snapshots. All checks and receipts share the workspace transaction."""
import json

from . import reading
from .workspace import Problem, fingerprint, require, string

OPERATIONS = ("review_get", "review_save", "review_delete")
SCHEMA = """
CREATE TABLE IF NOT EXISTS review_sessions(
    member TEXT NOT NULL, id TEXT NOT NULL, version INTEGER NOT NULL,
    confirmed_at INTEGER NOT NULL, snapshot TEXT,
    PRIMARY KEY(member,id));
CREATE TABLE IF NOT EXISTS review_receipts(
    member TEXT NOT NULL, request TEXT NOT NULL, digest TEXT NOT NULL,
    result TEXT NOT NULL, PRIMARY KEY(member,request));
"""


def target(raw):
    require(type(raw) is dict and set(raw) == {"kind", "id"} and raw["kind"] == "session")
    string(raw, "id")
    return raw


def check_sources(db, member, sources, now, *, saving=False, spent=None, least=1, most=20, limit=None, items=None):
    """Return the sources with their present revisions.

    Older clients clear a session only on 404, so a changed text is 404 as well, marked as changed.
    Spent collects how many characters had to be read, so that a list can limit its work.
    Items collects whose each source is and how it is called."""
    require(type(sources) is list and least <= len(sources) <= most)
    args = dict(me=member, guest=False, now=now)
    sections = {}
    for source in sources:
        require(type(source) is dict and set(source) == {"kind", "id", "rev", "section", "paragraph", "quote"})
        section, index = source["section"], source["paragraph"]
        require(section in ("body", "summary") and type(index) is int and index >= 0)
        require(type(source["rev"]) is int and source["rev"] >= 0)
        require(source["kind"] in ("doc", "job"))
        string(source, "quote", 65536)
        key = (source["kind"], string(source, "id"), section)
        if key not in sections:
            item = reading.material(db, args, source, now=now)
            sections[key] = item, reading.paragraphs(item[section])
            if items is not None:
                items[key[:2]] = item["owner"], item["title"]
            if spent is not None:
                spent.append(len(item["body"]) + len(item["summary"]))
                require(limit is None or sum(spent) <= limit, 413, "too_large")
    stale = Problem(409, "revision_conflict") if saving else Problem(404, "not_found", changed=True)
    # Compare only once every source is known to be open. Otherwise a change could hide a lost permission.
    current = []
    for source in sources:
        item, parts = sections[source["kind"], source["id"], source["section"]]
        index = source["paragraph"]
        # Sharing changes the revision, not the text. In an own article other paragraphs may change too.
        known = source["rev"] == item["rev"] or not saving and (
            item["owner"] == member or reading.same_text(db, item, source["rev"]))
        if not known or index >= len(parts) or reading.canonical(source["quote"]) != reading.canonical(parts[index]):
            raise stale
        current.append(dict(source, rev=item["rev"]))
    return current


def _check_previous(previous, proposed):
    # Keep the ordered provenance of the entire conversation, including the
    # draft and messages without a direct citation. New sources may be appended.
    require(len(proposed) >= len(previous), 409, "revision_conflict")
    for old, new in zip(previous, proposed):
        require(all(old[k] == new[k] for k in ("kind", "id", "section"))
                and reading.canonical(old["quote"]) == reading.canonical(new["quote"])
                and (old["rev"] != new["rev"] or old["paragraph"] == new["paragraph"]),
                409, "revision_conflict")


def _check_content(content, count):
    require(type(content) is dict and set(content) <= {"title", "messages", "draft"})
    string(content, "title", 120)
    if "draft" in content:
        require(type(content["draft"]) is str and len(content["draft"]) <= 32000)
    messages = content.get("messages")
    require(type(messages) is list and len(messages) <= 200)
    ids = set()
    for message in messages:
        require(type(message) is dict and set(message) == {"id", "role", "text", "sourceIndices"})
        key = string(message, "id")
        require(key not in ids and message["role"] in ("user", "assistant"))
        ids.add(key)
        string(message, "text", 32000)
        links = message["sourceIndices"]
        require(type(links) is list and len(links) <= count)
        require(all(type(i) is int and 0 <= i < count for i in links) and len(set(links)) == len(links))


def _row(db, member, key):
    return db.execute("SELECT version,confirmed_at,snapshot FROM review_sessions WHERE member=? AND id=?",
                      (member, key)).fetchone()


def load(db, member, key, now, spent=None):
    row = _row(db, member, key)
    require(row and row["snapshot"], 404, "not_found")
    snapshot = json.loads(row["snapshot"])
    snapshot["sources"] = check_sources(db, member, snapshot["sources"], now, spent=spent)
    return dict(snapshot, version=row["version"], confirmedAt=row["confirmed_at"])


def call(db, op, member, data, now):
    key = target(data.get("target"))["id"]
    if op == "review_get":
        require(set(data) == {"target"})
        return load(db, member, key, now)

    deleting = op == "review_delete"
    required = {"target", "baseVersion", "request"}
    require(set(data) == (required if deleting else required | {"sources", "content"}))
    base = data["baseVersion"]
    require(type(base) is int and 0 <= base < 2**63 - 1)
    request = op + ":" + string(data, "request")
    digest = fingerprint(json.dumps([op, data], sort_keys=True))
    receipt = db.execute("SELECT digest,result FROM review_receipts WHERE member=? AND request=?",
                         (member, request)).fetchone()
    if receipt:
        require(digest == receipt["digest"], 409, "request_changed")
        return json.loads(receipt["result"])

    row = _row(db, member, key)
    if deleting:
        require(row, 404, "not_found")
    require(not row or row["snapshot"] is not None, 409, "revision_conflict")
    require(base == (row["version"] if row else 0), 409, "revision_conflict")
    snapshot = None
    if deleting:
        result = dict(version=base + 1, deleted=True)
        db.execute("DELETE FROM continuity_activities WHERE member=? AND type='review' AND target_id=?",
                   (member, key))
    else:
        check_sources(db, member, data["sources"], now, saving=True)
        if row:
            _check_previous(json.loads(row["snapshot"])["sources"], data["sources"])
        _check_content(data["content"], len(data["sources"]))
        snapshot = json.dumps(dict(sources=data["sources"], content=data["content"]), ensure_ascii=False)
        require(len(snapshot.encode()) <= 512 * 1024)
        result = dict(version=base + 1, confirmedAt=now)
    db.execute("DELETE FROM handoff_refs WHERE member=? AND type='review' AND target_id=?", (member, key))
    db.execute("INSERT OR REPLACE INTO review_sessions(member,id,version,confirmed_at,snapshot) VALUES(?,?,?,?,?)",
               (member, key, base + 1, now, snapshot))
    db.execute("INSERT INTO review_receipts(member,request,digest,result) VALUES(?,?,?,?)",
               (member, request, digest, json.dumps(result)))
    return result if deleting else dict(result, _created=True)
