"""Episode API. A preview has no network, file or queue side effects."""
import base64
import hashlib
import json
import re
import sqlite3
import time

from .member_models import chosen, name
from . import budget
from .workspace import Problem, emit, require, string


MAX_CAPTION_BYTES = 8 * 1024 * 1024
# What a worker may report. Anything else is stored as stage_failed.
REASONS = frozenset({
    "no_captions", "model_unavailable", "unavailable", "stage_failed", "youtube_access", "youtube_limited", "captions_pending",
    "captions_incomplete", "asr_missing", "audio_unavailable", "no_speech", "model_key", "model_credit", "model_limited",
    "model_refused", "model_answer", "model_down", "model_slow", "call_limit"})
LANES = ("collect", "transcribe", "summarize")
SCHEMA = """
CREATE TABLE IF NOT EXISTS job_audio(job TEXT PRIMARY KEY REFERENCES jobs(id));
CREATE TABLE IF NOT EXISTS job_podcast(job TEXT PRIMARY KEY REFERENCES jobs(id), audio TEXT NOT NULL, captions TEXT NOT NULL,
                                       form TEXT NOT NULL, duration INTEGER NOT NULL, page TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS job_media(job TEXT PRIMARY KEY REFERENCES jobs(id), duration INTEGER NOT NULL, starts TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS job_models(job TEXT PRIMARY KEY REFERENCES jobs(id), choice TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS job_steps(job TEXT REFERENCES jobs(id), key TEXT, value TEXT NOT NULL, PRIMARY KEY(job,key));
CREATE TABLE IF NOT EXISTS job_budget(job TEXT PRIMARY KEY REFERENCES jobs(id), most INTEGER NOT NULL, used INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS jobs_waiting ON jobs(created) WHERE state='queued';
-- The manuscript that a task had before its captions were asked for again. It comes back when there are no new ones.
CREATE TABLE IF NOT EXISTS job_former(job TEXT PRIMARY KEY REFERENCES jobs(id), transcript TEXT NOT NULL, summary TEXT, highlights TEXT,
                                      source TEXT, format TEXT, digest TEXT, body BLOB, duration INTEGER, starts TEXT);
CREATE TRIGGER IF NOT EXISTS job_came_back AFTER UPDATE OF state ON jobs
WHEN NEW.state IN ('failed','cancelled') AND EXISTS (SELECT 1 FROM job_former WHERE job=NEW.id) BEGIN
    INSERT OR REPLACE INTO job_captions(job,format,digest,body) SELECT job,format,digest,body FROM job_former WHERE job=NEW.id AND body IS NOT NULL;
    INSERT OR REPLACE INTO job_media SELECT job,duration,starts FROM job_former WHERE job=NEW.id AND starts IS NOT NULL;
    UPDATE jobs SET (state,transcript,summary,highlights,source)=
        (SELECT 'done',transcript,summary,highlights,source FROM job_former WHERE job=NEW.id) WHERE id=NEW.id;
    DELETE FROM job_former WHERE job=NEW.id;
END;
"""
CAPTION_FIELDS = {"rawTranscriptBase64", "rawTranscriptFormat", "rawTranscriptSHA256"}


