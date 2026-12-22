"""Research projects of stage 19: storage, access and tracking. The rules are in investment_rules."""
import base64
import io
import json
import re
import zipfile

from . import investment_rules as rules
from .investment_rules import Refused, bad, need
from .workspace import Workspace, emit, fingerprint, require, string, uid

OPERATIONS = tuple("investment_" + name for name in (
    "list", "create", "get", "history", "write", "project_save", "members", "material_add", "material_read",
    "material_save", "material_withdraw", "context", "track", "today", "mark", "export", "orphans"))

# `seq` in investment_projects belongs to the project's own details, `rev` counts every write in it.
SCHEMA = """
CREATE TABLE IF NOT EXISTS investment_projects(
  id TEXT PRIMARY KEY, kind TEXT NOT NULL, lead TEXT NOT NULL, state TEXT NOT NULL,
  rev INTEGER NOT NULL, seq INTEGER NOT NULL, created INTEGER NOT NULL, updated INTEGER NOT NULL, data TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS investment_members(
  project TEXT NOT NULL, member TEXT NOT NULL, name TEXT NOT NULL, access TEXT NOT NULL,
  duties TEXT NOT NULL, PRIMARY KEY(project, member));
CREATE INDEX IF NOT EXISTS investment_by_member ON investment_members(member, project);
CREATE TABLE IF NOT EXISTS investment_records(
  project TEXT NOT NULL, type TEXT NOT NULL, id TEXT NOT NULL, rev INTEGER NOT NULL,
  at INTEGER NOT NULL, author TEXT NOT NULL, seq INTEGER NOT NULL, data TEXT,
  PRIMARY KEY(project, type, id, rev));
CREATE UNIQUE INDEX IF NOT EXISTS investment_order ON investment_records(project, seq);
CREATE TABLE IF NOT EXISTS investment_materials(
  project TEXT NOT NULL, id TEXT NOT NULL, owner TEXT NOT NULL, kind TEXT NOT NULL,
  resource TEXT NOT NULL, source_rev INTEGER NOT NULL, digest TEXT NOT NULL, title TEXT NOT NULL,
  origin TEXT NOT NULL, published TEXT NOT NULL, added INTEGER NOT NULL,
  model TEXT NOT NULL, export INTEGER NOT NULL, withdrawn INTEGER NOT NULL DEFAULT 0,
  seq INTEGER NOT NULL, file TEXT NOT NULL DEFAULT '', PRIMARY KEY(project, id));
CREATE TABLE IF NOT EXISTS investment_texts(
  project TEXT NOT NULL, digest TEXT NOT NULL, body TEXT NOT NULL, summary TEXT NOT NULL,
  PRIMARY KEY(project, digest));
CREATE TABLE IF NOT EXISTS investment_tracks(
  project TEXT NOT NULL, source TEXT NOT NULL, member TEXT NOT NULL, keywords TEXT NOT NULL,
  since INTEGER NOT NULL, PRIMARY KEY(project, source));
CREATE INDEX IF NOT EXISTS investment_by_source ON investment_tracks(source);
CREATE TABLE IF NOT EXISTS investment_updates(
  project TEXT NOT NULL, item TEXT NOT NULL, source TEXT NOT NULL, title TEXT NOT NULL,
  url TEXT NOT NULL, published TEXT NOT NULL, found INTEGER NOT NULL, state TEXT NOT NULL,
  origin TEXT NOT NULL, seq INTEGER NOT NULL, PRIMARY KEY(project, item));
CREATE TABLE IF NOT EXISTS investment_marks(
  project TEXT NOT NULL, member TEXT NOT NULL, seen INTEGER NOT NULL, confirmed INTEGER NOT NULL,
  hidden TEXT NOT NULL, PRIMARY KEY(project, member));
CREATE TABLE IF NOT EXISTS investment_receipts(
  member TEXT NOT NULL, request TEXT NOT NULL, digest TEXT NOT NULL, result TEXT NOT NULL,
  PRIMARY KEY(member, request));
"""

MAX_PROJECTS = 200
MAX_PARTICIPANTS = 50
MAX_UPDATES = 500
MAX_EXPORT = 8 * 1024 * 1024
PAGE_BYTES = 4 * 1024 * 1024
DUTIES = {"sponsor", "researcher", "reviewer", "recorder"}
LEVELS = {"none": 0, "local": 1, "external": 2}
# What Today needs. Loading only this keeps it fast with many projects.
AGENDA = ("thesis", "condition", "task", "event", "decision", "signal", "promise", "variance")


def capabilities(available, mode):
    # `analysis` covers what stage 19B added: valuations, expectations, plans, promises and investigations.
    return dict(version=1, projects=available, analysis=available, participants=available and mode == "team", tracking=available)


def limit(ok):
    require(ok, 413, "project_limit")


def fields(data, required, optional=()):
    names = set(data)
    need(names >= set(required), "")
    for name in sorted(names - set(required) - set(optional)):
        raise bad(name)


# Access

def participant(c, me, data, edit=False, lead=False, open_only=True):
    """Everyone else gets the same answer as for a project that doesn't exist."""
    row = c.execute("""SELECT p.*,m.access FROM investment_projects p JOIN investment_members m ON m.project=p.id
                       WHERE p.id=? AND m.member=?""", (string(data, "id"), me)).fetchone()
    require(row, 404, "not_found")
    require(not (lead and row["access"] != "lead" or edit and row["access"] == "read"), 403, "read_only")
    if (edit or lead) and open_only:
        require(not readonly(c, row), 409, "project_readonly")
    return row


def readonly(c, row):
    return Workspace.member(c, row["lead"]) is None


def participants(c, project):
    return [dict(member=row["member"], name=row["name"], access=row["access"], duties=json.loads(row["duties"]),
                 active=Workspace.member(c, row["member"]) is not None)
            for row in c.execute("SELECT * FROM investment_members WHERE project=? ORDER BY access!='lead',member", (project,))]


# Storage

