"""Stage 16 minimal continuity loop: recent activities, personal state extensions, and handoff refs."""
import json
import secrets

from . import exact_marks, review_sessions
from .workspace import Problem, fingerprint, require, string, uid

OPERATIONS = review_sessions.OPERATIONS + (
    "continuity_list",
    "personal_get",
    "personal_patch",
    "handoff_issue",
    "handoff_resolve",
)

SCHEMA = review_sessions.SCHEMA + exact_marks.SCHEMA + """
CREATE TABLE IF NOT EXISTS continuity_activities(
    member TEXT NOT NULL,
    type TEXT NOT NULL CHECK(type IN ('reading','review','task')),
    kind TEXT NOT NULL,
    target_id TEXT NOT NULL,
    activity_id TEXT NOT NULL,
    state_version INTEGER NOT NULL,
    source_rev INTEGER NOT NULL DEFAULT 0,
    confirmed_at INTEGER NOT NULL,
    device_label TEXT,
    PRIMARY KEY(member, type, kind, target_id));
CREATE INDEX IF NOT EXISTS continuity_by_member
    ON continuity_activities(member, type, confirmed_at DESC, activity_id ASC);
CREATE TABLE IF NOT EXISTS personal_state(
    member TEXT NOT NULL,
    kind TEXT NOT NULL CHECK(kind IN ('doc','job','preferences')),
    resource TEXT NOT NULL,
    version INTEGER NOT NULL,
    source_rev INTEGER NOT NULL DEFAULT 0,
    fields TEXT NOT NULL,
    confirmed_at INTEGER NOT NULL,
    PRIMARY KEY(member, kind, resource));
CREATE TABLE IF NOT EXISTS restores(id TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS personal_writes(
    member TEXT NOT NULL,
    request TEXT NOT NULL,
    hash TEXT NOT NULL,
    result TEXT NOT NULL,
    PRIMARY KEY(member, request));
CREATE TABLE IF NOT EXISTS handoff_refs(
    ref TEXT PRIMARY KEY,
    member TEXT NOT NULL,
    type TEXT NOT NULL CHECK(type IN ('reading','review','task')),
    kind TEXT NOT NULL,
    target_id TEXT NOT NULL,
    state_version INTEGER NOT NULL,
    source_rev INTEGER NOT NULL DEFAULT 0,
    expires INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS handoff_by_member ON handoff_refs(member, expires);
"""

_RESOURCE_FIELDS = frozenset({"read", "starred", "later", "tags", "remark", "positions"})
# `pins` are the names of the sources that a member keeps in the side bar.
# `topics` holds what a member said about tags: the kind of some, and pairs that do not mean the same.
# `folding` is what a member said about short videos and recurring columns.
_PREFERENCE_FIELDS = frozenset({"appearance", "pins", "topics", "folding"})
_APPEARANCE_KEYS = frozenset({"theme", "language", "titleFont", "bodyFont"})
_POSITION_KEYS = frozenset({"rev", "section", "paragraph", "page", "ms"})
_HANDOFF_TTL = 300
# Characters of source text that one page of review sessions may check.
_REVIEW_TEXT = 16_000_000


def capabilities(available, mode, role):
    enabled = bool(available and mode in ("team", "cloud") and role in ("owner", "member"))
    return {
        "version": 1,
        "recent": enabled,
        "personal": enabled,
        "exactMarks": enabled,
        "review": enabled,
        "handoff": enabled,
    }


def record_activity(db, member, activity_type, kind, target_id, state_version, source_rev, now, device_label=None):
    existing = db.execute(
        "SELECT activity_id FROM continuity_activities WHERE member=? AND type=? AND kind=? AND target_id=?",
        (member, activity_type, kind, target_id),
    ).fetchone()
    activity_id = existing["activity_id"] if existing else uid()
    db.execute(
        """INSERT OR REPLACE INTO continuity_activities(
            member, type, kind, target_id, activity_id, state_version, source_rev, confirmed_at, device_label
        ) VALUES(?,?,?,?,?,?,?,?,?)""",
        (member, activity_type, kind, target_id, activity_id, state_version, source_rev, now, device_label),
    )


def _register_reading_functions(db):
    from .reading import doc_hash, has_text

    db.create_function("doc_hash", 1, doc_hash)
    db.create_function("has_text", 1, has_text)


def _parse_resource_target(raw):
    require(type(raw) is dict and set(raw) == {"kind", "id"})
    kind = raw.get("kind")
    require(kind in ("doc", "job"))
    return {"kind": kind, "id": string(raw, "id")}


