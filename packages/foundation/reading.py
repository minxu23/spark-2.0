"""Read-only material projections and member-private paragraph annotations."""
import json
import re
import unicodedata
from functools import lru_cache

from .workspace import check_revision, fingerprint, require, string

OPERATIONS = ("shelf", "reader", "reading_save", "reading_earlier")
# Match ECMAScript trim exactly, including the BOM in legacy Markdown.
_EDGE = "\t\n\v\f\r \xa0\u1680\u2028\u2029\u202f\u205f\u3000\ufeff" + "".join(map(chr,range(0x2000,0x200b)))


def filled(column):
    """The same question as `has_text`, in the words of the index jobs_listed. That index answers it without reading the text."""
    return f"(trim(coalesce({column},''),'{_EDGE}')!='')"


# Lists look at every material of a member. These indexes hold what a list shows, so that it never reads the texts.
# An index that changes needs a new name, because an existing one stays as it is.
SCHEMA = f"""
CREATE INDEX IF NOT EXISTS docs_by_owner ON docs(owner,id);
CREATE INDEX IF NOT EXISTS docs_shared ON docs(id) WHERE team;
CREATE INDEX IF NOT EXISTS docs_listed ON docs(id,owner,rev,team,title);
CREATE INDEX IF NOT EXISTS grants_by_member ON grants(member,doc);
CREATE INDEX IF NOT EXISTS jobs_listed ON jobs(owner,state,created,id,error,{filled("transcript")},{filled("summary")});
CREATE INDEX IF NOT EXISTS material_events ON audit(target,action,at);
CREATE TABLE IF NOT EXISTS reading_state(
    member TEXT,kind TEXT,resource TEXT,content TEXT,version INTEGER,state TEXT,
    PRIMARY KEY(member,kind,resource,content));
CREATE INDEX IF NOT EXISTS reading_by_resource ON reading_state(kind,resource);
CREATE TABLE IF NOT EXISTS doc_texts(doc TEXT PRIMARY KEY, since INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS report_access(report TEXT, doc TEXT, PRIMARY KEY(report,doc));
"""
# A quote only helps to recognize the place. Matching uses the digest of the whole paragraph.
QUOTE = 2000
EARLIER = 200

# What a member may see at most: a list looks at these alone, not at the documents of the whole service.
CANDIDATES = """(SELECT id FROM docs WHERE owner=:me UNION ALL SELECT id FROM docs WHERE :guest=0 AND team
 UNION ALL SELECT doc FROM grants WHERE member=:me)"""
# Same access predicate for lists, opens and writes. Do not expose attachment bytes.
_ALLOWED = """
 FROM docs d JOIN members m ON m.id=d.owner
 WHERE NOT EXISTS (SELECT 1 FROM trash WHERE doc=d.id)
 AND (d.owner=:me OR (NOT EXISTS (SELECT 1 FROM account_deletions WHERE member=m.id) AND m.active AND (m.expires=0 OR m.expires>:now)
 AND ((:guest=0 AND d.team) OR EXISTS
 (SELECT 1 FROM grants g WHERE g.doc=d.id AND g.member=:me AND g.expires>:now))))
"""
# A report closes for whoever loses one of the articles that other members let its author quote.
CLOSED = f"""EXISTS (SELECT 1 FROM report_access r WHERE r.report=d.id
 AND NOT EXISTS (SELECT 1 {_ALLOWED} AND d.id=r.doc))"""
_DOC = _ALLOWED + f" AND NOT {CLOSED}\n"
LISTED = _DOC.replace("FROM docs d", "FROM docs d INDEXED BY docs_listed", 1) + f" AND d.id IN {CANDIDATES}\n"
_JOB = f"""
 FROM jobs j LEFT JOIN job_titles t ON t.job=j.id
 LEFT JOIN job_versions v ON v.job=j.id
 WHERE j.owner=:me AND :guest=0 AND j.state='done' AND ({filled("j.transcript")} OR {filled("j.summary")})
"""
_DOC_FIELDS = """'doc' kind,d.id,d.title,d.rev,COALESCE((
 SELECT MAX(at) FROM audit WHERE target=doc_hash(d.id) AND action='put'),0) updated"""