def load(c, row, types=None):
    details = json.loads(row["data"])
    target = rules.Project(row["kind"], row["lead"], row["state"], details["timezone"],
                           external=details.get("external", False), secrets=details.get("secrets", ()))
    if types:
        # A report record that was changed or deleted still says what the text was made from.
        found = c.execute(f"""SELECT r.* FROM investment_records r JOIN (
                                SELECT type,id,MAX(rev) AS rev FROM investment_records
                                WHERE project=? AND type IN ({','.join('?' * len(types))}) GROUP BY type,id) last
                              ON r.type=last.type AND r.id=last.id AND (r.rev=last.rev OR r.type='report')
                              WHERE r.project=? ORDER BY r.seq""", (row["id"], *types, row["id"]))
    else:
        found = c.execute("SELECT * FROM investment_records WHERE project=? ORDER BY seq", (row["id"],))
    for item in found:
        target.add(record(item))
    target.materials = {item["id"]: material(item) for item in
                        c.execute("SELECT * FROM investment_materials WHERE project=?", (row["id"],))}
    target.seq = row["rev"]
    return target


def record(row):
    return dict(type=row["type"], id=row["id"], rev=row["rev"], at=row["at"], author=row["author"], seq=row["seq"],
                data=None if row["data"] is None else json.loads(row["data"]))


def material(row):
    value = dict(row)
    del value["project"]
    value.update(sourceRev=value.pop("source_rev"), export=bool(value["export"]))
    if not value["file"]:
        del value["file"]
    return value


def frozen(c, project, digest):
    row = c.execute("SELECT body,summary FROM investment_texts WHERE project=? AND digest=?", (project, digest)).fetchone()
    return None if row is None else row["body"] + (rules.SEPARATOR + row["summary"] if row["summary"] else "")


def store(c, project, records):
    c.executemany("INSERT INTO investment_records VALUES(?,?,?,?,?,?,?,?)", [
        (project, item["type"], item["id"], item["rev"], item["at"], item["author"], item["seq"],
         None if item["data"] is None else rules.compact(item["data"])) for item in records])


def advance(c, project, rev, now):
    c.execute("UPDATE investment_projects SET rev=?,updated=? WHERE id=?", (rev, now, project))


def once(c, me, op, data, work):
    """A repeated request returns the first receipt. Receipts hold ids and versions, never content."""
    request = string(data, "request")
    digest = fingerprint(json.dumps([op, data], sort_keys=True))
    earlier = c.execute("SELECT digest,result FROM investment_receipts WHERE member=? AND request=?", (me, request)).fetchone()
    if earlier:
        require(earlier["digest"] == digest, 409, "request_changed")
        return json.loads(earlier["result"])
    result = work()
    c.execute("INSERT INTO investment_receipts VALUES(?,?,?,?)", (me, request, digest, json.dumps(result)))
    return result


# Projects

def create(c, me, data, now, mode):
    fields(data, ("request", "kind", "data"))
    need(data["kind"] in ("security", "enterprise"), "kind")
    rules.valid_project(data["data"])

    def work():
        count = c.execute("SELECT COUNT(*) FROM investment_projects WHERE lead=?", (me,)).fetchone()[0]
        limit(count < MAX_PROJECTS)
        key, records = uid(), []
        if data["kind"] == "enterprise":
            baseline = dict(type="option", id="baseline", base=0, data=dict(name="维持现状或暂缓", baseline=True))
            records = rules.Project("enterprise", me, seq=1).stage([baseline], me, {me}, now, lambda _: None)
        c.execute("INSERT INTO investment_projects VALUES(?,?,?,'active',?,1,?,?,?)",
                  (key, data["kind"], me, 1 + len(records), now, now, rules.compact(data["data"])))
        c.execute("INSERT INTO investment_members VALUES(?,?,'','lead',?)", (key, me, '["recorder"]'))
        store(c, key, records)
        emit(c, me, "investment_create", fingerprint(key), at=now)
        return dict(id=key, rev=1 + len(records))
    return once(c, me, "create", data, work)


def summary(c, row):
    return dict(id=row["id"], kind=row["kind"], state=row["state"], lead=row["lead"], rev=row["rev"], seq=row["seq"],
                created=row["created"], updated=row["updated"], data=json.loads(row["data"]), access=row["access"],
                readonly=readonly(c, row))


def listing(c, me, data):
    fields(data, (), ("state", "after"))
    state, after = data.get("state", "active"), data.get("after", "")
    need(state in ("active", "archived"), "state")
    need(isinstance(after, str), "after")
    rows = c.execute("""SELECT p.*,m.access FROM investment_projects p JOIN investment_members m ON m.project=p.id
                        WHERE m.member=? AND p.state=? AND p.id>? ORDER BY p.id LIMIT 51""", (me, state, after)).fetchall()
    return dict(items=[summary(c, row) for row in rows[:50]], next=rows[49]["id"] if len(rows) > 50 else None)


def page(rows, after):
    """At most 500 versions or 4 MB, and always at least one."""
    items, size = [], 0
    for row in rows:
        size += len(row["data"] or "") * 3
        if items and (len(items) == 500 or size > PAGE_BYTES):
            return items, items[-1]["seq"]
        items.append(record(row))
    return items, None


def get(c, me, data, now):
    """Returns every version after `since`, so that a client can also show history and changes offline."""
    fields(data, ("id",), ("since", "after"))
    row = participant(c, me, data)
    since, after = data.get("since", 0), data.get("after", 0)
    need(type(since) is int and since >= 0, "since")
    need(type(after) is int and after >= 0, "after")
    records, following = page(c.execute("SELECT * FROM investment_records WHERE project=? AND seq>? ORDER BY seq",
                                        (row["id"], max(since, after))), after)
    result = dict(project=summary(c, row), records=records, next=following)
    if following is not None:
        return result
    target = load(c, row)
    result.update(members=participants(c, row["id"]), materials=materials(c, me, target), mark=mark_of(c, me, row["id"]),
                  tracks=tracks(c, me, row["id"], now), updates=updates(c, row["id"]), **derived(target, now))
    return result