def _parse_personal_target(raw):
    require(type(raw) is dict)
    kind = raw.get("kind")
    if kind == "preferences":
        require(set(raw) == {"kind"})
        return {"kind": "preferences"}
    return _parse_resource_target(raw)


def _job_title(db, member, job_id):
    row = db.execute(
        """SELECT COALESCE(NULLIF(t.title,''), CASE WHEN json_valid(j.payload)
           THEN CAST(json_extract(j.payload,'$.video') AS TEXT) END, j.id) AS title
           FROM jobs j LEFT JOIN job_titles t ON t.job=j.id
           WHERE j.id=? AND j.owner=?""",
        (job_id, member),
    ).fetchone()
    return row["title"] if row else None


def _validate_position_value(value):
    require(type(value) is dict and 0 < len(value) <= len(_POSITION_KEYS))
    require(set(value) <= _POSITION_KEYS)
    if "rev" in value:
        require(type(value["rev"]) is int and 0 <= value["rev"] < 2**63)
    if "section" in value:
        require(value["section"] in ("body", "summary"))
    if "paragraph" in value:
        require(type(value["paragraph"]) is int and 0 <= value["paragraph"] < 2**63)
    if "page" in value:
        require(type(value["page"]) is int and 1 <= value["page"] < 2**63)
    if "ms" in value:
        require(type(value["ms"]) is int and 0 <= value["ms"] < 2**63)


def _validate_field_value(key, value):
    if key in ("read", "starred", "later"):
        require(type(value) is bool)
    elif key == "tags":
        require(type(value) is list and len(value) <= 50)
        require(all(isinstance(t, str) and 0 < len(t) <= 64 and t.strip() for t in value))
        require(len(set(value)) == len(value))
    elif key == "remark":
        require(isinstance(value, str) and len(value) <= 4000)
    elif key == "positions":
        require(type(value) is dict and len(value) <= 32)
        for edition, pos in value.items():
            require(isinstance(edition, str) and 0 < len(edition) <= 128 and "." not in edition and edition.strip())
            _validate_position_value(pos)
    elif key == "appearance":
        require(type(value) is dict and set(value) <= _APPEARANCE_KEYS)
        for pref_val in value.values():
            require(isinstance(pref_val, str) and len(pref_val) <= 128)
    elif key == "pins":
        require(type(value) is list and len(value) <= 50 and all(isinstance(name, str) and name.strip() and len(name) <= 200 for name in value))
        require(len(set(value)) == len(value))
    elif key == "folding":
        from .folding import valid
        require(valid(value))
    elif key == "topics":
        from .lookback import KINDS
        require(type(value) is dict and set(value) <= {"kinds", "apart"})
        kinds, apart = value.get("kinds", {}), value.get("apart", [])
        require(type(kinds) is dict and len(kinds) <= 5000 and all(0 < len(name) <= 64 and kind in KINDS for name, kind in kinds.items()))
        require(type(apart) is list and len(apart) <= 2000 and all(isinstance(pair, str) and len(pair) <= 129 and pair.count("\n") == 1 for pair in apart))
    else:
        require(False)


