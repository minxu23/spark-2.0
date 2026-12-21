"""Read-only material projections and member-private paragraph annotations."""
import json
import re

from .workspace import check_revision, fingerprint, require, string

OPERATIONS = ("shelf", "reader", "reading_save")
SCHEMA = """
CREATE INDEX IF NOT EXISTS material_events ON audit(target,action,at);
CREATE TABLE IF NOT EXISTS reading_state(
    member TEXT,kind TEXT,resource TEXT,content TEXT,version INTEGER,state TEXT,
    PRIMARY KEY(member,kind,resource,content));
"""

# Same access predicate for lists, opens and writes. Do not expose attachment bytes.
_DOC = """
 FROM docs d JOIN members m ON m.id=d.owner
 WHERE NOT EXISTS (SELECT 1 FROM trash WHERE doc=d.id)
 AND (d.owner=:me OR (NOT EXISTS (SELECT 1 FROM account_deletions WHERE member=m.id) AND m.active AND (m.expires=0 OR m.expires>:now)
 AND ((:guest=0 AND d.team) OR EXISTS
 (SELECT 1 FROM grants g WHERE g.doc=d.id AND g.member=:me AND g.expires>:now))))
"""
_JOB = """
 FROM jobs j LEFT JOIN job_titles t ON t.job=j.id
 LEFT JOIN job_versions v ON v.job=j.id
 WHERE j.owner=:me AND :guest=0 AND j.state='done' AND (has_text(j.transcript) OR has_text(j.summary))
"""
_DOC_FIELDS = """'doc' kind,d.id,d.title,d.rev,COALESCE((
 SELECT MAX(at) FROM audit WHERE target=doc_hash(d.id) AND action='put'),0) updated"""
_TITLE = """COALESCE(NULLIF(t.title,''),CASE WHEN json_valid(j.payload)
 THEN CAST(json_extract(j.payload,'$.video') AS TEXT) END,j.id)"""
_JOB_FIELDS = f"""'job' kind,j.id,{_TITLE} title,
 COALESCE(v.revision,1) rev,COALESCE((
 SELECT MAX(at) FROM audit WHERE target=j.id AND action='done'),j.created,0) updated"""


# Match ECMAScript trim exactly, including the BOM in legacy Markdown.
_EDGE = "\t\n\v\f\r \xa0\u1680\u2028\u2029\u202f\u205f\u3000\ufeff" + "".join(map(chr,range(0x2000,0x200b)))


def normalized(text):
    return (text or "").replace("\r\n","\n").replace("\r","\n")


def has_text(text):
    return bool(text and text.strip(_EDGE))


def shelf(db, data, args):
    query, today, after = data.get("query",""), data.get("today",0), data.get("after","")
    require(isinstance(query,str) and len(query)<=500)
    require(type(today) is int and 0<=today<2**63)
    require(isinstance(after,str) and len(after)<=1024)
    cursor = [2**63-1,"",""]
    if after:
        try:
            cursor = json.loads(after)
        except (ValueError, RecursionError):
            require(False)
        require(type(cursor) is list and len(cursor)==3 and type(cursor[0]) is int
                and 0<=cursor[0]<2**63 and cursor[1] in ("doc","job")
                and isinstance(cursor[2],str) and len(cursor[2])<=128)
    args.update(query=normalized(query).strip(_EDGE).casefold(), today=today,
                stamp=cursor[0], kind=cursor[1], key=cursor[2])
    db.create_function("matches",1,lambda text: args["query"] in normalized(text).casefold())
    sql = ("SELECT "+_DOC_FIELDS+_DOC+" AND (:query='' OR matches(d.title) OR matches(d.body))"
           " UNION ALL SELECT "+_JOB_FIELDS+_JOB+
           f" AND (:query='' OR matches({_TITLE}) OR matches(j.summary) OR matches(j.transcript))")
    rows = db.execute("SELECT * FROM ("+sql+") WHERE updated>=:today AND "
                      "(updated<:stamp OR (updated=:stamp AND (kind,id)>(:kind,:key))) "
                      "ORDER BY updated DESC,kind,id LIMIT 101",args).fetchall()
    items = [dict(row) for row in rows[:100]]
    last = items[-1] if len(rows)>100 else None
    return dict(items=items, next=json.dumps([last["updated"],last["kind"],last["id"]],
                                            ensure_ascii=False) if last else None)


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
    db.create_function("doc_hash",1,fingerprint)
    db.create_function("has_text",1,has_text)
    if op=="shelf":
        return shelf(db,data,args)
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
    for section in ("summary","body"):
        item[section] = normalized(item[section])
    return item


def reading_state(db, op, member, data, item, now=0, role=None, device_label=None):
    # Grant changes bump rev. Preserve anchors only when both texts still match.
    content = fingerprint(json.dumps([item["body"],item["summary"]],ensure_ascii=False))
    key = (member,item["kind"],item["id"],content)
    saved = db.execute("SELECT version,state FROM reading_state WHERE "
                       "member=? AND kind=? AND resource=? AND content=?",key).fetchone()
    version = saved["version"] if saved else 0
    if op=="reader":
        state = json.loads(saved["state"]) if saved else dict(
            section="body" if has_text(item["body"]) else "summary",paragraph=0,marks=[])
        return dict(item,version=version,**state)
    check_revision(item,data)
    require(type(data.get("version")) is int and data["version"]==version,409,"revision_conflict")
    state = checked_state(data,item)
    db.execute("INSERT OR REPLACE INTO reading_state VALUES(?,?,?,?,?,?)",
               (*key,version+1,json.dumps(state,ensure_ascii=False)))
    if role in ("owner", "member"):
        from . import continuity
        continuity.record_activity(db, member, "reading", item["kind"], item["id"],
                                   version + 1, item["rev"], now, device_label)
    return dict(version=version+1)