def materials(c, me, target):
    result = []
    for item in sorted(target.materials.values(), key=lambda value: (-value["added"], value["id"])):
        view = dict(item, readable=target.readable(item["id"]))
        if item["owner"] == me and not item["withdrawn"] and item["sourceRev"]:
            view["original"] = original(c, me, item)
        result.append(view)
    return result


def original(c, me, item):
    """Sharing a document also changes its version, so only a different text counts as changed."""
    kind, _, key = item["resource"].partition(":")
    if kind == "doc":
        row = c.execute("""SELECT rev,body,'' AS summary FROM docs WHERE id=? AND owner=?
                           AND NOT EXISTS (SELECT 1 FROM trash WHERE doc=docs.id)""", (key, me)).fetchone()
    else:
        row = c.execute("""SELECT COALESCE(v.revision,1) AS rev,j.transcript AS body,j.summary FROM jobs j
                           LEFT JOIN job_versions v ON v.job=j.id WHERE j.id=? AND j.owner=? AND j.state='done'""", (key, me)).fetchone()
    if row is None:
        return "missing"
    same = row["rev"] == item["sourceRev"] or rules.digest(rules.freeze(row["body"], row["summary"])) == item["digest"]
    return "same" if same else "changed"


def derived(target, now):
    """Computed for clients that don't carry the rules themselves."""
    conditions = {}
    for item in target.current("condition"):
        outcome, window, subjects = target.evaluate(item)
        conditions[item["id"]] = dict(outcome=outcome, window=window, subjects=subjects, fulfilled=target.fulfilled(item))
    independent = {}
    for link in target.current("link"):
        aim = link["data"]["target"]
        name = aim["type"] + ":" + aim["id"]
        if name not in independent:
            evidence = [item for _, item in target.evidence(aim["type"], aim["id"])]
            independent[name] = [len(evidence), len(target.sources(evidence))]
    today = rules.day(now, target.zone)
    return dict(conditions=conditions, sources=independent, today=today, due=agenda(target, today),
                blocking=[item["type"] + ":" + item["id"] for item in target.blocking()],
                locked=target.locked_figures(), analysis=dict(
                    previews={item["id"]: target.compare(item) for item in target.current("preview")}, plan=target.plan(),
                    outdated=[item["id"] for item in target.current("calculation") if target.outdated(item)],
                    sealed=[[item["id"], item["rev"]] for key, versions in target.history.items() if key[0] == "calculation"
                            for item in versions if target.sealed(item)]))


def agenda(target, today):
    return [dict(key=item["key"], date=item["date"], type=item["record"]["type"], id=item["record"]["id"])
            for item in target.due(today)]


def history(c, me, data):
    fields(data, ("id",), ("type", "record", "at", "after"))
    row = participant(c, me, data)
    if "at" not in data:
        need(data.get("type") in rules.RECORD_TYPES, "type")
        found = c.execute("SELECT * FROM investment_records WHERE project=? AND type=? AND id=? ORDER BY rev",
                          (row["id"], data["type"], string(data, "record")))
        return dict(records=[record(item) for item in found])
    moment, after = data["at"], data.get("after", 0)
    need(type(moment) is int and 0 <= moment < 1 << 40, "at")
    need(type(after) is int and after >= 0, "after")
    records, following = page(c.execute("""SELECT r.* FROM investment_records r JOIN (
        SELECT type,id,MAX(rev) AS rev FROM investment_records WHERE project=? AND at<=? GROUP BY type,id) last
        ON r.type=last.type AND r.id=last.id AND r.rev=last.rev
        WHERE r.project=? AND r.data IS NOT NULL AND r.seq>? ORDER BY r.seq""", (row["id"], moment, row["id"], after)), after)
    result = dict(records=records, next=following)
    if following is None:
        known = [material(item) for item in c.execute("SELECT * FROM investment_materials WHERE project=? ORDER BY published,id", (row["id"],))]
        day = rules.day(moment, json.loads(row["data"])["timezone"])
        result.update(materials=[item for item in known if item["added"] <= moment],
                      late=[item for item in known if item["added"] > moment and "" < item["published"][:10] <= day])
    return result


def project_save(c, me, data, now):
    fields(data, ("id", "rev", "request"), ("data", "state"))
    row = participant(c, me, data, lead=True)

    def work():
        require(type(data["rev"]) is int and data["rev"] == row["seq"], 409, "revision_conflict")
        need(("data" in data) != ("state" in data), "data")
        if "data" in data:
            require(row["state"] == "active", 409, "archived")
            rules.valid_project(data["data"])
        else:
            need(data["state"] in ("active", "archived"), "state")
        rev = row["rev"] + 1
        c.execute("UPDATE investment_projects SET data=?,state=?,rev=?,seq=?,updated=? WHERE id=?", (
            rules.compact(data["data"]) if "data" in data else row["data"], data.get("state", row["state"]), rev, rev, now, row["id"]))
        emit(c, me, "investment_project_save", fingerprint(row["id"]), at=now)
        return dict(id=row["id"], rev=rev, seq=rev)
    return once(c, me, "project_save", data, work)


