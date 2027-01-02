"""Research projects of stage 19: storage, access and tracking. The rules are in investment_rules."""
import base64
import io
import json
import re
import zipfile

from . import investment_review as review
from . import investment_rules as rules
from .investment_rules import Refused, bad, need
from .workspace import Workspace, emit, fingerprint, require, string, uid

OPERATIONS = tuple("investment_" + name for name in (
    "list", "create", "get", "history", "write", "project_save", "members", "material_add", "material_read",
    "material_save", "material_withdraw", "context", "track", "today", "mark", "export", "memo_export", "lessons", "funding", "orphans"))

# What the pages of a paired phone need. Everything else about a project is done where the person signed in.
PHONE = frozenset("investment_" + name for name in ("list", "create", "get", "write", "material_read", "today"))
# It adds to these or changes them, and never deletes one.
# A text that the phone kept for a project of its own. It names no file and decides nothing about who may use it.
PHONE_TEXT = frozenset({"id", "text", "summary", "title", "kind", "origin", "published"})
PHONE_TYPES = frozenset({"thesis", "evidence", "link", "task", "metric", "observation", "decision"})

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
  seq INTEGER NOT NULL, file TEXT NOT NULL DEFAULT '', viewers TEXT NOT NULL DEFAULT '',
  excerpts TEXT NOT NULL DEFAULT '', category TEXT NOT NULL DEFAULT '', PRIMARY KEY(project, id));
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
# All versions of all records, in characters. Every write reads them, while everybody else waits.
MAX_HISTORY = 32 * 1024 * 1024
MAX_EXPORT = 8 * 1024 * 1024
PAGE_BYTES = 4 * 1024 * 1024
DUTIES = {"sponsor", "researcher", "reviewer", "recorder"}
# Only the first kind is private to its lead. A competition project has a diary without trades, and no resolution.
KINDS = ("security", "enterprise", "competition")
# What a material is, chosen by the person or suggested by the client. Empty means nobody has said.
CATEGORIES = ("disclosure", "research", "news", "interview", "policy", "technical", "data", "other")
# The largest version number a client may name, and the last moment that every time zone can show as a date.
MAX_SEQ = 1 << 53
MAX_MOMENT = 253_370_764_800
LEVELS = {"none": 0, "local": 1, "external": 2}
# What Today needs. Loading only this keeps it fast with many projects.
AGENDA = ("thesis", "condition", "task", "event", "decision", "signal", "promise", "variance", "round", "opinion", "tranche")
UNSEEN = "存在你无权查看的材料"
NOT_EXPORTED = "依据的材料不允许导出"


def initialize(c):
    """Older databases have no column for who may see a material, what is kept of a withdrawn one, or its category."""
    known = {row[1] for row in c.execute("PRAGMA table_info(investment_materials)")}
    for name in ("viewers", "excerpts", "category"):
        if name not in known:
            c.execute(f"ALTER TABLE investment_materials ADD COLUMN {name} TEXT NOT NULL DEFAULT ''")


def capabilities(available, mode, phone=False):
    """`phone` tells a paired device that it may use the operations in PHONE, `upload` that a write from it may
    carry the text of a material, as when a project of the phone is put here. The other words stay false there."""
    # `analysis` covers what stage 19B added: valuations, expectations, plans, promises and investigations.
    # `review` covers stage 19C: rounds, opinions, memos, who may see a material, and lessons across projects.
    # `categories` says that a material can carry what kind of document it is.
    # `excerpts` says that quoted passages can stay when a material is withdrawn.
    # `outlook` covers what could go right and wrong, who was interviewed, and subjects side by side.
    # `renewal` covers who answers for a resolution, who argues against it, looking back on a no, and deciding afresh.
    # `funding` covers the money of a proposal in stages.
    return dict(version=1, projects=available, outlook=available, renewal=available, funding=available, analysis=available, review=available, excerpts=available, categories=available, competition=available, participants=available and mode == "team", tracking=available, phone=phone, upload=phone)


def phone_only(op, data):
    """A phone has at most the rights of its person, and only for what its pages do."""
    require(op in PHONE, 403, "primary_only")
    if op != "investment_write" or type(data) is not dict:
        return
    changes, material = data.get("changes", []), data.get("material")
    for change in changes if type(changes) is list else ():
        if type(change) is dict:
            value = change.get("data")
            kind = change.get("type")
            require(isinstance(kind, str) and kind in PHONE_TYPES and value is not None, 403, "primary_only")
            # A resolution binds others, so it is entered where the person signed in.
            require(kind != "decision" or type(value) is dict and value.get("kind") == "diary", 403, "primary_only")
    # Who may see a material, and whether a model or an export gets it, is not decided on a phone.
    require(type(material) is not dict or set(material) <= {"id", "source"} or set(material) <= PHONE_TEXT,
            403, "primary_only")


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
                           external=details.get("external", False), secrets=details.get("secrets", ()),
                           named=rules.subject_names(details))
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
    for key in ("file", "category"):
        if not value[key]:
            del value[key]
    viewers, excerpts = value.pop("viewers"), value.pop("excerpts")
    if excerpts:
        value["excerpts"] = json.loads(excerpts)
    if viewers:
        value["viewers"] = json.loads(viewers)
    return value