_TITLE = """COALESCE(NULLIF(t.title,''),CASE WHEN json_valid(j.payload)
 THEN CAST(json_extract(j.payload,'$.video') AS TEXT) END,j.id)"""
_JOB_FIELDS = f"""'job' kind,j.id,{_TITLE} title,
 COALESCE(v.revision,1) rev,COALESCE((
 SELECT MAX(at) FROM audit WHERE target=j.id AND action='done'),j.created,0) updated"""


# Names of materials return in every list. The same few thousand are asked for again and again.
doc_hash = lru_cache(1 << 16)(fingerprint)


def normalized(text):
    return (text or "").replace("\r\n","\n").replace("\r","\n")


def has_text(text):
    return bool(text and text.strip(_EDGE))


def paragraphs(text):
    return [part for part in re.split(r"\n[ \t]*\n+", text) if has_text(part)]


def canonical(text):
    return unicodedata.normalize("NFC", normalized(text).strip(_EDGE))


def content_key(body, summary):
    return fingerprint(json.dumps([body,summary],ensure_ascii=False))


def initialize(db):
    """Texts from before this table count as unchanged since their present revision."""
    db.execute("INSERT OR IGNORE INTO doc_texts SELECT id,rev FROM docs")
    if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='earlier_marks'").fetchone():
        return
    db.execute("""CREATE TABLE earlier_marks(
        member TEXT, doc TEXT, mark TEXT, paragraph INTEGER NOT NULL, digest TEXT, quote TEXT,
        note TEXT NOT NULL, PRIMARY KEY(member,doc,mark))""")
    # Older edits did not keep the text, so only what the member wrote can come back.
    current = {}
    for row in db.execute("""SELECT r.member,r.resource,r.content,r.state,d.body FROM reading_state r
                             JOIN docs d ON d.id=r.resource WHERE r.kind='doc' AND json_array_length(r.state,'$.marks')
                             ORDER BY r.rowid""").fetchall():
        key = row["resource"]
        if key not in current:
            current[key] = content_key(normalized(row["body"]), "")
        if row["content"] != current[key]:
            for mark in json.loads(row["state"])["marks"]:
                if has_text(mark["note"]):
                    _keep(db, row["member"], key, mark, None, None)


def _keep(db, member, doc, mark, digest, quote):
    # Equal marks on equal paragraphs are counted, so that each one stays.
    for turn in range(10_000):
        name = fingerprint(json.dumps([digest, mark["note"], turn], ensure_ascii=False))[:32]
        if db.execute("INSERT OR IGNORE INTO earlier_marks VALUES(?,?,?,?,?,?,?)",
                      (member, doc, name, mark["paragraph"], digest, quote, mark["note"])).rowcount:
            return


def _found_again(db, member, doc, marks, digests):
    """Marks that stand in the present text need no copy among the earlier ones. Each takes the place of one."""
    for mark in marks:
        db.execute("""DELETE FROM earlier_marks WHERE rowid=(SELECT rowid FROM earlier_marks
                      WHERE member=? AND doc=? AND note=? AND (digest=? OR digest IS NULL AND note!='')
                      ORDER BY digest IS NULL,rowid LIMIT 1)""",
                   (member, doc, mark["note"], digests[mark["paragraph"]]))


def _digests(text):
    return [fingerprint(canonical(part)) for part in paragraphs(text)]