def members(c, me, data, now, mode):
    """Without `members` this returns who can be added. Members have no names, so the lead can note one."""
    fields(data, ("id",), ("rev", "request", "members"))
    require(mode == "team", 403, "access_denied")
    row = participant(c, me, data, lead=True)
    require(row["kind"] == "enterprise", 409, "personal_project")
    if "members" not in data:
        fields(data, ("id",))
        rows = c.execute("""SELECT id,role FROM members WHERE active AND role IN ('owner','member')
                            AND (expires=0 OR expires>?) ORDER BY role!='owner',id""", (now,))
        return dict(candidates=[dict(member=item["id"], role=item["role"]) for item in rows])

    def work():
        require(type(data.get("rev")) is int and data["rev"] == row["seq"], 409, "revision_conflict")
        require(row["state"] == "active", 409, "archived")
        values = data["members"]
        need(type(values) is list and 0 < len(values) <= MAX_PARTICIPANTS, "members")
        for item in values:
            need(type(item) is dict and set(item) == {"member", "name", "access", "duties"}, "members")
            need(item["access"] in ("lead", "edit", "read"), "access")
            duties = item["duties"]
            need(type(duties) is list and all(isinstance(duty, str) for duty in duties) and len(set(duties)) == len(duties)
                 and set(duties) <= DUTIES, "duties")
            need(item["access"] != "read" or "recorder" not in duties, "duties")
            need(isinstance(item["name"], str) and len(item["name"]) <= 40 and (item["name"] == "" or item["name"].isprintable()), "name")
            need(isinstance(item["member"], str), "member")
            person = Workspace.member(c, item["member"], now)
            need(person is not None and person["role"] in ("owner", "member"), "member")
        keys = [item["member"] for item in values]
        leads = [item["member"] for item in values if item["access"] == "lead"]
        need(len(set(keys)) == len(keys) and len(leads) == 1, "members")
        before = {item["member"] for item in c.execute("SELECT member FROM investment_members WHERE project=?", (row["id"],))}
        c.execute("DELETE FROM investment_members WHERE project=?", (row["id"],))
        c.executemany("INSERT INTO investment_members VALUES(?,?,?,?,?)", [
            (row["id"], item["member"], item["name"].strip(), item["access"], json.dumps(item["duties"])) for item in values])
        for gone in before - set(keys):
            c.execute("DELETE FROM investment_tracks WHERE project=? AND member=?", (row["id"], gone))
            c.execute("DELETE FROM investment_marks WHERE project=? AND member=?", (row["id"], gone))
        rev = row["rev"] + 1
        c.execute("UPDATE investment_projects SET lead=?,rev=?,seq=?,updated=? WHERE id=?", (leads[0], rev, rev, now, row["id"]))
        emit(c, me, "investment_members", fingerprint(row["id"]), at=now)
        return dict(id=row["id"], rev=rev, seq=rev)
    return once(c, me, "members", data, work)


def leave(c, member):
    """Called when a membership ends. Materials stay, and a project without its lead becomes read-only."""
    c.execute("DELETE FROM investment_tracks WHERE member=?", (member,))
    c.execute("DELETE FROM investment_marks WHERE member=? AND project IN "
              "(SELECT project FROM investment_members WHERE member=? AND access!='lead')", (member, member))
    c.execute("DELETE FROM investment_members WHERE member=? AND access!='lead'", (member,))


def orphans(c, me, role, data, now, mode):
    """The Team owner learns that a project lacks a lead, but not its name or content."""
    require(mode == "team" and role == "owner", 403, "owner_only")
    fields(data, (), ("project", "lead"))
    found = [row for row in c.execute("SELECT * FROM investment_projects WHERE kind='enterprise' ORDER BY id") if readonly(c, row)]
    if not data:
        return dict(items=[dict(project=row["id"], participants=[
            item["member"] for item in participants(c, row["id"]) if item["active"]]) for row in found])
    row = next((row for row in found if row["id"] == string(data, "project")), None)
    require(row, 404, "not_found")
    lead = string(data, "lead")
    person = c.execute("SELECT duties FROM investment_members WHERE project=? AND member=?", (row["id"], lead)).fetchone()
    require(person and Workspace.member(c, lead, now), 404, "unknown_member")
    c.execute("DELETE FROM investment_members WHERE project=? AND member=?", (row["id"], row["lead"]))
    c.execute("UPDATE investment_members SET access='lead' WHERE project=? AND member=?", (row["id"], lead))
    rev = row["rev"] + 1
    c.execute("UPDATE investment_projects SET lead=?,rev=?,seq=?,updated=? WHERE id=?", (lead, rev, rev, now, row["id"]))
    emit(c, me, "investment_orphans", fingerprint(row["id"]), at=now)
    return dict(project=row["id"], lead=lead)


# Records and materials

def write(c, me, data, now, mode):
    """Stores records, and the material they quote when it is new to the project, as one write."""
    fields(data, ("id", "request"), ("changes", "material"))
    row = participant(c, me, data, edit=True)

    def work():
        require(row["state"] == "active", 409, "archived")
        need("changes" in data or "material" in data, "changes")
        target = load(c, row)
        used = add_material(c, me, row, target, data["material"], now, mode) if "material" in data else None
        records = []
        if "changes" in data:
            people = participants(c, row["id"])
            resolutions(target, people, me, data["changes"])
            records = target.stage(data["changes"], me, {item["member"] for item in people if item["active"]}, now,
                                   lambda item: frozen(c, row["id"], item["digest"]))
            store(c, row["id"], records)
        rev = max([target.seq] + [item["seq"] for item in records])
        advance(c, row["id"], rev, now)
        emit(c, me, "investment_write", fingerprint(row["id"]), at=now)
        result = dict(id=row["id"], rev=rev, records=[[item["type"], item["id"], item["rev"]] for item in records],
                      signals=[item["id"] for item in records if item["type"] == "signal" and item["data"]["standing"] == "current"])
        if used:
            result["material"] = used
        return result
    return once(c, me, "write", data, work)


def resolutions(target, people, me, changes):
    """Only the recorder enters a resolution or corrects one."""
    if any(item["member"] == me and "recorder" in item["duties"] for item in people) or type(changes) is not list:
        return
    for change in changes:
        value = change.get("data") if type(change) is dict and change.get("type") == "decision" else None
        if type(value) is dict:
            # A correction may point at another correction. What the first one is about decides.
            seen = set()
            while type(value) is dict and value.get("kind") == "correction" and isinstance(value.get("about"), str) and value["about"] not in seen:
                seen.add(value["about"])
                about = target.record("decision", value["about"])
                value = about["data"] if about else None
            if type(value) is dict and value.get("kind") == "resolution":
                raise Refused(403, "not_recorder")


