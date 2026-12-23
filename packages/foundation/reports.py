"""Reports are ordinary articles with a list of what they quote. A report outlives the session it came from."""
import json

from . import reading, review_sessions
from .workspace import Problem, fingerprint, require, string

OPERATIONS = ("report_save", "report_get")
SOURCES = 50
# Characters of source text that one request may read inside its transaction.
TEXT = 32_000_000
SCHEMA = """
CREATE TABLE IF NOT EXISTS reports(
    id TEXT PRIMARY KEY, session TEXT NOT NULL, previous TEXT NOT NULL, sources TEXT NOT NULL);
"""


def capabilities(available, mode, role):
    return dict(version=1, save=bool(available and mode in ("team", "cloud") and role in ("owner", "member")))


def closed(db, key, me, guest, now):
    """Whether this reader has lost an article of another member that the report quotes."""
    return bool(db.execute(f"SELECT 1 FROM docs d WHERE d.id=:key AND {reading.CLOSED}",
                           dict(key=key, me=me, guest=guest, now=now)).fetchone())


def _is_report(db, key):
    # Another category moves a report on the shelf. It does not take its sources away.
    return bool(db.execute("""SELECT 1 FROM reports WHERE id=? UNION ALL
                              SELECT 1 FROM material_labels WHERE kind='doc' AND id=? AND category='报告'""", (key, key)).fetchone())


def _save(space, db, me, data, now):
    fields = {"id", "base", "title", "body", "request", "sources"}
    require(fields <= set(data) <= fields | {"attachments", "session", "previous"})
    request, digest = "report_save:" + string(data, "request"), fingerprint(json.dumps(data, sort_keys=True))
    receipt = db.execute("SELECT hash,result FROM writes WHERE owner=? AND request=?", (me, request)).fetchone()
    if receipt:
        require(digest == receipt["hash"], 409, "request_changed")
        return json.loads(receipt["result"])

    key = string(data, "id")
    row = db.execute("SELECT * FROM docs WHERE id=?", (key,)).fetchone()
    require(not row or row["owner"] == me, 403, "not_owner")
    require(not row or _is_report(db, key), 409, "not_report")
    sources = review_sessions.check_sources(db, me, data["sources"], now, saving=True, spent=[], least=0, most=SOURCES, limit=TEXT)
    require(len(json.dumps(sources, ensure_ascii=False).encode()) <= 512 * 1024, 413, "too_large")
    saved = db.execute("SELECT session,previous FROM reports WHERE id=?", (key,)).fetchone()
    origin = {name: string(data, name) for name in ("session", "previous") if name in data}
    # Where a report came from is settled once. A new edition is a report of its own, so that notes on the old one stay.
    require(not saved or all(saved[name] == value for name, value in origin.items()), 409, "revision_conflict")
    if "previous" in origin and not saved:
        require(origin["previous"] != key)
        reading.material(db, dict(me=me, guest=False, now=now), dict(kind="doc", id=origin["previous"]), now=now)
        require(_is_report(db, origin["previous"]), 409, "not_report")

    article = {name: data[name] for name in ("id", "base", "title", "body", "attachments") if name in data}
    result = space.write(db, me, row, dict(article, category="报告"), now)
    db.execute("INSERT OR REPLACE INTO reports VALUES(?,?,?,?)", (
        key, saved["session"] if saved else origin.get("session", ""),
        saved["previous"] if saved else origin.get("previous", ""), json.dumps(sources, ensure_ascii=False)))
    # Saving again never lifts a limit, because the text may still hold what the former sources said.
    for source in {source["id"] for source in sources if source["kind"] == "doc"}:
        # A quoted report may itself quote what others shared.
        db.execute("""INSERT OR IGNORE INTO report_access
                      SELECT ?,id FROM docs WHERE owner!=? AND (id=? OR id IN (SELECT doc FROM report_access WHERE report=?))""",
                   (key, me, source, source))
    db.execute("INSERT INTO writes VALUES(?,?,?,?)", (me, request, digest, json.dumps(result)))
    return result


def _place(db, args, source, texts):
    """Where a quoted paragraph is now, as far as this reader may know."""
    key = source["kind"], source["id"]
    if key not in texts:
        try:
            item = reading.material(db, args, dict(kind=source["kind"], id=source["id"]), now=args["now"])
            sections = {}
            for name in ("body", "summary"):
                sections[name] = {}
                for index, part in enumerate(reading.paragraphs(item[name])):
                    sections[name].setdefault(reading.canonical(part), []).append(index)
            texts[key] = item, sections
        except Problem:
            texts[key] = None, None
    item, sections = texts[key]
    if item is None:
        return dict(state="unavailable")
    found, index = sections[source["section"]].get(reading.canonical(source["quote"]), []), source["paragraph"]
    result = dict(kind=item["kind"], id=item["id"], title=item["title"], rev=item["rev"], section=source["section"])
    if index in found:
        return dict(result, state="current", paragraph=index, quote=source["quote"])
    if len(found) == 1:
        return dict(result, state="moved", paragraph=found[0], quote=source["quote"])
    # What another member took out of an article must not come back through a report.
    return dict(result, state="changed", **({"quote": source["quote"]} if found or item["owner"] == args["me"] else {}))


def _get(db, args, data):
    require({"id"} <= set(data) <= {"id", "after"})
    after = data.get("after", 0)
    require(type(after) is int and 0 <= after < SOURCES)
    item = reading.material(db, args, dict(kind="doc", id=string(data, "id")), now=args["now"])
    require(_is_report(db, item["id"]), 404, "not_found")
    saved = db.execute("SELECT * FROM reports WHERE id=?", (item["id"],)).fetchone()
    texts, sources, listed = {}, [], json.loads(saved["sources"])[after:] if saved else []
    for source in listed:
        if sources and sum(len(text[0]["body"] + text[0]["summary"]) for text in texts.values() if text[0]) > TEXT:
            break
        sources.append(_place(db, args, source, texts))
    result = dict(id=item["id"], title=item["title"], rev=item["rev"], sources=sources,
                  next=after + len(sources) if len(sources) < len(listed) else None)
    if saved and item["owner"] == args["me"]:
        result.update({name: saved[name] for name in ("session", "previous") if saved[name]})
    return result


def call(space, db, op, user, data, now):
    require(space.mode in ("team", "cloud"), 403, "local_only")
    db.create_function("doc_hash", 1, fingerprint)
    db.create_function("has_text", 1, reading.has_text)
    if op == "report_get":
        return _get(db, dict(me=user["id"], guest=user["role"] == "guest", now=now), data)
    require(user["role"] != "guest", 403, "read_only")
    return _save(space, db, user["id"], data, now)