def text_replaced(db, doc, owner, old, new, rev):
    """Called before a new text takes the place of the old one, the last moment its paragraphs are known."""
    old, new = normalized(old), normalized(new)
    if old == new:
        return
    db.execute("INSERT OR REPLACE INTO doc_texts VALUES(?,?)", (doc, rev))
    parts = None
    for row in db.execute("SELECT member,state FROM reading_state WHERE kind='doc' AND resource=? AND content=?",
                          (doc, content_key(old, ""))).fetchall():
        for mark in json.loads(row["state"])["marks"]:
            parts = paragraphs(old) if parts is None else parts
            text = canonical(parts[mark["paragraph"]])
            # What another member took out of an article must not come back through old marks.
            _keep(db, row["member"], doc, mark, fingerprint(text), text[:QUOTE] if row["member"] == owner else None)
    # An undone edit brings the marks of that text back.
    digests = None
    for row in db.execute("SELECT member,state FROM reading_state WHERE kind='doc' AND resource=? AND content=?",
                          (doc, content_key(new, ""))).fetchall():
        digests = _digests(new) if digests is None else digests
        _found_again(db, row["member"], doc, json.loads(row["state"])["marks"], digests)


def same_text(db, item, rev):
    """Whether the text of this material is still the one that had the given revision."""
    if item["kind"] != "doc":
        return rev == item["rev"]
    since = db.execute("SELECT since FROM doc_texts WHERE doc=?", (item["id"],)).fetchone()
    return (since["since"] if since else item["rev"]) <= rev <= item["rev"]


def earlier(db, member, item):
    """Marks made on former texts of this document that were not put back or discarded yet."""
    rows = db.execute("SELECT * FROM earlier_marks WHERE member=? AND doc=? ORDER BY rowid DESC",
                      (member, item["id"])).fetchall() if item["kind"] == "doc" else []
    parts, places = [], {}
    if rows:
        parts = [canonical(part) for part in paragraphs(item["body"])]
        for index, part in enumerate(parts):
            places.setdefault(fingerprint(part), []).append(index)
    items = []
    for row in rows[:EARLIER]:
        found = places.get(row["digest"], [])
        quote = parts[found[0]][:QUOTE] if found else row["quote"]
        items.append(dict(id=row["mark"], section="body", paragraph=row["paragraph"], note=row["note"],
                          places=found[:20], **({} if quote is None else {"quote": quote})))
    return dict(items=items, more=len(rows) > EARLIER)


def _settle(db, member, item, settled, before, after):
    rows = db.execute("SELECT mark,digest,note FROM earlier_marks WHERE member=? AND doc=?", (member, item["id"])).fetchall()
    if not rows:
        return
    db.executemany("DELETE FROM earlier_marks WHERE member=? AND doc=? AND mark=?",
                   [(member, item["id"], name) for name in settled])
    # A client that does not know this list puts a note back by hand. That settles it too.
    done = [(row["digest"], row["note"]) for row in rows if row["mark"] in settled]
    known = {(mark["paragraph"], mark["note"]) for mark in before}
    added = [mark for mark in after if (mark["paragraph"], mark["note"]) not in known]
    digests = _digests(item["body"]) if added else []
    rest = []
    for mark in added:
        for name in ((digests[mark["paragraph"]], mark["note"]), (None, mark["note"])):
            if name in done:
                done.remove(name)
                break
        else:
            rest.append(mark)
    _found_again(db, member, item["id"], rest, digests)


def checked_state(data, material):
    marks = data.get("marks")
    require(type(marks) is list and len(marks)<=100)
    lengths = {}
    def position(record):
        require(type(record) is dict)
        section, index = record.get("section"), record.get("paragraph")
        require(section in ("body","summary") and type(index) is int)
        if section not in lengths:
            lengths[section] = sum(has_text(p) for p in re.split(r"\n[ \t]*\n+",material[section]))
        require(0<=index<lengths[section])
        return section,index
    section, paragraph = position(data)
    seen = set()
    for mark in marks:
        key = position(mark)
        require(set(mark)=={"section","paragraph","note"} and key not in seen)
        require(type(mark["note"]) is str and len(mark["note"])<=2000)
        seen.add(key)
    return dict(section=section,paragraph=paragraph,marks=marks)