class View:
    """One participant's view of a project. Sealed opinions and materials they may not see are gone from it, and records
    that repeat something of such a material lose that part. Everything a project sends out goes through here."""

    def __init__(self, full, me, now):
        self.full, self.me, self.now = full, me, now
        self.target = full.viewed(me, now)
        self.restricted = set(full.materials) - set(self.target.materials)
        self.veiled = self.target.veiled

    def record(self, item):
        """The version as this person may see it, or None."""
        if not self.full.shown(item, self.me, self.now):
            return None
        if not self.restricted or item["data"] is None:
            return item
        data = self._veil(item, item["data"])
        return None if data is None else item if data == item["data"] else dict(item, data=data)

    def _veil(self, item, value):
        kind, hidden = item["type"], self.restricted
        drop = lambda source, *names: {key: field for key, field in source.items() if key not in names}
        if kind == "evidence" and value["material"] in hidden:
            return drop(value, "note", "subject", "origin", "informant")
        if kind == "link" and self._touches(value["evidence"]):
            return drop(value, "note")
        if kind == "observation" and ("observation", item["id"]) in self.veiled:
            value = drop(value, "note", "correction", "feed")
            return drop(value, "value") | {"missing": "absent"} if "value" in value else value
        if kind == "promise" and ("promise", item["id"]) in self.veiled:
            return dict(drop(value, "speaker", "reason"), topic=UNSEEN, statement=UNSEEN)
        if kind == "calculation" and any(("observation", key) in self.veiled for key, _ in value["result"]["used"]):
            return drop(value, "result")
        if kind == "signal" and any(("observation", cell.get("observation")) in self.veiled for cell in value["window"]):
            # That there is a reminder already tells on which side of the threshold the figure lies.
            return None
        if kind == "signal" and value.get("subjects"):
            condition = self.target.record("condition", value["condition"])
            known = set(self.target.subjects(condition)) if condition else set()
            return dict(value, subjects=[name for name in value["subjects"] if name in known])
        if kind == "suggestion" and value["material"] in hidden:
            return None
        if kind == "report" and hidden & {*value["materials"], value.get("material")}:
            return dict(drop(value, "path", "document"), title=UNSEEN)
        if kind == "opinion" and hidden & set(value.get("materials", ())):
            return dict(value, points=[dict(point, text=UNSEEN) for point in value["points"]])
        if kind == "finding" and any(version["data"] and hidden & {version["data"].get("material"), *version["data"].get("materials", ())}
                                     for version in self.full.versions("finding", item["id"])):
            return dict(value, text=UNSEEN)
        if kind == "investigation":
            return dict(value, steps=[drop(step, "note") if hidden & set(step.get("materials", ())) else step for step in value["steps"]])
        if "snapshot" in value:
            kept = [entry for entry in value["snapshot"]["materials"] if entry[0] not in hidden]
            return dict(value, snapshot=dict(value["snapshot"], materials=kept))
        return value

    def _touches(self, evidence):
        """True for evidence that quotes, or once quoted, a material this person may not see."""
        return any(version["data"] and version["data"]["material"] in self.restricted for version in self.full.versions("evidence", evidence))

    def token(self):
        """Changes whenever an earlier version looks different to this person, for example when a round opens."""
        changed = [[item["type"], item["id"], item["rev"]] for versions in self.full.history.values() for item in versions
                   if self.record(item) is not item]
        return rules.digest(rules.compact(sorted(changed)))[:24] if changed else ""

    def verify(self, changes):
        """Refuses to overwrite what this person sees only in part, and to cite what they may not see."""
        if not self.restricted or type(changes) is not list:
            return
        for change in changes:
            if type(change) is not dict or not isinstance(change.get("type"), str) or not isinstance(change.get("id"), str):
                continue
            latest = self.full.record(change["type"], change["id"])
            links = [value["evidence"] for value in (latest and latest["data"], change.get("data"))
                     if change["type"] == "link" and type(value) is dict and isinstance(value.get("evidence"), str)]
            if (latest and self.record(latest) is not latest or change["type"] == "evidence" and self._touches(change["id"])
                    or any(map(self._touches, links))):
                raise Refused(403, "material_restricted", records=[change["type"] + ":" + change["id"]])
            if change["type"] in rules.RECORD_TYPES and type(change.get("data")) is dict:
                known = set(rules.validate(change["type"], sent(latest["data"])).materials) if latest else set()
                unseen = (set(rules.validate(change["type"], change["data"]).materials) - known) & self.restricted
                if unseen:
                    raise Refused(400, "missing_reference", records=["material:" + key for key in sorted(unseen)])