def _continuity_list(db, user, data, now):
    from . import reading

    require(set(data) <= {"type", "after", "limit"})
    activity_type = data.get("type")
    require(activity_type in ("reading", "task", "review"))
    limit = data.get("limit", 20)
    require(type(limit) is int and 1 <= limit <= 50)
    after = data.get("after", "")
    require(isinstance(after, str) and len(after) <= 1024)
    stamp, after_id = 2**63 - 1, ""
    if after:
        try:
            cursor = json.loads(after)
        except (ValueError, RecursionError):
            require(False)
        require(
            type(cursor) is list
            and len(cursor) == 2
            and type(cursor[0]) is int
            and 0 <= cursor[0] < 2**63
            and isinstance(cursor[1], str)
            and 0 < len(cursor[1]) <= 128
        )
        stamp, after_id = cursor


    _register_reading_functions(db)
    me = user["id"]
    args = dict(me=me, guest=user["role"] == "guest", now=now)
    batch_size = max(limit * 2, 50)
    items = []
    # Bound the cost of revalidating many expired snapshots inside a transaction.
    budget = 128 if activity_type == "review" else None
    spent = []
    while len(items) <= limit:
        if budget == 0:
            return {"items": items, "next": json.dumps([stamp, after_id])}
        rows = db.execute(
            """SELECT activity_id, type, kind, target_id, state_version, source_rev, confirmed_at, device_label
               FROM continuity_activities
               WHERE member=? AND type=?
                 AND (confirmed_at < ? OR (confirmed_at = ? AND activity_id > ?))
               ORDER BY confirmed_at DESC, activity_id ASC
               LIMIT ?""",
            (me, activity_type, stamp, stamp, after_id, min(batch_size, budget or batch_size)),
        ).fetchall()
        if not rows:
            break
        for row in rows:
            position = stamp, after_id
            stamp, after_id = row["confirmed_at"], row["activity_id"]
            if activity_type == "review":
                if sum(spent) > _REVIEW_TEXT:
                    # The rest follows on the next page, so that long sources cannot hold the database.
                    return {"items": items[:limit], "next": json.dumps(position)}
                budget -= 1
                try:
                    snapshot = review_sessions.load(db, me, row["target_id"], now, spent)
                except Problem as exc:
                    if exc.code == 404:
                        continue
                    raise
                entry = dict(activityID=row["activity_id"], type="review",
                             target=dict(kind="session", id=row["target_id"]),
                             title=snapshot["content"]["title"], stateVersion=snapshot["version"],
                             confirmedAt=row["confirmed_at"])
            elif activity_type == "reading":
                try:
                    material = reading.material(db, args, {"kind": row["kind"], "id": row["target_id"]}, now=now)
                except Problem as exc:
                    if exc.code == 404:
                        continue
                    raise
                entry = {
                    "activityID": row["activity_id"],
                    "type": row["type"],
                    "target": {"kind": row["kind"], "id": row["target_id"]},
                    "title": material["title"],
                    "stateVersion": row["state_version"],
                    "sourceRev": row["source_rev"],
                    "confirmedAt": row["confirmed_at"],
                }
            else:
                if row["kind"] != "job":
                    continue
                title = _job_title(db, me, row["target_id"])
                if title is None:
                    continue
                entry = {
                    "activityID": row["activity_id"],
                    "type": row["type"],
                    "target": {"kind": row["kind"], "id": row["target_id"]},
                    "title": title,
                    "stateVersion": row["state_version"],
                    "confirmedAt": row["confirmed_at"],
                }
            if row["device_label"]:
                entry["deviceLabel"] = row["device_label"]
            items.append(entry)
            if len(items) > limit:
                break
        if budget != 0 and len(rows) < batch_size:
            break

    last = items[limit - 1] if len(items) > limit else None
    return {
        "items": items[:limit],
        "next": json.dumps([last["confirmedAt"], last["activityID"]], ensure_ascii=False) if last else None,
    }


def _personal_get(db, user, data, now):
    from . import reading

    require(set(data) == {"target"})
    target = _parse_personal_target(data.get("target"))
    me = user["id"]
    kind = target["kind"]
    if kind == "preferences":
        row = db.execute(
            "SELECT version, fields FROM personal_state WHERE member=? AND kind='preferences' AND resource=''",
            (me,),
        ).fetchone()
        return {
            "version": row["version"] if row else 0,
            "fields": json.loads(row["fields"]) if row else {},
        }

    _register_reading_functions(db)
    args = dict(me=me, guest=user["role"] == "guest", now=now)
    item = reading.material(db, args, target, now=now)
    row = db.execute(
        "SELECT version, source_rev, fields FROM personal_state WHERE member=? AND kind=? AND resource=?",
        (me, kind, target["id"]),
    ).fetchone()
    fields = json.loads(row["fields"]) if row else {}
    # The row revision can advance on a star edit. Only offsets carrying their
    # own revision of the same text are safe to resume. Keep older data at rest.
    if "positions" in fields:
        current = {name: dict(pos, rev=item["rev"]) for name, pos in fields.pop("positions").items()
                   if "rev" in pos and reading.same_text(db, item, pos["rev"])}
        if current:
            fields["positions"] = current
    marks = exact_marks.load(db, me, item)
    if marks:
        fields["marksByID"] = marks
    # Versions count on from the backup after a restore, so they cannot tell a client that newer work is missing.
    restored = db.execute("SELECT id FROM restores ORDER BY rowid DESC LIMIT 1").fetchone()
    return {
        "version": row["version"] if row else 0,
        "sourceRev": row["source_rev"] if row else item["rev"],
        # The revision that the positions of the marks belong to.
        "rev": item["rev"],
        "fields": fields,
        **({"restored": restored["id"]} if restored else {}),
    }