def add_material(c, me, row, target, data, now, mode):
    need(type(data) is dict, "material")
    fields(data, ("id",), ("source", "text", "summary", "kind", "title", "origin", "published", "file", "model", "export"))
    need(rules.is_id(data["id"]), "material")
    value = from_source(c, me, data, now) if "source" in data else from_text(data)
    text = value.pop("text")
    need(rules.has_text(text), "text")
    size = len(text.encode())
    limit(size <= rules.MAX_TEXT)
    digest = rules.digest(text)
    resource = value["resource"] or "text:" + digest[:32]
    model = data.get("model", "none" if mode == "team" and row["kind"] == "enterprise" else "external")
    need(isinstance(model, str) and model in LEVELS, "model")
    need(type(data.get("export", False)) is bool, "export")
    if rules.closed(value["origin"]):
        model = "none"
    kept = [item for item in target.materials.values() if not item["withdrawn"]]
    same = next((item for item in kept if item["digest"] == digest and item["resource"] == resource), None)
    if same:
        if rules.closed(value["origin"]) and not rules.closed(same["origin"]):
            # The same text, now known to come from a closed site. The stricter of the two holds.
            target.seq += 1
            c.execute("UPDATE investment_materials SET origin=?,model='none',seq=? WHERE project=? AND id=?",
                      (value["origin"], target.seq, row["id"], same["id"]))
            target.materials[same["id"]] = dict(same, origin=value["origin"], model="none", seq=target.seq)
        return same["id"]
    require(data["id"] not in target.materials, 409, "revision_conflict")
    limit(len(kept) < rules.MAX_MATERIALS)
    if not c.execute("SELECT 1 FROM investment_texts WHERE project=? AND digest=?", (row["id"], digest)).fetchone():
        total = c.execute("SELECT COALESCE(SUM(LENGTH(CAST(body AS BLOB))+LENGTH(CAST(summary AS BLOB))),0) "
                          "FROM investment_texts WHERE project=?", (row["id"],)).fetchone()[0]
        limit(total + size <= rules.MAX_TEXTS)
        body, _, brief = text.partition(rules.SEPARATOR)
        c.execute("INSERT INTO investment_texts VALUES(?,?,?,?)", (row["id"], digest, body, brief))
    target.seq += 1
    c.execute("INSERT INTO investment_materials VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,0,?,?)", (
        row["id"], data["id"], me, value["kind"], resource, value["rev"], digest, value["title"], value["origin"],
        value["published"], now, model, data.get("export", False), target.seq, value["file"]))
    target.materials[data["id"]] = material(c.execute(
        "SELECT * FROM investment_materials WHERE project=? AND id=?", (row["id"], data["id"])).fetchone())
    return data["id"]


def from_source(c, me, data, now):
    """Copies the caller's own document or programme, so the client never uploads it again."""
    from . import reading
    source = data["source"]
    fields(data, ("id", "source"), ("model", "export"))
    need(type(source) is dict and set(source) == {"kind", "id", "rev"}, "source")
    c.create_function("doc_hash", 1, fingerprint)
    c.create_function("has_text", 1, reading.has_text)
    item = reading.material(c, dict(me=me, guest=False, now=now), source)
    require(item["owner"] == me, 403, "not_owner")
    require(type(source["rev"]) is int and source["rev"] == item["rev"], 409, "revision_conflict")
    header = item["body"][:4096]
    if source["kind"] == "job":
        origin = "https://www.youtube.com/watch?v=" + item["video"] if "video" in item else ""
        kind = "transcript"
    else:
        origin, kind = header_value(header, r"链接|原文链接|url|source_url|link", r"(https?://[^\s\"'<>]+)"), "document"
    return dict(kind=kind, resource=source["kind"] + ":" + item["id"], rev=item["rev"], title=clean_title(item["title"]),
                origin=origin, published=header_value(header, r"发布时间|发布日期|日期|published|date", r"([0-9]{4}-[0-9]{2}-[0-9]{2})", rules.is_date),
                text=rules.freeze(item["body"], item["summary"]), file="")


def header_value(header, names, pattern, valid=lambda _: True):
    """Reads one named line of the front matter, or of the first line. A mention in a paragraph isn't evidence."""
    header = header[4:].partition("\n---")[0] if header.startswith("---\n") else header.split("\n", 1)[0]
    match = re.search(rf"(?im)^(?:{names})[:：]\s*[\"']?{pattern}", header)
    return match[1] if match and valid(match[1]) else ""


def clean_title(title):
    return " ".join(title.split())[:300] or "未命名"


def from_text(data):
    """Text the client extracted or the person typed. The service can't compare it with an original."""
    fields(data, ("id", "text", "title", "kind"), ("summary", "origin", "published", "file", "model", "export"))
    need(data["kind"] in ("manual", "pdf", "document", "transcript"), "kind")
    for key in ("text", "title", "summary", "origin", "published", "file"):
        need(isinstance(data.get(key, ""), str), key)
    need(rules.has_text(data["title"]), "title")
    need(len(data.get("origin", "")) <= 2048 and data.get("origin", "").isprintable(), "origin")
    need(not data.get("published") or rules.is_date(data["published"]), "published")
    need(re.fullmatch(r"(?:[0-9a-f]{64})?", data.get("file", "")), "file")
    return dict(kind=data["kind"], resource="", rev=0, title=clean_title(data["title"]), origin=data.get("origin", ""),
                published=data.get("published", ""), text=rules.freeze(data["text"], data.get("summary", "")), file=data.get("file", ""))


def one_material(c, project, data):
    row = c.execute("SELECT * FROM investment_materials WHERE project=? AND id=?", (project, string(data, "material"))).fetchone()
    require(row, 404, "not_found")
    return row


def material_read(c, me, data):
    fields(data, ("id", "material"))
    row = participant(c, me, data)
    item = one_material(c, row["id"], data)
    require(load(c, row, ("report",)).readable(item["id"]), 404, "material_withdrawn")
    text = c.execute("SELECT body,summary FROM investment_texts WHERE project=? AND digest=?", (row["id"], item["digest"])).fetchone()
    return dict(material(item), body=text["body"], summary=text["summary"])