def sealed_rounds(c, now):
    """Fingerprints of rounds whose opinions aren't open. The audit log doesn't tell who wrote one of those."""
    found = set()
    for row in c.execute("""SELECT p.*,'' AS access FROM investment_projects p WHERE id IN
                            (SELECT project FROM investment_records WHERE type='round')""").fetchall():
        target = load(c, row, ("round", "opinion"))
        found.update(fingerprint(row["id"] + item["id"]) for item in target.current("round") if not target.opened(item, now))
    return found


def sent(data):
    return {key: value for key, value in data.items() if key not in rules.STAMPED}


def is_restricted(c, project):
    """Projects without opinions and restricted materials, which is most of them, look the same to everyone."""
    return c.execute("""SELECT 1 FROM investment_records WHERE project=? AND type='opinion'
                        UNION SELECT 1 FROM investment_materials WHERE project=? AND viewers!='' LIMIT 1""", (project, project)).fetchone() is not None


def frozen(c, project, digest):
    row = c.execute("SELECT body,summary FROM investment_texts WHERE project=? AND digest=?", (project, digest)).fetchone()
    return None if row is None else row["body"] + (rules.SEPARATOR + row["summary"] if row["summary"] else "")


def store(c, project, records):
    c.executemany("INSERT INTO investment_records VALUES(?,?,?,?,?,?,?,?)", [
        (project, item["type"], item["id"], item["rev"], item["at"], item["author"], item["seq"],
         None if item["data"] is None else rules.compact(item["data"])) for item in records])


def stored(c, project):
    """A version takes room even when it only says that something was deleted."""
    return c.execute("SELECT COALESCE(SUM(LENGTH(COALESCE(data,''))+200),0) FROM investment_records WHERE project=?", (project,)).fetchone()[0]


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
    need(data["kind"] in KINDS, "kind")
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
    fields(data, ("id",), ("since", "after", "view"))
    row = participant(c, me, data)
    since, after = data.get("since", 0), data.get("after", 0)
    need(isinstance(data.get("view", ""), str), "view")
    need(type(since) is int and 0 <= since <= MAX_SEQ, "since")
    need(type(after) is int and 0 <= after <= MAX_SEQ, "after")
    view = View(load(c, row), me, now) if is_restricted(c, row["id"]) else None
    token = view.token() if view else ""
    # Something older looks different now, so the client starts over.
    reset = since > 0 and "view" in data and data["view"] != token
    since = 0 if reset else since
    records, following = page(c.execute("SELECT * FROM investment_records WHERE project=? AND seq>? ORDER BY seq",
                                        (row["id"], max(since, after))), after)
    result = dict(project=summary(c, row), records=[item for item in map(view.record, records) if item] if view else records,
                  next=following, view=token)
    if reset:
        result["reset"] = True
    if following is not None:
        return result
    view = view or View(load(c, row), me, now)
    target = view.target
    result.update(members=participants(c, row["id"]), materials=materials(c, me, target), mark=mark_of(c, me, row["id"]),
                  tracks=tracks(c, me, row["id"], now), updates=updates(c, row["id"]), restricted=bool(view.restricted), **derived(target, now, me, view.full))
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


def derived(target, now, me, full):
    """Computed for clients that don't carry the rules themselves. Whether something is fulfilled or blocks a decision
    is the same for everyone, so that comes from the full project."""
    conditions, actual = {}, target.actual()
    for item in target.current("condition"):
        outcome, window, subjects = target.evaluate(item, actual)
        conditions[item["id"]] = dict(outcome=outcome, window=window, subjects=subjects, fulfilled=full.fulfilled(full.record("condition", item["id"])))
    independent = {}
    for link in target.current("link"):
        aim = link["data"]["target"]
        name = aim["type"] + ":" + aim["id"]
        if name not in independent:
            evidence = [item for _, item in target.evidence(aim["type"], aim["id"])]
            independent[name] = [len(evidence), len(target.sources(evidence))]
    today = rules.day(now, target.zone)
    return dict(conditions=conditions, sources=independent, today=today, due=agenda(target, today, me),
                reviews=review.reviews(full, now), memos={item["id"]: review.compiled(target, item) for item in target.current("memo")},
                blocking=[item["type"] + ":" + item["id"] for item in full.blocking()],
                funding=target.funding(), locked=target.locked_figures(), analysis=dict(
                    previews={item["id"]: target.compare(item) for item in target.current("preview")}, plan=target.plan(),
                    outdated=[item["id"] for item in target.current("calculation") if target.outdated(item)],
                    sealed=[[item["id"], item["rev"]] for key, versions in target.history.items() if key[0] == "calculation"
                            for item in versions if target.sealed(item)]))


def agenda(target, today, me):
    return [dict(key=item["key"], date=item["date"], type=item["record"]["type"], id=item["record"]["id"])
            for item in target.due(today, me)]