def _personal_patch(db, user, data, now):
    from . import reading

    require(set(data) <= {"target", "sourceRev", "baseVersion", "request", "set", "remove"})
    request = string(data, "request")
    target = _parse_personal_target(data.get("target"))
    base_version = data.get("baseVersion")
    require(type(base_version) is int and 0 <= base_version < 2**63)
    updates = data.get("set", {})
    removes = data.get("remove", [])
    require(type(updates) is dict and type(removes) is list and (updates or removes))
    require(all(isinstance(k, str) and 0 < len(k) <= 200 and k.strip() for k in removes))
    require(len(removes) <= exact_marks.LIMIT + 64)

    kind = target["kind"]
    is_prefs = kind == "preferences"
    allowed = _PREFERENCE_FIELDS if is_prefs else _RESOURCE_FIELDS
    nested_key = "appearance" if is_prefs else "positions"

    me = user["id"]
    resource = "" if is_prefs else target["id"]
    source_rev = 0
    if is_prefs:
        require("sourceRev" not in data)
    else:
        _register_reading_functions(db)
        args = dict(me=me, guest=user["role"] == "guest", now=now)
        item = reading.material(db, args, target, now=now)
        raw_rev = data.get("sourceRev")
        require(type(raw_rev) is int and 0 <= raw_rev < 2**63)
        source_rev = raw_rev

    digest = fingerprint(json.dumps(data, sort_keys=True, ensure_ascii=False))
    prev = db.execute(
        "SELECT hash, result FROM personal_writes WHERE member=? AND request=?",
        (me, request),
    ).fetchone()
    if prev:
        require(digest == prev["hash"], 409, "request_changed")
        return json.loads(prev["result"])

    marked, unmarked = {}, []
    if not is_prefs:
        require(source_rev == item["rev"], 409, "revision_conflict")
        # Exact marks have a table of their own, so that lists need not read them.
        marked = updates.get("marksByID", {})
        updates = {key: value for key, value in updates.items() if key != "marksByID"}
        unmarked = None if "marksByID" in removes else [
            exact_marks.name(path.partition(".")[2]) for path in removes if path.startswith("marksByID.")]
        removes = [path for path in removes if path != "marksByID" and not path.startswith("marksByID.")]
        require(type(marked) is dict and not (marked and unmarked is None) and not set(marked) & set(unmarked or ()))

    require(set(updates) <= allowed)
    for key, value in updates.items():
        _validate_field_value(key, value)

    remove_top = set()
    remove_nested = set()
    for path in removes:
        if path in allowed:
            remove_top.add(path)
        elif path.startswith(nested_key + "."):
            sub = path[len(nested_key) + 1 :]
            if is_prefs:
                require(sub in _APPEARANCE_KEYS)
            else:
                require(0 < len(sub) <= 128 and "." not in sub and sub.strip())
            remove_nested.add(sub)
        else:
            require(False)

    require(not (set(updates) & remove_top))
    if nested_key in updates and remove_nested:
        require(not (set(updates[nested_key]) & remove_nested))

    row = db.execute(
        "SELECT version, fields FROM personal_state WHERE member=? AND kind=? AND resource=?",
        (me, kind, resource),
    ).fetchone()
    current_version = row["version"] if row else 0
    require(base_version == current_version, 409, "revision_conflict")
    fields = json.loads(row["fields"]) if row else {}
    if marked or unmarked is None or unmarked:
        exact_marks.save(db, me, item, marked, unmarked, now)

    for key, value in updates.items():
        if key == nested_key:
            merged = dict(fields.get(nested_key, {}))
            if nested_key == "positions":
                for name, position in value.items():
                    require(position.get("rev", source_rev) == source_rev, 409, "revision_conflict")
                    merged[name] = dict(position, rev=source_rev)
            else:
                merged.update(value)
            fields[nested_key] = merged
        else:
            fields[key] = value

    for key in remove_top:
        fields.pop(key, None)
    if remove_nested and nested_key in fields:
        nested = dict(fields[nested_key])
        for sub in remove_nested:
            nested.pop(sub, None)
        if nested:
            fields[nested_key] = nested
        else:
            fields.pop(nested_key, None)

    # Validate the final set so an atomic replacement can use the freed slot.
    require(len(fields.get("positions", {})) <= 32)
    new_version = base_version + 1
    db.execute(
        """INSERT OR REPLACE INTO personal_state(member, kind, resource, version, source_rev, fields, confirmed_at)
           VALUES(?,?,?,?,?,?,?)""",
        (me, kind, resource, new_version, source_rev, json.dumps(fields, ensure_ascii=False), now),
    )
    result = {"version": new_version, "confirmedAt": now}
    db.execute(
        "INSERT INTO personal_writes(member, request, hash, result) VALUES(?,?,?,?)",
        (me, request, digest, json.dumps(result, ensure_ascii=False)),
    )
    return result