def call(db, op, user, data, now, device_label=None):
    args = dict(me=user["id"],guest=user["role"]=="guest",now=now)
    db.create_function("doc_hash",1,doc_hash)
    db.create_function("has_text",1,has_text)
    if op=="shelf":
        from .library import shelf
        return shelf(db,data,args)
    from . import library
    if op in library.OPERATIONS:
        return library.call(db,op,data,args)
    item = material(db, args, data, now=now)
    return reading_state(db, op, user["id"], data, item, now=now, role=user["role"], device_label=device_label)


def material(db, args, data, now=None):
    args = dict(args, key=string(data,"id"))
    kind = data.get("kind")
    require(kind in ("doc","job"))
    if kind=="doc":
        sql = "SELECT "+_DOC_FIELDS+",d.owner,d.team,d.body,'' summary"+_DOC+" AND d.id=:key"
    else:
        sql = ("SELECT "+_JOB_FIELDS+",j.owner,j.transcript body,j.summary,"
               "CASE WHEN json_valid(j.payload) THEN json_extract(j.payload,'$.video') END video"
               +_JOB+" AND j.id=:key")
    row = db.execute(sql,args).fetchone()
    require(row,404,"not_found")
    item = dict(row)
    if kind == "doc":
        team = item.pop("team")
        check_now = args["now"] if now is None else now
        item["shared"] = bool(team or db.execute(
            "SELECT 1 FROM grants WHERE doc=? AND expires>?", (item["id"], check_now)).fetchone())
    elif not (isinstance(item["video"], str)
              and re.fullmatch(r"[A-Za-z0-9_-]{11}", item["video"])):
        del item["video"]
        podcast = db.execute("SELECT page,json_extract(payload,'$.episode') AS episode FROM job_podcast JOIN jobs ON id=job WHERE job=?",
                             (item["id"],)).fetchone()
        if podcast:
            item.update(podcast)
    for section in ("summary","body"):
        item[section] = normalized(item[section])
    return item


def reading_state(db, op, member, data, item, now=0, role=None, device_label=None):
    # Grant changes bump rev. Preserve anchors only when both texts still match.
    content = content_key(item["body"],item["summary"])
    key = (member,item["kind"],item["id"],content)
    saved = db.execute("SELECT version,state FROM reading_state WHERE "
                       "member=? AND kind=? AND resource=? AND content=?",key).fetchone()
    version = saved["version"] if saved else 0
    if op=="reading_earlier":
        return dict(rev=item["rev"],version=version,
                    **earlier(db,member,item))
    if op=="reader":
        state = json.loads(saved["state"]) if saved else dict(
            section="body" if has_text(item["body"]) else "summary",paragraph=0,marks=[])
        saved_labels = db.execute("SELECT category,source FROM material_labels WHERE kind=? AND id=?",
                                  (item["kind"],item["id"])).fetchone()
        labels = dict(saved_labels) if saved_labels else dict(category="",source="")
        if item["kind"] == "job" and not labels["category"]:
            labels["category"] = "播客"
        if item["owner"] != member:
            labels["source"] = ""  # A subscription name can be private, as on the shelf.
        return dict(item,version=version,labels=labels,**state)
    check_revision(item,data)
    require(type(data.get("version")) is int and data["version"]==version,409,"revision_conflict")
    state = checked_state(data,item)
    settled = data.get("settled",[])
    require(type(settled) is list and len(settled)<=EARLIER and all(type(name) is str for name in settled))
    if item["kind"]=="doc":
        _settle(db,member,item,settled,json.loads(saved["state"])["marks"] if saved else [],state["marks"])
    db.execute("INSERT OR REPLACE INTO reading_state VALUES(?,?,?,?,?,?)",
               (*key,version+1,json.dumps(state,ensure_ascii=False)))
    if role in ("owner", "member"):
        from . import continuity
        continuity.record_activity(db, member, "reading", item["kind"], item["id"],
                                   version + 1, item["rev"], now, device_label)
    return dict(version=version+1)