def history(c, me, data, now):
    fields(data, ("id",), ("type", "record", "at", "after"))
    row = participant(c, me, data)
    view = View(load(c, row), me, now) if is_restricted(c, row["id"]) else None
    seen = lambda items: [item for item in map(view.record, items) if item] if view else items
    if "at" not in data:
        need(isinstance(data.get("type"), str) and data["type"] in rules.RECORD_TYPES, "type")
        found = c.execute("SELECT * FROM investment_records WHERE project=? AND type=? AND id=? ORDER BY rev",
                          (row["id"], data["type"], string(data, "record")))
        return dict(records=seen([record(item) for item in found]))
    moment, after = data["at"], data.get("after", 0)
    need(type(moment) is int and 0 <= moment <= MAX_MOMENT, "at")
    need(type(after) is int and 0 <= after <= MAX_SEQ, "after")
    records, following = page(c.execute("""SELECT r.* FROM investment_records r JOIN (
        SELECT type,id,MAX(rev) AS rev FROM investment_records WHERE project=? AND at<=? GROUP BY type,id) last
        ON r.type=last.type AND r.id=last.id AND r.rev=last.rev
        WHERE r.project=? AND r.data IS NOT NULL AND r.seq>? ORDER BY r.seq""", (row["id"], moment, row["id"], after)), after)
    result = dict(records=seen(records), next=following)
    if following is None:
        known = [material(item) for item in c.execute("SELECT * FROM investment_materials WHERE project=? ORDER BY published,id", (row["id"],))
                 if not view or item["id"] not in view.restricted]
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
            gone = set(rules.subject_ids(json.loads(row["data"]))) - set(rules.subject_ids(data["data"]))
            if gone:
                target = load(c, row, ("metric", "outlook"))
                used = [name for subject in sorted(gone) for name in target.naming(subject)]
                if used:
                    raise Refused(409, "subject_in_use", "subjects", used)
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
    require(row["kind"] != "security", 409, "personal_project")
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
    found = [row for row in c.execute("SELECT * FROM investment_projects WHERE kind!='security' ORDER BY id") if readonly(c, row)]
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
    row = participant(c, me, data)
    if row["access"] == "read":
        # A reviewer needs no other rights to write an opinion.
        require("material" not in data and only_opinions(c, row, me, data.get("changes")), 403, "read_only")
    require(not readonly(c, row), 409, "project_readonly")

    def work():
        require(row["state"] == "active", 409, "archived")
        need("changes" in data or "material" in data, "changes")
        target = load(c, row)
        if is_restricted(c, row["id"]):
            View(target, me, now).verify(data.get("changes"))
        used = add_material(c, me, row, target, data["material"], now, mode) if "material" in data else None
        records = []
        if "changes" in data:
            people = participants(c, row["id"])
            resolutions(target, people, me, data["changes"])
            records = target.stage(data["changes"], me, {item["member"] for item in people if item["active"]}, now,
                                   lambda item: frozen(c, row["id"], item["digest"]))
            limit(stored(c, row["id"]) + sum(len(rules.compact(item["data"])) for item in records) <= MAX_HISTORY)
            store(c, row["id"], records)
            for item in records:
                target.add(item)
        rev = max([target.seq] + [item["seq"] for item in records])
        advance(c, row["id"], rev, now)
        first = [item for item in records if item["type"] == "opinion" and is_first(target, item)]
        for item in first:
            emit(c, me, "investment_opinion", fingerprint(row["id"] + round_of(target, item)), at=now)
        # One write with both would name the author of the sealed opinion, so the entry above stands for all of it.
        if not first and (records or used):
            emit(c, me, "investment_write", fingerprint(row["id"]), at=now)
        view = View(target, me, now)
        records = [item for item in records if item["type"] != "signal" or view.record(item)]
        result = dict(id=row["id"], rev=rev, records=[[item["type"], item["id"], item["rev"]] for item in records],
                      signals=[item["id"] for item in records if item["type"] == "signal" and item["data"]["standing"] == "current"])
        if used:
            result["material"] = used
        return result
    return once(c, me, "write", data, work)


def round_of(target, opinion):
    """Also of a draft that was deleted."""
    return next(item["data"]["round"] for item in reversed(target.versions("opinion", opinion["id"])) if item["data"])


def is_first(target, opinion):
    data = next(item["data"] for item in reversed(target.versions("opinion", opinion["id"])) if item["data"])
    return "to" not in data and "model" not in data


