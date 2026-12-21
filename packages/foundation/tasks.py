"""Episode API. A preview has no network, file or queue side effects."""
import base64
import hashlib
import json
import re

from .workspace import Problem, emit, require, string


MAX_CAPTION_BYTES = 8 * 1024 * 1024
CAPTION_FIELDS = {"rawTranscriptBase64", "rawTranscriptFormat", "rawTranscriptSHA256"}


def original_caption(result):
    """Older v1 workers omit the entire optional group. Never accept a path."""
    if CAPTION_FIELDS.isdisjoint(result):
        return None
    fmt = string(result, "rawTranscriptFormat", 3)
    require(fmt in ("txt", "vtt", "srt") and (result["source"] == "youtube" or fmt == "txt"))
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
    rows = db.execute("""
        SELECT j.transcript,j.highlights,c.body,c.digest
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
            transcript = string(fields, "transcript", 8_000_000)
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
        emit(db, job["owner"], "asr_reused", job["id"])
        return True
    return False


def add_caption(db, result):
    row = db.execute("SELECT format,digest,body FROM job_captions WHERE job=?", (result["id"],)).fetchone()
    if row:
        result.update(rawTranscriptFormat=row["format"], rawTranscriptSHA256=row["digest"],
                      rawTranscriptBase64=base64.b64encode(row["body"]).decode("ascii"))


def describe(data):
    video = string(data, "video")
    audio = data.get("allowAudio", False)
    require(re.fullmatch(r"[A-Za-z0-9_-]{11}", video) and type(audio) is bool)
    require(set(data) <= {"request", "video", "allowAudio"})
    return dict(video=video, allowAudio=audio)


def episode_terms():
    # The bundled worker uses local ASR and a local summary. No paid execution in v1.
    return dict(result="private", paidModel=False, audioUploadBytes=0, modelCost=0)


def require_local_terms():
    terms = episode_terms()
    require(terms.get("result") == "private" and terms.get("paidModel") is False
            and terms.get("audioUploadBytes") == 0 and terms.get("modelCost") == 0,
            409, "episode_terms_changed")
    return terms


def preview(mode, data, quota):
    payload = describe(data)
    return dict(**payload, service=mode, sends=["video", "allowAudio"],
                **episode_terms(), remaining=quota, downloadBytes=None,
                policy="captions_then_confirmed_absence" if payload["allowAudio"] else "captions_only")


def execution(space, state, stage, error, remaining, readable=False):
    """Project an owned job in the current transaction, without exposing worker paths."""
    actions = ["status"]
    reason = {"queued":"queued", "paused":"paused", "pausing":"pause_requested",
              "cancelling":"cancel_requested"}.get(state, "")
    if state == "failed":
        reason = error or "stage_failed"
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


def recent(space, db, member, now):
    from .reading import has_text
    db.create_function("has_text", 1, has_text)
    remaining = space.remaining(db, member, now)
    rows = db.execute("""SELECT id,state,created,payload,request,error,
                         (has_text(transcript) OR has_text(summary)) AS readable,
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
                          updated=row["updated"], request=row["request"], stage=stage,
                          execution=execution(space,row["state"],stage,row["error"],remaining,row["readable"]),
                          **json.loads(row["payload"])))
    return {"items": items}


def revision(db, key):
    row = db.execute("SELECT revision FROM job_versions WHERE job=?", (key,)).fetchone()
    return row[0] if row else 1


def batch(space, db, owner, data, now):
    """The caller holds one write transaction, including all quota and audit updates."""
    action, items = data.get("action"), data.get("items")
    require(set(data) == {"action","items"} and action in ("pause","resume","cancel","retry"))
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
        space.job(db,action,owner,{"id":key},now)
    return recent(space,db,owner,now)