def material_save(c, me, data, now):
    """Only the person who put a material in decides about models and export."""
    fields(data, ("id", "material", "request", "model", "export"))
    row = participant(c, me, data, edit=True)
    item = one_material(c, row["id"], data)
    require(item["owner"] == me, 403, "not_owner")
    need(isinstance(data["model"], str) and data["model"] in LEVELS, "model")
    need(type(data["export"]) is bool, "export")
    require(data["model"] == "none" or not rules.closed(item["origin"]), 409, "source_closed")

    def work():
        require(not item["withdrawn"], 404, "material_withdrawn")
        require(row["state"] == "active", 409, "archived")
        rev = row["rev"] + 1
        c.execute("UPDATE investment_materials SET model=?,export=?,seq=? WHERE project=? AND id=?",
                  (data["model"], data["export"], rev, row["id"], item["id"]))
        advance(c, row["id"], rev, now)
        emit(c, me, "investment_material_save", fingerprint(row["id"]), at=now)
        return dict(id=row["id"], rev=rev)
    return once(c, me, "material_save", data, work)


def material_withdraw(c, me, data, now):
    """Possible even when the project is archived or has lost its lead."""
    fields(data, ("id", "material", "request"), ("confirm",))
    row = participant(c, me, data)
    item = one_material(c, row["id"], data)
    require(item["owner"] == me or row["access"] == "lead", 403, "not_owner")
    need(type(data.get("confirm", False)) is bool, "confirm")
    if not data.get("confirm"):
        require(not item["withdrawn"], 404, "material_withdrawn")
        return dict(confirmed=False, **affected(load(c, row), item["id"]))

    def work():
        require(not item["withdrawn"], 404, "material_withdrawn")
        target = load(c, row)
        result = affected(target, item["id"])
        target.seq += 1
        c.execute("UPDATE investment_materials SET withdrawn=?,seq=? WHERE project=? AND id=?", (now, target.seq, row["id"], item["id"]))
        target.materials[item["id"]] = dict(target.materials[item["id"]], withdrawn=now)
        if not c.execute("SELECT 1 FROM investment_materials WHERE project=? AND digest=? AND NOT withdrawn", (row["id"], item["digest"])).fetchone():
            c.execute("DELETE FROM investment_texts WHERE project=? AND digest=?", (row["id"], item["digest"]))
        store(c, row["id"], target.refresh_signals(now))
        advance(c, row["id"], target.seq, now)
        emit(c, me, "investment_material_withdraw", fingerprint(row["id"]), at=now)
        return dict(confirmed=True, id=row["id"], rev=target.seq, **result)
    return once(c, me, "material_withdraw", data, work)


def affected(target, key):
    reports = [item for item in target.current("report") if key in item["data"]["materials"]
               or "material" in item["data"] and key in target.origins(item["data"]["material"])]
    before = {item["id"] for item in target.current("observation") if target.locked(item)}
    after = target.fork()
    after.materials[key] = dict(after.materials[key], withdrawn=1)
    return dict(evidence=sum(item["data"]["material"] == key for item in target.current("evidence")), reports=len(reports),
                observations=sum(after.locked(item) and item["id"] not in before for item in after.current("observation")))


def context(c, me, data):
    """The only way a client gets text for a model. Permissions are read again for every request."""
    fields(data, ("id", "materials", "destination"))
    row = participant(c, me, data)
    keys = data["materials"]
    need(type(keys) is list and 0 < len(keys) <= rules.MAX_MATERIALS and all(isinstance(key, str) for key in keys)
         and len(set(keys)) == len(keys), "materials")
    need(data["destination"] in ("local", "external"), "destination")
    target = load(c, row, ("report",))
    items, excluded = [], []
    for key in keys:
        item = target.materials.get(key)
        if item is None:
            excluded.append(dict(id=key, reason="missing"))
        elif not target.readable(key):
            excluded.append(dict(id=key, reason="withdrawn"))
        elif permission(target, key) < LEVELS[data["destination"]]:
            excluded.append(dict(id=key, reason="not_allowed"))
        else:
            items.append(dict(id=key, title=item["title"], digest=item["digest"], text=frozen(c, row["id"], item["digest"])))
    limit(sum(len(item["text"].encode()) for item in items) <= MAX_EXPORT)
    return dict(items=items, excluded=excluded)


def permission(target, key):
    """A report is no freer than the materials it was made from."""
    return min(0 if rules.closed(target.materials[item]["origin"]) else LEVELS[target.materials[item]["model"]] for item in target.origins(key))


# Tracking

def track(c, me, data, now):
    fields(data, ("id", "source", "keywords", "enabled"))
    row = participant(c, me, data, edit=True)
    require(row["state"] == "active", 409, "archived")
    source, keywords = string(data, "source"), data["keywords"]
    need(type(data["enabled"]) is bool, "enabled")
    need(type(keywords) is list and len(keywords) <= 20 and all(
        isinstance(word, str) and rules.has_text(word) and len(word) <= 60 and word.isprintable() for word in keywords), "keywords")
    existing = c.execute("SELECT member FROM investment_tracks WHERE project=? AND source=?", (row["id"], source)).fetchone()
    if data["enabled"]:
        require(c.execute("SELECT 1 FROM subscription_sources WHERE id=? AND owner=? AND active", (source, me)).fetchone(),
                404, "source_not_found")
        c.execute("""INSERT INTO investment_tracks VALUES(?,?,?,?,?) ON CONFLICT(project,source)
                     DO UPDATE SET keywords=excluded.keywords""",
                  (row["id"], source, me, json.dumps(list(dict.fromkeys(word.strip() for word in keywords)), ensure_ascii=False), now))
    else:
        require(existing, 404, "source_not_found")
        require(existing["member"] == me or row["access"] == "lead", 403, "not_owner")
        c.execute("DELETE FROM investment_tracks WHERE project=? AND source=?", (row["id"], source))
    advance(c, row["id"], row["rev"] + 1, now)
    emit(c, me, "investment_track", fingerprint(row["id"]), at=now)
    return dict(id=row["id"], rev=row["rev"] + 1, tracks=tracks(c, me, row["id"], now))