def original_caption(result):
    """Older v1 workers omit the entire optional group. Never accept a path."""
    if CAPTION_FIELDS.isdisjoint(result):
        return None
    fmt = string(result, "rawTranscriptFormat", 3)
    require(fmt in ("txt", "vtt", "srt") and (result["source"] in ("youtube", "podcast") or fmt == "txt"))
    digest = string(result, "rawTranscriptSHA256", 64)
    encoded = string(result, "rawTranscriptBase64", 4 * ((MAX_CAPTION_BYTES + 2) // 3))
    data = base64.b64decode(encoded, validate=True)
    require(base64.b64encode(data).decode("ascii") == encoded)
    validate_original(data, digest)
    return fmt, digest, data


def validate_original(data, digest):
    require(isinstance(data, bytes) and 0 < len(data) <= MAX_CAPTION_BYTES and b"\0" not in data)
    require(hashlib.sha256(data).hexdigest() == digest)
    require(data.decode("utf-8-sig").strip())


def asr_matches(body, transcript):
    # EpisodeNotes decodes these three entities, removes speaker separators and reflows sentences.
    original = body.decode("utf-8-sig").replace("&amp;", "&").replace("&gt;", ">").replace("&lt;", "<")
    return "".join(original.replace(">>", "").split()) == "".join(transcript.split())


def reuse_asr(db, job):
    """Copy a verified collect checkpoint under the claim transaction."""
    payload = json.loads(job["payload"])
    if payload.get("allowAudio") is not True or describe(payload) != payload:
        return False
    # RSS enclosures are mutable even when their URL, GUID and duration match.
    # No audio digest is available at claim time. Keep same-job checkpoints,
    # but never borrow another job's transcript for an unverified enclosure.
    if "episode" in payload:
        return False
    rows = db.execute("""
        SELECT j.id,j.transcript,j.highlights,c.body,c.digest
        FROM jobs j JOIN job_captions c ON c.job=j.id
        WHERE j.owner=? AND j.payload=? AND j.source='local_asr'
          AND j.state IN ('queued','running','paused','pausing','failed','done')
          AND c.format='txt' AND length(c.body) BETWEEN 1 AND ?
          AND EXISTS (SELECT 1 FROM audit a WHERE a.target=j.id AND a.actor=j.owner
                      AND a.action='asr_verified' AND a.result='success')
        ORDER BY j.rowid DESC
    """, (job["owner"], job["payload"], MAX_CAPTION_BYTES))
    for row in rows:
        try:
            validate_original(row["body"], row["digest"])
            fields = dict(row)
            transcript = original_text(string(fields, "transcript", 8_000_000))
            require(asr_matches(row["body"], transcript))
            highlights = string(fields, "highlights", 20000)
            summary = dict(version=1, stage="summarize", transcript=transcript, **payload)
            require(len(json.dumps(summary, ensure_ascii=False).encode()) <= 16_777_216)
        except (Problem, UnicodeError):
            continue
        db.execute("""UPDATE jobs SET state='queued',source='local_asr',transcript=?,highlights=?
                      WHERE id=?""", (transcript, highlights, job["id"]))
        db.execute("INSERT INTO job_captions(job,format,digest,body) VALUES(?,'txt',?,?)",
                   (job["id"], row["digest"], row["body"]))
        db.execute("INSERT OR REPLACE INTO job_media SELECT ?,duration,starts FROM job_media WHERE job=?", (job["id"], row["id"]))
        replaced(db, job["id"])
        entitle(db, job["id"], (db.execute("SELECT title FROM job_titles WHERE job=?", (row["id"],)).fetchone() or [""])[0])
        emit(db, job["owner"], "asr_reused", job["id"])
        return True
    return False


def add_caption(db, result):
    row = db.execute("SELECT format,digest,body FROM job_captions WHERE job=?", (result["id"],)).fetchone()
    if row:
        result.update(rawTranscriptFormat=row["format"], rawTranscriptSHA256=row["digest"],
                      rawTranscriptBase64=base64.b64encode(row["body"]).decode("ascii"))


def describe(data):
    audio = data.get("allowAudio", False)
    require(type(audio) is bool and set(data) <= {"request", "video", "allowAudio", "model", "episode"})
    if "episode" in data:
        # An entry of the member's own subscriptions. It has no number, and older clients read an empty one.
        require(data.get("video", "") == "" and re.fullmatch(r"url:[0-9a-f]{64}", string(data, "episode")))
        return dict(video="", episode=data["episode"], allowAudio=audio)
    video = string(data, "video")
    require(re.fullmatch(r"[A-Za-z0-9_-]{11}", video))
    return dict(video=video, allowAudio=audio)


def entitle(db, key, title):
    """A task that began with a link alone gets its title later. One from a feed keeps the title it has."""
    if title:
        # A pasted link stands in for the title at first.
        db.execute("""INSERT INTO job_titles(job,title) VALUES(?,?) ON CONFLICT(job) DO UPDATE SET title=excluded.title
                      WHERE job_titles.title LIKE 'https://%'""", (key, title))


def remember_podcast(space, db, member, key, payload):
    """Keep the addresses with the task, because a feed drops old episodes. A retry takes the current ones."""
    if "episode" not in payload:
        return
    from .subscription_history import media, title_of
    require(space.own_models, 503, "worker_disabled")
    found = media(db, member, payload["episode"])
    if found:
        db.execute("INSERT OR REPLACE INTO job_podcast VALUES(?,?,?,?,?,?)", (key, *found.values()))
        if payload["allowAudio"] and found["audio"] and not found["captions"]:
            db.execute("INSERT OR IGNORE INTO job_audio VALUES(?)", (key,))
        else:
            # A retry may now have a published transcript. Drop the previous attempt's lane.
            db.execute("DELETE FROM job_audio WHERE job=?", (key,))
        entitle(db, key, title_of(db, member, payload["episode"]))
    require(db.execute("SELECT 1 FROM job_podcast WHERE job=?", (key,)).fetchone(), 404, "item_not_found")


def episode_terms(space=None, db=None, member=None):
    """The service itself charges nothing and sends no audio away. A member's own model is paid by that member."""
    terms = dict(result="private", paidModel=False, audioUploadBytes=0, modelCost=0)
    choice = chosen(space, db, member) if space else None
    if choice:
        terms.update(paidModel=True, payer="member", provider=choice["provider"], model=choice["model"])
    return terms


def original_text(transcript):
    """The manuscript without the translations below its paragraphs."""
    parts = transcript.split("\n\n")
    if len(parts) > 1 and len(parts) % 2 == 0 and all(part.startswith("> ") for part in parts[1::2]):
        return "\n\n".join(parts[::2])
    return transcript


def listens(db, key):
    return bool(db.execute("SELECT 1 FROM job_audio WHERE job=?", (key,)).fetchone())


def agree(space, db, member, key, model):
    """Remember the model that the member was shown. A client that names none knows nothing of the price."""
    if model is None:
        # Repeating a task is no new agreement to pay.
        db.execute("DELETE FROM job_models WHERE job=?", (key,))
    elif space.own_models:
        choice = chosen(space, db, member)
        require(choice and choice["model"] == model, 409, "terms_changed")
        db.execute("INSERT OR REPLACE INTO job_models VALUES(?,?)", (key, name(choice)))


def automatic_model(space, db, member):
    """The model for episodes that arrive by themselves, which needs a permission of its own."""
    choice = chosen(space, db, member)
    return choice["model"] if choice and choice["automatic"] else None


# A manuscript that was finished once can always be read again, whatever became of its summary.
ENDED = """CASE WHEN coalesce(transcript,'')!='' AND EXISTS (SELECT 1 FROM job_media WHERE job=jobs.id) THEN 'done' ELSE '{}' END"""


def agreed(space, db, member, key):
    """The member's model, if it is still the one that this task was submitted with."""
    choice = chosen(space, db, member)
    row = db.execute("SELECT choice FROM job_models WHERE job=?", (key,)).fetchone()
    return choice if choice and row and row["choice"] == name(choice) else None


def unfinished(space, db, member, row):
    """A saved manuscript whose summary can still be written."""
    return bool(row["state"] == "done" and row["transcript"] and not row["summary"] and chosen(space, db, member))


def recollectable(space, row):
    """Captions of YouTube can be fetched again, for example when they were in the language of a dub."""
    return bool(space.own_models and space.enabled and row["state"] == "done" and row["transcript"] and row["source"] == "youtube")


def recollect(space, db, key):
    """Begin the task again from its captions, and keep what it had until the new ones are there."""
    from . import relays
    db.execute("""INSERT OR REPLACE INTO job_former SELECT j.id,j.transcript,j.summary,j.highlights,j.source,c.format,c.digest,c.body,m.duration,m.starts
                  FROM jobs j LEFT JOIN job_captions c ON c.job=j.id LEFT JOIN job_media m ON m.job=j.id WHERE j.id=?""", (key,))
    for table in ("job_captions", "job_media", "job_audio"):
        db.execute(f"DELETE FROM {table} WHERE job=?", (key,))
    relays.forget(space, db, key)
    db.execute("UPDATE jobs SET state='queued',transcript=NULL,summary=NULL,highlights=NULL,source=NULL,error=NULL WHERE id=?", (key,))


def replaced(db, key):
    """A new manuscript has arrived, so the former one and the answers of the model about it are no longer needed."""
    if db.execute("DELETE FROM job_former WHERE job=?", (key,)).rowcount:
        db.execute("DELETE FROM job_steps WHERE job=?", (key,))
        db.execute("DELETE FROM job_budget WHERE job=?", (key,))


def require_local_terms():
    terms = episode_terms()
    require(terms.get("result") == "private" and terms.get("paidModel") is False
            and terms.get("audioUploadBytes") == 0 and terms.get("modelCost") == 0,
            409, "episode_terms_changed")
    return terms


def preview(space, db, member, data, quota):
    payload = describe(data)
    return dict(**payload, service=space.mode, sends=["video", "allowAudio"],
                **episode_terms(space, db, member), remaining=quota, downloadBytes=None,
                policy="captions_then_confirmed_absence" if payload["allowAudio"] else "captions_only")


def execution(space, state, stage, error, remaining, readable=False):
    """Project an owned job in the current transaction, without exposing worker paths."""
    actions = ["status"]
    reason = {"queued":"queued", "paused":"paused", "pausing":"pause_requested",
              "cancelling":"cancel_requested"}.get(state, "")
    if state == "failed":
        reason = error or "stage_failed"
    if state == "done":
        reason = error or ""
    if state in ("queued", "running", "paused", "pausing"):
        actions.append("cancel")
    if state == "done" and readable:
        actions.append("reader")
    if not space.enabled:
        if state in ("queued", "paused", "failed", "cancelled"):
            reason = "worker_disabled"
    else:
        if state == "queued" or (state == "running" and stage == "collect"):
            actions.append("pause")
        if state == "paused":
            actions.append("resume")
        if state in ("failed", "cancelled"):
            if remaining:
                actions.append("retry")
            else:
                reason = "quota_exhausted"
    return dict(location=space.mode, waitReason=reason, actions=actions)


def progress(space, key):
    words = space.progress.get(key)
    return {"progress": words} if words else {}


def waiting(space, db, member, key, now, shown):
    if space.own_models and shown["waitReason"] == "queued":
        from .relays import reason
        shown["waitReason"] = reason(db, key, member, now) or "queued"
    return shown


def recent(space, db, member, now):
    from .reading import filled
    remaining, choice = space.remaining(db, member, now), chosen(space, db, member)
    rows = db.execute(f"""SELECT id,state,created,payload,request,error,
                         {filled("transcript")} OR {filled("summary")} AS readable,{filled("summary")} AS summarized,
                         coalesce((SELECT revision FROM job_versions WHERE job=jobs.id),1) AS revision,
                         (SELECT title FROM job_titles WHERE job=jobs.id) AS title,length(CAST(transcript AS BLOB))>0 AS collected,
                         (SELECT MAX(at) FROM audit WHERE actor=? AND target=jobs.id) AS updated
                         FROM jobs WHERE owner=? ORDER BY created DESC,rowid DESC LIMIT 100""",
                      (member, member))
    items = []
    for row in rows:
        stage = "summarize" if row["collected"] else "collect"
        items.append(dict(id=row["id"], state=row["state"], revision=row["revision"], created=row["created"],
                          **({"title": row["title"]} if row["title"] else {}),
                          **progress(space, row["id"]),
                          updated=row["updated"], request=row["request"], stage=stage,
                          # Not an action of its own: older clients would run it without showing the price.
                          canSummarize=bool(choice and row["state"] == "done" and row["collected"] and not row["summarized"]),
                          **asking(db, choice, row),
                          execution=waiting(space, db, member, row["id"], now,
                                            execution(space,row["state"],stage,row["error"],remaining,row["readable"])),
                          **json.loads(row["payload"])))
    return {"items": items}


def asking(db, choice, row):
    """How many requests a new try at the summary may send, for a page that asks before it does that."""
    if not (choice and row["collected"] and not row["summarized"] and (row["state"] == "failed" or row["state"] == "done" and row["error"])):
        return {}
    return {"mostCalls": budget.counted(db.execute("SELECT transcript FROM jobs WHERE id=?", (row["id"],)).fetchone()[0])[1]}


def revision(db, key):
    row = db.execute("SELECT revision FROM job_versions WHERE job=?", (key,)).fetchone()
    return row[0] if row else 1


def batch(space, db, owner, data, now):
    """The caller holds one write transaction, including all quota and audit updates."""
    action, items = data.get("action"), data.get("items")
    require(set(data) - {"model"} == {"action","items"} and action in ("pause","resume","cancel","retry"))
    require(space.enabled or action == "cancel", 503, "worker_disabled")
    require(type(items) is list and 1 <= len(items) <= 100)
    seen = set()
    for item in items:
        require(type(item) is dict and set(item) == {"id","revision"} and type(item["revision"]) is int)
        key = string(item,"id")
        require(key not in seen)
        seen.add(key)
        row = db.execute("SELECT state FROM jobs WHERE id=? AND owner=?", (key,owner)).fetchone()
        require(row, 404, "unknown_job")
        require(revision(db,key) == item["revision"],409,"job_changed")
        if action == "cancel":
            require(row[0] in ("queued","running","paused","pausing"),409,"not_cancellable")
        if action == "pause":
            require(row[0] in ("queued","running"),409,"not_pausable")
        model = {"model": data["model"]} if action == "retry" and "model" in data else {}
        space.job(db,action,owner,{"id":key,**model},now)
    return recent(space,db,owner,now)


class Stopped(Exception):
    """The service is closing. The task stays as it is and goes on after the start."""


def _claim(space, lane):
    """Mark the next task as running. Members take turns, and one who has nothing running goes first."""
    from . import continuity, relays, storage
    waiting = {None: "", "collect": "AND coalesce(j.transcript,'')='' AND NOT EXISTS (SELECT 1 FROM job_audio WHERE job=j.id)",
               "transcribe": "AND coalesce(j.transcript,'')='' AND EXISTS (SELECT 1 FROM job_audio WHERE job=j.id)",
               "summarize": "AND coalesce(j.transcript,'')!=''"}[lane]
    now = int(time.time())
    # Release the database before running any external command.
    with space.transaction() as c:
        if space.own_models:
            relays.sweep(space, c, now)
            waiting += " AND NOT EXISTS (SELECT 1 FROM job_relay WHERE job=j.id AND given='')"
        c.create_function("served", 1, lambda owner: space.served.get(owner, 0))
        row = c.execute(f"""SELECT j.*,t.title FROM jobs j LEFT JOIN job_titles t ON t.job=j.id WHERE j.state='queued' {waiting}
                            ORDER BY (SELECT count(*) FROM jobs r WHERE r.owner=j.owner AND r.state IN ('running','pausing','cancelling')),
                                     served(j.owner),j.created,j.id LIMIT 1""").fetchone()
        if not row:
            return None, None
        key, me = row["id"], row["owner"]

        def record():
            continuity.record_activity(c, me, "task", "job", key, revision(c, key), 0, int(time.time()), None)
        if not space.member(c, me) or storage.full(c, me):
            if space.member(c, me):
                c.execute(f"UPDATE jobs SET state={ENDED.format('failed')},error='storage_limit' WHERE id=?", (key,))
                emit(c, me, "failed", key, "failed")
            else:
                c.execute(f"UPDATE jobs SET state={ENDED.format('cancelled')} WHERE id=?", (key,))
            record()
            return row, None
        space.served[me] = time.monotonic()
        stage = "summarize" if row["transcript"] else "collect"
        task = dict(version=1, stage=stage, transcript=row["transcript"], **json.loads(row["payload"]))
        if stage == "summarize" and space.own_models:
            media = c.execute("SELECT * FROM job_media WHERE job=?", (key,)).fetchone()
            task.update(model=agreed(space, c, me, key), title=row["title"] or "", source=row["source"],
                        duration=media["duration"] if media else 0, starts=json.loads(media["starts"]) if media else [],
                        steps={step["key"]: step["value"] for step in c.execute("SELECT key,value FROM job_steps WHERE job=?", (key,))})
            if not task["model"]:
                # The member has no model, or changed it after agreeing to another one. The manuscript is there to read.
                c.execute("UPDATE jobs SET state='done',error=NULL WHERE id=?", (key,))
                emit(c, me, "done", key)
                record()
                return row, None
            task["calls"] = budget.left(c, key, row["transcript"])
        if stage == "collect" and space.own_models:
            if reuse_asr(c, row):
                record()
                return row, None
            podcast = c.execute("SELECT audio,captions,form,duration FROM job_podcast WHERE job=?", (key,)).fetchone()
            if podcast:
                task["podcast"] = dict(podcast)
            elif relays.hand_over(space, c, row, now):
                return row, None
            task.update(relays.given(space, c, key))
        c.execute("UPDATE jobs SET state='running' WHERE id=?", (key,))
        record()
        emit(c, me, stage, key)
        if stage == "collect" and reuse_asr(c, row):
            return row, None
        if stage == "collect" and listens(c, key) and space.own_models:
            task["stage"] = "transcribe"
        return row, task


def _checked(task, result, own):
    """Return the caption of a collected manuscript. Raise for anything a worker must not store."""
    if task["stage"] != "summarize":
        require(result.get("source") == ("podcast" if "podcast" in task else "youtube") or (task["allowAudio"] and result.get("source") == "local_asr"))
        string(result, "transcript", 8_000_000)
        string(result, "highlights", 20000)
        # Only the manuscript goes back through the worker's 16 MiB stdin.
        summary_input = dict(task, stage="summarize", transcript=result["transcript"])
        require(len(json.dumps(summary_input, ensure_ascii=False).encode()) <= 16_777_216)
        if own:
            require(type(result.get("duration")) is int and 0 <= result["duration"] <= 864000)
            require(type(result.get("title", "")) is str and len(result.get("title", "")) <= 500)
            starts = result.get("starts")
            require(type(starts) is list and len(starts) <= 10000 and all(type(at) is int and 0 <= at <= 864000 for at in starts))
        return original_caption(result)
    string(result, "summary", 60000 if own else 10000)
    if own:
        # A translation may be added below each paragraph. Not one word of the manuscript may change.
        string(result, "transcript", 16_000_000)
        require(result["transcript"] == task["transcript"] or original_text(result["transcript"]) == task["transcript"])
    return None


def _move_marks(db, member, key, before, after):
    """Marks and the reading place follow their paragraph when translations come between."""
    from .reading import content_key, normalized
    old, new = content_key(normalized(before), ""), content_key(normalized(after["transcript"]), normalized(after["summary"]))
    paired = after["transcript"] != before
    for row in db.execute("SELECT version,state FROM reading_state WHERE member=? AND kind='job' AND resource=? AND content=?",
                          (member, key, old)).fetchall():
        state = json.loads(row["state"])
        for place in (state, *state["marks"]):
            if place["section"] == "body" and paired:
                place["paragraph"] *= 2
        db.execute("INSERT OR IGNORE INTO reading_state VALUES(?,'job',?,?,?,?)",
                   (member, key, new, row["version"], json.dumps(state, ensure_ascii=False)))


def _patiently(work):
    """A backup of a large database holds the lock for a while. Hours of work must not be lost to that."""
    for turn in range(60):
        try:
            return work()
        except sqlite3.OperationalError as problem:
            if turn == 59 or not re.search("locked|busy", str(problem)):
                raise
            time.sleep(1)


def step(space, execute, lane=None, claimed=None):
    """Run one waiting task. Return whether there was one."""
    from . import continuity, relays, storage
    if not space.has_room():
        return False
    row, task = _claim(space, lane)
    if not task:
        return bool(row)
    key, me, own = row["id"], row["owner"], space.own_models
    if claimed is not None:
        claimed.append(key)

    def cancelled():
        def look():
            with space.transaction() as db:
                current = db.execute("SELECT state FROM jobs WHERE id=?", (key,)).fetchone()
                return not current or current[0] not in ("running", "pausing") or not space.member(db, me)
        return _patiently(look)

    def note(line):
        if type(line.get("progress")) is str:
            space.progress[key] = line["progress"][:200]
        if line.get("sent") == 1:
            def count():
                with space.transaction() as db:
                    budget.spent(db, key)
            _patiently(count)
        if type(line.get("step")) is str and type(line.get("value")) is str and len(line["step"]) == 64:
            def keep():
                with space.transaction() as db:
                    if not storage.full(db, me):
                        db.execute("INSERT OR REPLACE INTO job_steps VALUES(?,?,?)", (key, line["step"], line["value"]))
            _patiently(keep)

    caption = None
    try:
        if own:
            result = execute.run(task, cancelled, note)
        else:
            result = execute.run(task, cancelled) if hasattr(execute, "run") else execute(task)
        require(type(result) is dict)
        error = result.get("error")
        if "error" in result:
            require(error in REASONS)
        else:
            caption = _checked(task, result, own)
    except Stopped:
        return True
    except Exception:
        error = "stage_failed"
    finally:
        space.progress.pop(key, None)

    def finish():
        with space.transaction() as c:
            state = c.execute("SELECT state FROM jobs WHERE id=?", (key,)).fetchone()[0]
            later = "paused" if state == "pausing" else "queued"
            full = storage.full(c, me)
            if own and task.get("given"):
                relays.forget(space, c, key)
            if state not in ("running", "pausing") or not space.member(c, me):
                c.execute(f"UPDATE jobs SET state={ENDED.format('cancelled')} WHERE id=?", (key,))
                emit(c, me, "cancelled", key)
            elif (own and task["stage"] != "summarize" and error in ("youtube_access", "youtube_limited") and not full
                  and result.get("refused") is True and "given" not in task and relays.refused(space, c, row, int(time.time()))):
                c.execute("UPDATE jobs SET state=? WHERE id=?", (later, key))
            elif own and error == "no_captions" and task["stage"] == "collect" and task["allowAudio"] and not full:
                # Recognition takes hours at times, so it has a lane of its own and holds up nobody's captions.
                c.execute("INSERT OR IGNORE INTO job_audio VALUES(?)", (key,))
                c.execute("UPDATE jobs SET state=? WHERE id=?", (later, key))
            elif own and task["stage"] == "summarize" and (error or full):
                # The manuscript is worth reading without its summary, which can be asked for again.
                c.execute("UPDATE jobs SET state='done',error=? WHERE id=?", (error or "storage_limit", key))
                emit(c, me, "done", key)
            elif error or full:
                # What is already there stays. The task can be retried once there is room.
                c.execute("UPDATE jobs SET state='failed',error=? WHERE id=?", (error or "storage_limit", key))
                emit(c, me, "failed", key, "failed")
            elif task["stage"] != "summarize":
                c.execute("UPDATE jobs SET state=?,transcript=?,source=?,highlights=? WHERE id=?",
                          (later, result["transcript"], result["source"], result["highlights"], key))
                replaced(c, key)
                if own:
                    entitle(c, key, result.get("title"))
                    c.execute("INSERT OR REPLACE INTO job_media VALUES(?,?,?)", (key, result["duration"], json.dumps(result["starts"])))
                if caption is not None:
                    c.execute("INSERT INTO job_captions(job,format,digest,body) VALUES(?,?,?,?)", (key, *caption))
                    if result["source"] == "local_asr" and result.get("asrVerified") == "1":
                        emit(c, me, "asr_verified", key)
            else:
                c.execute("UPDATE jobs SET state='done',error=NULL,summary=? WHERE id=?", (result["summary"], key))
                if own:
                    c.execute("UPDATE jobs SET transcript=? WHERE id=?", (result["transcript"], key))
                    c.execute("DELETE FROM job_steps WHERE job=?", (key,))
                    c.execute("DELETE FROM job_budget WHERE job=?", (key,))
                    _move_marks(c, me, key, task["transcript"], result)
                emit(c, me, "done", key)
            continuity.record_activity(c, me, "task", "job", key, revision(c, key), 0, int(time.time()), None)
    _patiently(finish)
    return True