def only_opinions(c, row, me, changes):
    """True for opinions of a person in rounds that name them as a reviewer."""
    if type(changes) is not list or not changes:
        return False
    target = load(c, row, ("round", "opinion"))
    for change in changes:
        if type(change) is not dict or change.get("type") != "opinion" or not isinstance(change.get("id"), str):
            return False
        value = change.get("data") or (target.record("opinion", change["id"]) or {}).get("data")
        found = target.record("round", value["round"]) if type(value) is dict and isinstance(value.get("round"), str) else None
        if "model" in (value or ()) or not found or all(item["member"] != me for item in found["data"]["reviewers"]):
            return False
    return True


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
    fields(data, ("id",), ("source", "text", "summary", "kind", "title", "origin", "published", "file", "model", "export", "viewers", "category"))
    need(rules.is_id(data["id"]), "material")
    viewers = audience(c, row, data, mode)
    category = categorized(data)
    value = from_source(c, me, data, now) if "source" in data else from_text(data)
    text = value.pop("text")
    need(rules.has_text(text), "text")
    size = len(text.encode())
    limit(size <= rules.MAX_TEXT)
    digest = rules.digest(text)
    resource = value["resource"] or "text:" + digest[:32]
    model = data.get("model", "none" if mode == "team" and row["kind"] != "security" else "external")
    need(isinstance(model, str) and model in LEVELS, "model")
    need(type(data.get("export", False)) is bool, "export")
    if rules.closed(value["origin"]):
        model = "none"
    kept = [item for item in target.materials.values() if not item["withdrawn"]]
    same = next((item for item in kept if item["digest"] == digest and item["resource"] == resource
                 and item.get("viewers", []) == viewers and target.allowed(item["id"], me)), None)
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
    c.execute("INSERT INTO investment_materials VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,0,?,?,?,'',?)", (
        row["id"], data["id"], me, value["kind"], resource, value["rev"], digest, value["title"], value["origin"],
        value["published"], now, model, data.get("export", False), target.seq, value["file"], json.dumps(viewers) if viewers else "", category))
    target.materials[data["id"]] = material(c.execute(
        "SELECT * FROM investment_materials WHERE project=? AND id=?", (row["id"], data["id"])).fetchone())
    return data["id"]


def categorized(data):
    value = data.get("category", "")
    need(isinstance(value, str) and (not value or value in CATEGORIES), "category")
    return value


def audience(c, row, data, mode):
    """The participants who may see a material besides its owner and the lead. Empty means everyone."""
    value = data.get("viewers", [])
    need(type(value) is list and all(isinstance(item, str) for item in value) and len(set(value)) == len(value), "viewers")
    if value:
        need(mode == "team" and row["kind"] != "security", "viewers")
        need(set(value) <= {item["member"] for item in participants(c, row["id"])}, "viewers")
    return sorted(value)


def from_source(c, me, data, now):
    """Copies the caller's own document or programme, so the client never uploads it again."""
    from . import reading
    source = data["source"]
    fields(data, ("id", "source"), ("model", "export", "viewers", "category"))
    need(type(source) is dict and set(source) == {"kind", "id", "rev"}, "source")
    c.create_function("doc_hash", 1, fingerprint)
    c.create_function("has_text", 1, reading.has_text)
    item = reading.material(c, dict(me=me, guest=False, now=now), source)
    require(item["owner"] == me, 403, "not_owner")
    require(type(source["rev"]) is int and source["rev"] == item["rev"], 409, "revision_conflict")
    header = item["body"][:4096]
    if source["kind"] == "job":
        origin = "https://www.youtube.com/watch?v=" + item["video"] if "video" in item else item.get("page", "")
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
    fields(data, ("id", "text", "title", "kind"), ("summary", "origin", "published", "file", "model", "export", "viewers", "category"))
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
    target = load(c, row, ("report",))
    require(target.allowed(item["id"], me), 404, "not_found")
    require(target.readable(item["id"]), 404, "material_withdrawn")
    text = c.execute("SELECT body,summary FROM investment_texts WHERE project=? AND digest=?", (row["id"], item["digest"])).fetchone()
    return dict(material(item), body=text["body"], summary=text["summary"])


def material_save(c, me, data, now, mode):
    """Only the person who put a material in decides about models, export and who may see it."""
    fields(data, ("id", "material", "request", "model", "export"), ("viewers", "category"))
    row = participant(c, me, data, edit=True)
    item = one_material(c, row["id"], data)
    visible(c, row, me, item)
    require(item["owner"] == me, 403, "not_owner")
    viewers = json.loads(item["viewers"] or "[]")
    if "viewers" in data:
        # Someone who has left the project since can't be taken off a list that no longer shows them.
        gone = set(viewers) - {person["member"] for person in participants(c, row["id"])}
        value = data["viewers"]
        kept = [key for key in value if not (isinstance(key, str) and key in gone)] if type(value) is list else value
        # Without them the list may be empty, which would mean everyone.
        viewers = audience(c, row, dict(viewers=kept), mode) or (viewers if value else [])
    need(isinstance(data["model"], str) and data["model"] in LEVELS, "model")
    need(type(data["export"]) is bool, "export")
    category = categorized(data) if "category" in data else item["category"]
    require(data["model"] == "none" or not rules.closed(item["origin"]), 409, "source_closed")

    def work():
        require(not item["withdrawn"], 404, "material_withdrawn")
        require(row["state"] == "active", 409, "archived")
        rev = row["rev"] + 1
        c.execute("UPDATE investment_materials SET model=?,export=?,viewers=?,category=?,seq=? WHERE project=? AND id=?",
                  (data["model"], data["export"], json.dumps(viewers) if viewers else "", category, rev, row["id"], item["id"]))
        advance(c, row["id"], rev, now)
        emit(c, me, "investment_material_save", fingerprint(row["id"]), at=now)
        return dict(id=row["id"], rev=rev)
    return once(c, me, "material_save", data, work)