def tracks(c, me, project, now):
    """`gap` explains why silence is not the same as no news."""
    result = []
    for row in c.execute("""SELECT t.*,s.name,s.active,COALESCE(f.checked,0) AS checked,COALESCE(f.error,'') AS error,
                                   COALESCE(r.minutes,0) AS minutes
                            FROM investment_tracks t LEFT JOIN subscription_sources s ON s.id=t.source
                            LEFT JOIN feed_checks f ON f.source=t.source LEFT JOIN feed_rules r ON r.source=t.source
                            WHERE t.project=? ORDER BY s.name,t.source""", (project,)):
        gap = ("removed" if not row["active"] else row["error"] if row["error"]
               else "overdue" if row["minutes"] and now > max(row["checked"], row["since"]) + 2 * 60 * row["minutes"] else "")
        result.append(dict(source=row["source"], name=row["name"] or "", member=row["member"], mine=row["member"] == me,
                           keywords=json.loads(row["keywords"]), since=row["since"], checked=row["checked"],
                           interval=row["minutes"], gap=gap, enabled=True))
    return result


def updates(c, project):
    return [dict(row) for row in c.execute("""SELECT item,source,title,url,published,found,state,seq FROM investment_updates
                                              WHERE project=? ORDER BY seq DESC""", (project,))]


def known_items(c, source):
    """None when nobody tracks this source, which is the usual case."""
    if not c.execute("SELECT 1 FROM investment_tracks WHERE source=?", (source,)).fetchone():
        return None
    return {row[0] for row in c.execute("SELECT id FROM feed_items WHERE source=?", (source,))}


def discovered(c, target, known, now):
    """Runs in the transaction that records the check. A first check only sets the starting point."""
    if known is None or not target["checked"]:
        return
    fresh = [row for row in c.execute("SELECT * FROM feed_items WHERE source=? ORDER BY published,id", (target["id"],))
             if row["id"] not in known]
    if not fresh:
        return
    for row in c.execute("""SELECT t.*,p.rev FROM investment_tracks t JOIN investment_projects p ON p.id=t.project
                            WHERE t.source=? AND p.state='active'""", (target["id"],)).fetchall():
        project, rev = row["project"], row["rev"]
        words = [word.casefold() for word in json.loads(row["keywords"])]
        for item in fresh:
            # Another tracked source has already listed it.
            if c.execute("""SELECT 1 FROM feed_items WHERE id=? AND source!=? AND source IN
                            (SELECT source FROM investment_tracks WHERE project=?)""", (item["id"], target["id"], project)).fetchone():
                continue
            state = "match" if not words or any(word in item["title"].casefold() for word in words) else "other"
            saved = c.execute("INSERT OR IGNORE INTO investment_updates VALUES(?,?,?,?,?,?,?,?,?,?)", (
                project, item["id"], target["id"], item["title"], item["url"], item["published"], now, state, row["member"], rev + 1))
            rev += saved.rowcount
        if rev > row["rev"]:
            c.execute("UPDATE investment_projects SET rev=? WHERE id=?", (rev, project))
            c.execute("""DELETE FROM investment_updates WHERE project=? AND seq<=(SELECT seq FROM investment_updates
                         WHERE project=? ORDER BY seq DESC LIMIT 1 OFFSET ?)""", (project, project, MAX_UPDATES))


# Reading position and Today

def mark_of(c, me, project):
    row = c.execute("SELECT * FROM investment_marks WHERE project=? AND member=?", (project, me)).fetchone()
    return (dict(seen=row["seen"], confirmed=row["confirmed"], hidden=json.loads(row["hidden"])) if row
            else dict(seen=0, confirmed=0, hidden={}))


def mark(c, me, data, now):
    fields(data, ("id",), ("seen", "confirmed", "hide"))
    row = participant(c, me, data)
    value = mark_of(c, me, row["id"])
    need(len(data) == 2, "seen")
    for key in ("seen", "confirmed"):
        if key in data:
            need(type(data[key]) is int and data[key] >= 0, key)
            value[key] = max(value[key], min(data[key], row["rev"]))
    value["seen"] = max(value["seen"], value["confirmed"])
    today = rules.day(now, json.loads(row["data"])["timezone"])
    value["hidden"] = {key: until for key, until in value["hidden"].items() if until > today}
    if "hide" in data:
        hide = data["hide"]
        need(type(hide) is dict and set(hide) == {"key", "until"} and rules.is_date(hide["until"]), "hide")
        need(isinstance(hide["key"], str) and 0 < len(hide["key"]) <= 200 and len(value["hidden"]) < 500, "hide")
        value["hidden"][hide["key"]] = hide["until"]
    c.execute("INSERT OR REPLACE INTO investment_marks VALUES(?,?,?,?,?)",
              (row["id"], me, value["seen"], value["confirmed"], json.dumps(value["hidden"])))
    return value


def today(c, me, data, now):
    fields(data, (), ("after",))
    after = data.get("after", "")
    need(isinstance(after, str), "after")
    rows = c.execute("""SELECT p.*,m.access FROM investment_projects p JOIN investment_members m ON m.project=p.id
                        WHERE m.member=? AND p.state='active' AND p.id>? ORDER BY p.id LIMIT 51""", (me, after)).fetchall()
    items = []
    for row in rows[:50]:
        target, value = load(c, row, AGENDA), mark_of(c, me, row["id"])
        day = rules.day(now, target.zone)

        def shown(key):
            return value["hidden"].get(key, "") <= day

        signals = []
        for item in target.open_signals():
            condition = target.record("condition", item["data"]["condition"])
            if condition and shown("signal:" + item["id"]):
                signals.append(dict(id=item["id"], at=item["at"], text=condition["data"]["text"], **{
                    key: item["data"][key] for key in ("condition", "result", "periods", "window", "corrected")}))
        due = [dict(item, label=label(target.record(item["type"], item["id"]))) for item in agenda(target, day) if shown(item["key"])]
        fresh = [item for item in updates(c, row["id"]) if item["seq"] > value["seen"]]
        gaps = [item for item in tracks(c, me, row["id"], now) if item["gap"]]
        items.append(dict(id=row["id"], name=json.loads(row["data"])["name"], kind=row["kind"], rev=row["rev"], today=day,
                          readonly=readonly(c, row), signals=signals, due=due, gaps=gaps,
                          updates=[item for item in fresh if item["state"] == "match"][:20],
                          matched=sum(item["state"] == "match" for item in fresh), other=sum(item["state"] == "other" for item in fresh)))
    return dict(items=items, next=rows[49]["id"] if len(rows) > 50 else None)