def _handoff_issue(db, user, data, now, workspace_id):
    from . import reading, tasks

    require(set(data) <= {"type", "target", "stateVersion", "sourceRev"})
    handoff_type = data.get("type")
    require(handoff_type in ("reading", "task", "review"))
    parser = review_sessions.target if handoff_type == "review" else _parse_resource_target
    target = parser(data.get("target"))
    state_version = data.get("stateVersion")
    require(type(state_version) is int and 0 <= state_version < 2**63)

    me = user["id"]
    if handoff_type == "review":
        require("sourceRev" not in data)
        _register_reading_functions(db)
        snapshot = review_sessions.load(db, me, target["id"], now)
        require(snapshot["version"] == state_version, 409, "revision_conflict")
        source_rev = 0
    elif handoff_type == "reading":
        source_rev = data.get("sourceRev")
        require(type(source_rev) is int and 0 <= source_rev < 2**63)
        _register_reading_functions(db)
        args = dict(me=me, guest=user["role"] == "guest", now=now)
        item = reading.material(db, args, target, now=now)
        require(item["rev"] == source_rev, 409, "revision_conflict")
        content = reading.content_key(item["body"], item["summary"])
        saved = db.execute(
            "SELECT version FROM reading_state WHERE member=? AND kind=? AND resource=? AND content=?",
            (me, target["kind"], target["id"], content),
        ).fetchone()
        current_version = saved["version"] if saved else 0
        require(current_version == state_version, 409, "revision_conflict")
    else:
        require("sourceRev" not in data and target["kind"] == "job")
        row = db.execute("SELECT 1 FROM jobs WHERE id=? AND owner=?", (target["id"], me)).fetchone()
        require(row, 404, "not_found")
        require(tasks.revision(db, target["id"]) == state_version, 409, "revision_conflict")
        source_rev = 0

    db.execute("DELETE FROM handoff_refs WHERE member=? AND expires<=?", (me, now))
    ref = secrets.token_urlsafe(24)
    expires = now + _HANDOFF_TTL
    db.execute(
        """INSERT INTO handoff_refs(ref, member, type, kind, target_id, state_version, source_rev, expires)
           VALUES(?,?,?,?,?,?,?,?)""",
        (ref, me, handoff_type, target["kind"], target["id"], state_version, source_rev, expires),
    )
    return {"workspace": workspace_id, "ref": ref, "expires": expires}


def _handoff_resolve(db, user, data, now):
    from . import reading

    require(set(data) == {"ref"})
    ref = string(data, "ref", 128)
    me = user["id"]
    row = db.execute(
        """SELECT type, kind, target_id, state_version, source_rev, expires
           FROM handoff_refs WHERE ref=? AND member=? AND expires>?""",
        (ref, me, now),
    ).fetchone()
    require(row, 404, "not_found")

    if row["type"] == "reading":
        _register_reading_functions(db)
        args = dict(me=me, guest=user["role"] == "guest", now=now)
        reading.material(db, args, {"kind": row["kind"], "id": row["target_id"]}, now=now)
    elif row["type"] == "review":
        _register_reading_functions(db)
        try:
            snapshot = review_sessions.load(db, me, row["target_id"], now)
        except Problem as exc:
            raise Problem(exc.code, exc.reason)
        require(snapshot["version"] == row["state_version"], 404, "not_found")
    elif row["type"] == "task":
        job = db.execute("SELECT 1 FROM jobs WHERE id=? AND owner=?", (row["target_id"], me)).fetchone()
        require(job, 404, "not_found")
    else:
        raise Problem(404, "not_found")

    result = {
        "type": row["type"],
        "target": {"kind": row["kind"], "id": row["target_id"]},
        "stateVersion": row["state_version"],
        "expires": row["expires"],
    }
    if row["type"] == "reading":
        result["sourceRev"] = row["source_rev"]
    return result


def call(db, op, user, data, now, workspace_id, device_label=None):
    if op in review_sessions.OPERATIONS:
        _register_reading_functions(db)
        result = review_sessions.call(db, op, user["id"], data, now)
        if op == "review_save" and result.pop("_created", False):
            record_activity(db, user["id"], "review", "session", data["target"]["id"],
                            result["version"], 0, now, device_label)
        return result
    if op == "continuity_list":
        return _continuity_list(db, user, data, now)
    if op == "personal_get":
        return _personal_get(db, user, data, now)
    if op == "personal_patch":
        return _personal_patch(db, user, data, now)
    if op == "handoff_issue":
        return _handoff_issue(db, user, data, now, workspace_id)
    if op == "handoff_resolve":
        return _handoff_resolve(db, user, data, now)
    raise Problem(404, "unknown_operation")