def visible(c, row, me, item):
    """Someone who may not see a material gets the same answer as for one that doesn't exist."""
    require(load(c, row, ("report",)).allowed(item["id"], me), 404, "not_found")


def material_withdraw(c, me, data, now):
    """Possible even when the project is archived or has lost its lead."""
    fields(data, ("id", "material", "request"), ("confirm", "excerpts"))
    row = participant(c, me, data)
    item = one_material(c, row["id"], data)
    visible(c, row, me, item)
    need(type(data.get("excerpts", True)) is bool, "excerpts")
    require(item["owner"] == me or row["access"] == "lead", 403, "not_owner")
    need(type(data.get("confirm", False)) is bool, "confirm")
    if not data.get("confirm"):
        require(not item["withdrawn"], 404, "material_withdrawn")
        target = load(c, row)
        derived = [key for key in kept_from(target, item["id"]) if target.allowed(key, me)]
        return dict(confirmed=False, **affected(target, item["id"]), derived=len(derived),
                    excerpts=target.excerpts(item["id"], frozen(c, row["id"], item["digest"])))

    def work():
        require(not item["withdrawn"], 404, "material_withdrawn")
        target = load(c, row)
        result = affected(target, item["id"])
        target.seq += 1
        kept = target.excerpts(item["id"], frozen(c, row["id"], item["digest"])) if data.get("excerpts", True) else {}
        c.execute("UPDATE investment_materials SET withdrawn=?,excerpts=?,seq=? WHERE project=? AND id=?",
                  (now, rules.compact(kept) if kept else "", target.seq, row["id"], item["id"]))
        if not data.get("excerpts", True):
            for key in kept_from(target, item["id"]):
                c.execute("UPDATE investment_materials SET excerpts='',seq=? WHERE project=? AND id=?", (target.seq, row["id"], key))
        target.materials[item["id"]] = dict(target.materials[item["id"]], withdrawn=now)
        if not c.execute("SELECT 1 FROM investment_materials WHERE project=? AND digest=? AND NOT withdrawn", (row["id"], item["digest"])).fetchone():
            c.execute("DELETE FROM investment_texts WHERE project=? AND digest=?", (row["id"], item["digest"]))
        store(c, row["id"], target.refresh_signals(now))
        advance(c, row["id"], target.seq, now)
        emit(c, me, "investment_material_withdraw", fingerprint(row["id"]), at=now)
        return dict(confirmed=True, id=row["id"], rev=target.seq, **result)
    return once(c, me, "material_withdraw", data, work)


def kept_from(target, key):
    """Withdrawn reports made from this material that still keep passages. Those can repeat its words."""
    return [name for name, item in target.materials.items() if name != key and item.get("excerpts") and key in target.origins(name)]


def affected(target, key):
    reports = [item for item in target.current("report") if key in item["data"]["materials"]
               or "material" in item["data"] and key in target.origins(item["data"]["material"])]
    after = target.fork()
    after.materials[key] = dict(after.materials[key], withdrawn=1)
    return dict(evidence=sum(item["data"]["material"] == key for item in target.current("evidence")), reports=len(reports),
                observations=len(after.unsourced() - target.unsourced()))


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
        if item is None or not target.allowed(key, me):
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


def _split(item, checked):
    """An old episode that shared the address of its show, and only got an identity of its own by an update of Spark."""
    from .subscription_history import LATE, identity, timestamp
    return identity(item["url"])[0] != item["id"] and (timestamp(item["published"]) or 0) < checked - LATE