def label(item):
    data = item["data"]
    return next(data[key] for key in ("topic", "statement", "question", "title", "reason") if key in data)[:200]


# Export

def export(c, me, data, now):
    """The archive has the layout of a local project folder, so it can be put into a library."""
    fields(data, ("id",), ("confirm",))
    row = participant(c, me, data)
    target = load(c, row)
    need(type(data.get("confirm", False)) is bool, "confirm")
    allowed = [key for key in target.materials if target.readable(key) and exportable(target, key)]
    excluded = [dict(id=key, title=item["title"], reason="withdrawn" if not target.readable(key) else "not_allowed")
                for key, item in target.materials.items() if key not in allowed]
    if not data.get("confirm"):
        return dict(confirmed=False, records=len(target.everything()), materials=len(allowed), excluded=excluded)
    mine = lambda who: "local" if who == me else who
    details = dict(kind=row["kind"], state=row["state"], lead=mine(row["lead"]), seq=row["seq"], data=json.loads(row["data"]))
    lines = [dict(at=row["created"], items=[dict(project=details)])]
    for item in target.materials.values():
        shown = dict(item, owner=mine(item["owner"]))
        if item["id"] not in allowed:
            shown["withdrawn"] = item["withdrawn"] or now
        lines.append(dict(at=item["added"], items=[dict(material=shown)]))
    locked = set(target.locked_figures())
    for item in sorted((version for versions in target.history.values() for version in versions), key=lambda value: value["seq"]):
        value = without_figures(target, item, locked)
        if value and "owner" in value:
            value = dict(value, owner=mine(value["owner"]))
        lines.append(dict(at=item["at"], items=[dict(record=dict(item, author=mine(item["author"]), data=value))]))
    folder = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", details["data"]["name"]).strip(". ")[:60] + "_" + row["id"][:8]
    note = "\n".join(["# " + details["data"]["name"], "", "把整个文件夹放进资料库的「研究项目」目录，就能在 Mac 上打开。", "",
                      "未包含正文的材料：" if excluded else "全部材料的正文都已包含。"]
                     + [f"- {item['title']}（{'已撤回' if item['reason'] == 'withdrawn' else '不允许导出'}）" for item in excluded]) + "\n"
    contents = {"项目.jsonl": "".join(rules.compact(dict(line, version=1, id=f"{row['id']}-{index}")) + "\n" for index, line in enumerate(lines)),
                "说明.md": note}
    for key in allowed:
        contents["原文/" + target.materials[key]["digest"] + ".txt"] = frozen(c, row["id"], target.materials[key]["digest"])
    require(sum(len(text.encode()) for text in contents.values()) <= 4 * MAX_EXPORT, 413, "export_too_large")
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, text in contents.items():
            archive.writestr(f"{folder}/{name}", text)
    require(buffer.tell() <= MAX_EXPORT, 413, "export_too_large")
    emit(c, me, "investment_export", fingerprint(row["id"]), at=now)
    return dict(confirmed=True, filename=folder + ".zip", zipBase64=base64.b64encode(buffer.getbuffer()).decode(), excluded=excluded)


def without_figures(target, item, locked):
    """The record without figures that rest only on withdrawn materials. What people wrote stays."""
    kind, value = item["type"], item["data"]
    if not value:
        return value
    if kind == "observation" and item["id"] in locked:
        return {key: field for key, field in value.items() if key != "value"} | {"missing": value.get("missing", "absent")}
    if kind == "signal":
        return dict(value, window=[{key: field for key, field in cell.items() if key != "value" or cell.get("observation") not in locked}
                                   for cell in value["window"]])
    if kind == "calculation" and target.sealed(item):
        return {key: field for key, field in value.items() if key != "result"}
    if kind == "finding" and target.hidden(item):
        return dict(value, text="材料已撤回")
    if kind == "suggestion" and "value" in value["proposal"] and not target.readable(value["material"]):
        return dict(value, proposal={key: field for key, field in value["proposal"].items() if key != "value"})
    return value


def exportable(target, key):
    return all(target.materials[item]["export"] for item in target.origins(key))


def call(c, op, user, data, now, mode):
    me = user["id"]
    name = op.removeprefix("investment_")
    if name == "list":
        return listing(c, me, data)
    if name == "create":
        return create(c, me, data, now, mode)
    if name == "get":
        return get(c, me, data, now)
    if name == "history":
        return history(c, me, data)
    if name == "write":
        return write(c, me, data, now, mode)
    if name == "material_add":
        fields(data, ("id", "request", "material"))
        return write(c, me, data, now, mode)
    if name == "project_save":
        return project_save(c, me, data, now)
    if name == "members":
        return members(c, me, data, now, mode)
    if name == "material_read":
        return material_read(c, me, data)
    if name == "material_save":
        return material_save(c, me, data, now)
    if name == "material_withdraw":
        return material_withdraw(c, me, data, now)
    if name == "context":
        return context(c, me, data)
    if name == "track":
        return track(c, me, data, now)
    if name == "today":
        return today(c, me, data, now)
    if name == "mark":
        return mark(c, me, data, now)
    if name == "export":
        return export(c, me, data, now)
    return orphans(c, me, user["role"], data, now, mode)