def discovered(c, target, known, now):
    """Runs in the transaction that records the check. A first check only sets the starting point."""
    if known is None or not target["checked"]:
        return
    fresh = [row for row in c.execute("SELECT * FROM feed_items WHERE source=? ORDER BY published,id", (target["id"],))
             if row["id"] not in known and not _split(row, target["checked"])
             # Old videos that a list shows for the first time have no date. They were not just published.
             and not (row["video"] and row["initial"] == "backlog" and not row["published"])]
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
        view = View(load(c, row), me, now) if any(not target.allowed(key, me) for key in target.materials) else None
        day = rules.day(now, target.zone)

        def shown(key):
            return value["hidden"].get(key, "") <= day

        seen = view.record if view else lambda item: item
        signals = []
        for item in target.open_signals():
            condition = target.record("condition", item["data"]["condition"])
            item = seen(item)
            if item and condition and shown("signal:" + item["id"]):
                signals.append(dict(id=item["id"], at=item["at"], text=condition["data"]["text"], **{
                    key: item["data"][key] for key in ("condition", "result", "periods", "window", "corrected")}))
        due = [dict(item, label=label(seen(target.record(item["type"], item["id"])))) for item in agenda(target, day, me) if shown(item["key"])]
        fresh = [item for item in updates(c, row["id"]) if item["seq"] > value["seen"]]
        gaps = [item for item in tracks(c, me, row["id"], now) if item["gap"]]
        items.append(dict(id=row["id"], name=json.loads(row["data"])["name"], kind=row["kind"], rev=row["rev"], today=day,
                          readonly=readonly(c, row), signals=signals, due=due, gaps=gaps,
                          updates=[item for item in fresh if item["state"] == "match"][:20],
                          matched=sum(item["state"] == "match" for item in fresh), other=sum(item["state"] == "other" for item in fresh)))
    return dict(items=items, next=rows[49]["id"] if len(rows) > 50 else None)


def label(item):
    data = item["data"]
    return next(data[key] for key in ("topic", "statement", "question", "title", "reason", "name") if key in data)[:200]


# Export

def export(c, me, data, now):
    """The archive has the layout of a local project folder, so it can be put into a library."""
    fields(data, ("id",), ("confirm",))
    row = participant(c, me, data)
    view = View(load(c, row), me, now)
    target = view.target
    need(type(data.get("confirm", False)) is bool, "confirm")
    allowed = [key for key in target.materials if target.readable(key) and exportable(target, key)]
    excluded = [dict(id=key, title=item["title"], reason="withdrawn" if not target.readable(key) else "not_allowed")
                for key, item in target.materials.items() if key not in allowed]
    if view.restricted:
        excluded.append(dict(id="", title=UNSEEN, reason="restricted"))
    if not data.get("confirm"):
        return dict(confirmed=False, records=len(target.everything()), materials=len(allowed), excluded=excluded)
    mine = lambda who: "local" if who == me else who
    details = dict(kind=row["kind"], state=row["state"], lead=mine(row["lead"]), seq=row["seq"], data=json.loads(row["data"]))
    lines = [dict(at=row["created"], items=[dict(project=details)])]
    for item in target.materials.values():
        shown = dict(item, owner=mine(item["owner"]))
        shown.pop("viewers", None)
        if not exportable(target, item["id"]):
            shown.pop("excerpts", None)
        if item["id"] not in allowed:
            shown["withdrawn"] = item["withdrawn"] or now
        lines.append(dict(at=item["added"], items=[dict(material=shown)]))
    locked = set(target.locked_figures())
    for item in sorted((version for versions in target.history.values() for version in versions), key=lambda value: value["seq"]):
        item = view.record(item)
        if item is None:
            continue
        value = without_figures(target, item, locked)
        if value and item["type"] in ("opinion", "finding") and any(
                not exportable(target, key) for key in {value.get("material"), *value.get("materials", ())} - {None} if key in target.materials):
            # What a model wrote is no freer than what it was made from.
            value = (dict(value, text=NOT_EXPORTED) if item["type"] == "finding"
                     else dict(value, points=[dict(point, text=NOT_EXPORTED) for point in value["points"]]))
        if value:
            value = dict(value, **{key: mine(value[key]) for key in ("owner", "proposer") if key in value})
        if value and "reviewers" in value:
            value = dict(value, reviewers=[dict(person, member=mine(person["member"])) for person in value["reviewers"]])
        lines.append(dict(at=item["at"], items=[dict(record=dict(item, author=mine(item["author"]), data=value))]))
    folder = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", details["data"]["name"]).strip(". ")[:60] + "_" + row["id"][:8]
    note = "\n".join(["# " + details["data"]["name"], "", "把整个文件夹放进资料库的「研究项目」目录，就能在 Mac 上打开。", "",
                      "未包含正文的材料：" if excluded else "全部材料的正文都已包含。"]
                     + ["- " + item["title"] + {"withdrawn": "（已撤回）", "not_allowed": "（不允许导出）"}.get(item["reason"], "") for item in excluded]) + "\n"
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


def memo_export(c, me, data, now):
    """Clients write a memo to a file themselves. Asking first checks access once more and leaves a trace."""
    fields(data, ("id", "memo"))
    row = participant(c, me, data)
    target = View(load(c, row), me, now).target
    memo = target.record("memo", string(data, "memo"))
    require(memo, 404, "not_found")
    emit(c, me, "investment_memo_export", fingerprint(row["id"]), at=now)
    return dict(id=row["id"], memo=memo["id"], hidden=sorted(
        item["id"] for item in target.current("opinion") if not all(exportable(target, key) for key in item["data"].get("materials", ()) if key in target.materials)))


def without_figures(target, item, locked):
    """The record without what a model wrote from withdrawn materials, and without figures this person may not see."""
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
    if kind == "opinion" and target.muted(item):
        return dict(value, points=[dict(point, text="材料已撤回") for point in value["points"]])
    if kind == "suggestion" and "value" in value["proposal"] and not target.readable(value["material"]):
        return dict(value, proposal={key: field for key, field in value["proposal"].items() if key != "value"})
    return value


# Across projects

def lessons(c, me, data, now):
    """How decisions turned out, why results differed and what was turned down, in every project of this person."""
    fields(data, (), ("after",))
    after = data.get("after", "")
    need(isinstance(after, str), "after")
    rows = c.execute("""SELECT p.*,m.access FROM investment_projects p JOIN investment_members m ON m.project=p.id
                        WHERE m.member=? AND p.id>? ORDER BY p.id LIMIT 51""", (me, after)).fetchall()
    items = []
    for row in rows[:50]:
        target = load(c, row, ("decision", "variance", "metric", "memo"))
        found = [dict(record=item, about=answered(target, item), corrections=corrections(target, item))
                 for item in target.current("decision") if item["data"]["kind"] == "outcome"]
        for item in target.current("variance"):
            metric = target.record("metric", item["data"]["metric"])
            found.append(dict(record=item, about=metric["data"]["name"] if metric else "", corrections=[]))
        passed = turned_down(target, now)
        if found or passed:
            details = json.loads(row["data"])
            items.append(dict(id=row["id"], name=details["name"], kind=row["kind"], state=row["state"], timezone=details["timezone"],
                              found=[dict(entry, record={key: value if key != "data" else sent(value) for key, value in entry["record"].items()})
                                     for entry in found], **(dict(passed=passed) if passed else {})))
    return dict(items=items, next=rows[49]["id"] if len(rows) > 50 else None)


def funding(c, me, data):
    """Money of the proposals this person takes part in. Totals across them would tell of projects nobody told them about,
    so there is no other sum. What was only planned in an archived project is no longer planned."""
    fields(data, (), ("after",))
    after = data.get("after", "")
    need(isinstance(after, str), "after")
    rows = c.execute("""SELECT p.* FROM investment_projects p JOIN investment_members m ON m.project=p.id
                        WHERE m.member=? AND p.kind='enterprise' AND p.id>? ORDER BY p.id LIMIT 51""", (me, after)).fetchall()
    items = []
    for row in rows[:50]:
        found = load(c, row, ("tranche",)).funding()
        if row["state"] == "archived":
            found = [dict(item, planned="0", reserved="0") for item in found]
        if any(item[name] != "0" for item in found for name in rules.FUNDED):
            items.append(dict(id=row["id"], name=json.loads(row["data"])["name"], state=row["state"], funding=found))
    return dict(items=items, next=rows[49]["id"] if len(rows) > 50 else None)


def turned_down(target, now):
    """A project that ended in a no or not yet. Also when it is archived, where nothing else reminds of it."""
    found = target.passed()
    if not found:
        return None
    decision, outcome, memo = found["decision"], found["outcome"], target.record("memo", found["decision"]["data"].get("memo", ""))
    return dict(record=dict(decision, data=sent(decision["data"])), corrections=corrections(target, decision), memo=memo["data"]["title"] if memo else "",
                outcome=dict(outcome, data=sent(outcome["data"])) if outcome else None,
                next=found["next"], due=bool(found["next"]) and found["next"] <= rules.day(now, target.zone))


def answered(target, outcome):
    """The reason of the decision that an outcome looks back on, through corrections of it."""
    item, seen = target.record("decision", outcome["data"]["about"]), set()
    while item and item["data"]["kind"] == "correction" and item["id"] not in seen:
        seen.add(item["id"])
        item = target.record("decision", item["data"]["about"])
    return item["data"]["reason"] if item else ""


def corrections(target, outcome):
    """What was said later to correct an outcome, also corrections of a correction. Both stay visible."""
    keys, found = {outcome["id"]}, []
    for item in target.current("decision"):
        if item["data"]["kind"] == "correction" and item["data"]["about"] in keys:
            keys.add(item["id"])
            found.append(dict(at=item["at"], author=item["author"], reason=item["data"]["reason"]))
    return found


def exportable(target, key):
    return all(target.materials[item]["export"] for item in target.origins(key))


def call(c, op, user, data, now, mode, paired=False):
    if paired:
        phone_only(op, data)
    me = user["id"]
    name = op.removeprefix("investment_")
    if name == "list":
        return listing(c, me, data)
    if name == "create":
        return create(c, me, data, now, mode)
    if name == "get":
        return get(c, me, data, now)
    if name == "history":
        return history(c, me, data, now)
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
        return material_save(c, me, data, now, mode)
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
    if name == "memo_export":
        return memo_export(c, me, data, now)
    if name == "lessons":
        return lessons(c, me, data, now)
    if name == "funding":
        return funding(c, me, data)
    return orphans(c, me, user["role"], data, now, mode)
