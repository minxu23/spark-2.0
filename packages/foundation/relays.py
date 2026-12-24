"""Computers at home that fetch from YouTube for this server, because YouTube often refuses servers in a data centre.

A relay asks for work and brings back a file. Its key can do nothing else, and its member can withdraw it at any time.
A relay of the owner works for every member, a relay of a member only for that member. It learns the number of a video
and nothing about who asked for it.
"""
import base64
import json
import os
from pathlib import Path
import secrets
import time

from .workspace import Problem, emit, fingerprint, require, string, uid

OPERATIONS = {"relays", "relay_add", "relay_remove"}
WORK = {"relay_check", "relay_claim", "relay_submit", "relay_audio"}
SCHEMA = """
CREATE TABLE IF NOT EXISTS relays(id TEXT PRIMARY KEY, member TEXT NOT NULL, secret TEXT NOT NULL UNIQUE, label TEXT NOT NULL,
                                  created INTEGER NOT NULL, seen INTEGER NOT NULL);
-- A task that waits for a relay, or whose file has arrived. `refused` says that YouTube already sent this server away.
CREATE TABLE IF NOT EXISTS job_relay(job TEXT PRIMARY KEY REFERENCES jobs(id), refused INTEGER NOT NULL, given TEXT NOT NULL DEFAULT '',
                                     duration INTEGER NOT NULL DEFAULT 0,
                                     due INTEGER NOT NULL DEFAULT 0, tries INTEGER NOT NULL DEFAULT 0,
                                     relay TEXT, lease TEXT UNIQUE, until INTEGER NOT NULL DEFAULT 0);
"""
MOST_RELAYS = 5
ALIVE = 1800
# So long after a refusal by YouTube the relays are asked first. Otherwise this server is faster by itself.
AVOID = 3600
PAUSE = 600
TRIES = 24
LEASE = {"captions": 900, "audio": 3600}
CAPTIONS_MOST = 8_000_000
AUDIO_MOST = 500 * 1024 * 1024
PART_MOST = 8 * 1024 * 1024
# Files that wait for the worker count in nobody's storage, so each member may have only so much of them.
WAITING_MOST = 1024 * 1024 * 1024
# Another try later can help with these. Everything else is an answer about the video.
PASSING = {"youtube_limited", "unavailable"}
FINAL = {"youtube_access", "no_captions", "captions_pending", "captions_incomplete", "audio_unavailable", "stage_failed",
         "captions_appeared"}
_SERVES = "(r.member='owner' OR r.member=j.owner)"
_WORKING = "EXISTS (SELECT 1 FROM members m WHERE m.id=r.member AND m.active)"


def _folder(space):
    return Path(space.path).parent / "relay-files"


def path(space, key):
    return _folder(space) / fingerprint(key)


def forget(space, c, key):
    c.execute("DELETE FROM job_relay WHERE job=?", (key,))
    path(space, key).unlink(missing_ok=True)


def tidy(space):
    """Remove files that no task waits for, after a start. A restored backup lacks the files, so those are fetched again."""
    with space.transaction() as c:
        for row in c.execute("SELECT job FROM job_relay WHERE given!=''").fetchall():
            if not path(space, row["job"]).is_file():
                forget(space, c, row["job"])
        kept = {fingerprint(row["job"]) for row in c.execute("SELECT job FROM job_relay")}
        for file in _folder(space).glob("*"):
            if file.name not in kept:
                file.unlink()


# For the members

def call(space, c, op, member, data, now):
    require(space.own_models, 503, "worker_disabled")
    if op == "relay_add":
        require(set(data) == {"label"})
        require(c.execute("SELECT count(*) FROM relays WHERE member=?", (member,)).fetchone()[0] < MOST_RELAYS, 409, "relay_limit")
        key, secret = uid(), "relay-" + secrets.token_urlsafe(32)
        c.execute("INSERT INTO relays VALUES(?,?,?,?,?,0)", (key, member, fingerprint(secret), string(data, "label", 100), now))
        emit(c, member, op, key, at=now)
        return dict(id=key, key=secret)
    if op == "relay_remove":
        require(set(data) == {"id"})
        require(c.execute("DELETE FROM relays WHERE id=? AND member=?", (string(data, "id"), member)).rowcount, 404, "unknown_relay")
        c.execute("UPDATE job_relay SET until=0,lease=NULL WHERE relay=?", (data["id"],))
        emit(c, member, op, data["id"], at=now)
    else:
        require(not data)
    return dict(items=[dict(row) for row in c.execute("SELECT id,label,created,seen FROM relays WHERE member=? ORDER BY created,id", (member,))],
                waiting=c.execute("""SELECT count(*) FROM job_relay w JOIN jobs j ON j.id=w.job
                                     WHERE j.owner=? AND j.state='queued' AND w.given=''""", (member,)).fetchone()[0],
                everybody=member == "owner")


def clear(c, member):
    c.execute("UPDATE job_relay SET until=0,lease=NULL WHERE relay IN (SELECT id FROM relays WHERE member=?)", (member,))
    c.execute("DELETE FROM relays WHERE member=?", (member,))


# For the queue

def _relay(c, owner, since):
    return bool(c.execute(f"SELECT 1 FROM relays r,(SELECT ? AS owner) j WHERE {_SERVES} AND {_WORKING} AND r.seen>=?",
                          (owner, since)).fetchone())


def sweep(space, c, now):
    """Give back what no relay will do, and drop what no task needs any more."""
    rows = c.execute("""SELECT w.job,w.refused,w.given,w.until,w.tries,j.owner,j.state,
                               (SELECT max(at) FROM audit WHERE target=j.id AND action IN ('submit','retry')) AS asked FROM job_relay w JOIN jobs j ON j.id=w.job
                        WHERE j.state IN ('done','failed','cancelled') OR w.given='' AND w.until<=?""", (now,)).fetchall()
    for row in rows:
        # The server tries by itself when its relay sleeps. After a refusal it waits, as long as there is a relay to wait for.
        # A relay can be refused as well, for example behind a VPN. Then the server tries again after a while, for a day at most.
        again = row["tries"] and now - space.turned_away >= AVOID and now - (row["asked"] or 0) < 86400
        if row["state"] in ("done", "failed", "cancelled") or again or not _relay(c, row["owner"], 0 if row["refused"] else now - ALIVE):
            forget(space, c, row["job"])


def hand_over(space, c, job, now):
    """Whether a relay that is at work should fetch this, because YouTube has refused this server lately."""
    if now - space.turned_away >= AVOID:
        return False
    if c.execute("SELECT 1 FROM job_relay WHERE job=?", (job["id"],)).fetchone() or not _relay(c, job["owner"], now - ALIVE):
        return False
    c.execute("INSERT INTO job_relay(job,refused) VALUES(?,0)", (job["id"],))
    return True


def refused(space, c, job, now):
    """YouTube sent this server away. Return whether a relay can take over."""
    space.turned_away = now
    forget(space, c, job["id"])
    if not _relay(c, job["owner"], 0):
        return False
    c.execute("INSERT INTO job_relay(job,refused) VALUES(?,1)", (job["id"],))
    return True


def given(space, c, key):
    """The file that a relay brought, and how long YouTube says that the episode is."""
    row = c.execute("SELECT given,duration FROM job_relay WHERE job=?", (key,)).fetchone()
    return dict(given=str(path(space, key)), expected=row["duration"]) if row and row["given"] else {}


def reason(c, key, owner, now):
    """Why a queued task waits, if it waits for a relay."""
    if not c.execute("SELECT 1 FROM job_relay WHERE job=? AND given=''", (key,)).fetchone():
        return ""
    return "relay" if _relay(c, owner, now - ALIVE) else "relay_offline"


# For the relays

def work(space, op, secret, data):
    require(type(data) is dict and isinstance(secret, str))
    now = int(time.time())
    with space.transaction(secret) as c:
        relay = c.execute(f"SELECT * FROM relays r WHERE r.secret=? AND {_WORKING}", (fingerprint(secret),)).fetchone()
        require(relay, 403, "access_denied")
        # A relay gives up for good when its key is refused, so this must not look like it.
        require(space.own_models, 503, "worker_disabled")
        c.execute("UPDATE relays SET seen=? WHERE id=?", (now, relay["id"]))
        if op == "relay_check":
            require(not data)
            return {"accepted": True}
        if op == "relay_claim":
            require(not data)
            return _claim(space, c, relay, now)
        row = c.execute("""SELECT w.*,j.owner,j.payload,j.state FROM job_relay w JOIN jobs j ON j.id=w.job
                           WHERE w.lease=? AND w.relay=?""", (string(data, "id"), relay["id"])).fetchone()
        # The task was cancelled, or another relay has it by now.
        require(row and row["given"] == "" and row["state"] == "queued", 409, "lease_lost")
        if op == "relay_audio":
            return _audio(space, c, row, data, now)
        if "error" in data:
            return _failed(space, c, row, data, now)
        return _captions(space, c, row, data)


def _claim(space, c, relay, now):
    if not space.has_room():
        return {}
    c.create_function("served", 1, lambda owner: space.served.get(owner, 0))
    row = c.execute(f"""SELECT w.job,j.owner,j.payload,EXISTS (SELECT 1 FROM job_audio a WHERE a.job=w.job) AS listens
                        FROM job_relay w JOIN jobs j ON j.id=w.job JOIN relays r ON r.id=?
                        WHERE j.state='queued' AND w.given='' AND w.due<=? AND w.until<=? AND {_SERVES}
                        ORDER BY served(j.owner),j.created,j.id LIMIT 1""", (relay["id"], now, now)).fetchone()
    if not row:
        return {}
    space.served[row["owner"]] = time.monotonic()
    want, lease = "audio" if row["listens"] else "captions", uid()
    c.execute("UPDATE job_relay SET relay=?,lease=?,until=? WHERE job=?", (relay["id"], lease, now + LEASE[want], row["job"]))
    path(space, row["job"]).unlink(missing_ok=True)
    return dict(id=lease, video=json.loads(row["payload"])["video"], want=want, titles=True)


def _write(file, content, mode):
    file.parent.mkdir(mode=0o700, exist_ok=True)
    with open(file, mode, opener=lambda name, flags: os.open(name, flags, 0o600)) as out:
        out.write(content)


def _seconds(data):
    require(type(data.get("duration")) is int and 0 <= data["duration"] <= 864000)
    return data["duration"]


def _title(data):
    """Relays from before 2026-12-24 send none."""
    title = data.get("title", "")
    require(isinstance(title, str) and len(title) <= 500)
    return title


def _bytes(value, most):
    require(isinstance(value, str) and len(value) <= most * 4 // 3 + 4, 413, "bad_size")
    try:
        content = base64.b64decode(value, validate=True)
    except ValueError:
        raise Problem(400, "invalid_request") from None
    require(0 < len(content) <= most, 413, "bad_size")
    return content


def _room(space, c, owner, size):
    waiting = c.execute("SELECT w.job FROM job_relay w JOIN jobs j ON j.id=w.job WHERE j.owner=?", (owner,)).fetchall()
    held = sum(file.stat().st_size for file in (path(space, item["job"]) for item in waiting) if file.exists())
    require(held + size <= WAITING_MOST and space.has_room(), 507, "storage_full")


def _captions(space, c, row, data):
    from . import tasks
    require(set(data) - {"title"} == {"id", "captions", "format", "duration"} and data["format"] in ("vtt", "srt"))
    tasks.entitle(c, row["job"], _title(data))
    _room(space, c, row["owner"], len(_bytes(data["captions"], CAPTIONS_MOST)) * 2)
    # The worker reads them like captions that it fetched itself, in a process of its own.
    _write(path(space, row["job"]), json.dumps(dict(captions=data["captions"], format=data["format"], duration=_seconds(data))).encode(), "wb")
    c.execute("UPDATE job_relay SET given='captions',lease=NULL,until=0 WHERE job=?", (row["job"],))
    return {"accepted": True}


def _audio(space, c, row, data, now):
    from . import tasks
    require(set(data) - {"title"} == {"id", "offset", "data", "last", "duration"} and type(data["offset"]) is int and type(data["last"]) is bool)
    require(json.loads(row["payload"])["allowAudio"] and c.execute("SELECT 1 FROM job_audio WHERE job=?", (row["job"],)).fetchone(), 409, "lease_lost")
    content, file = _bytes(data["data"], PART_MOST), path(space, row["job"])
    size = file.stat().st_size if file.exists() else 0
    require(size + len(content) <= AUDIO_MOST, 413, "bad_size")
    _room(space, c, row["owner"], len(content))
    # A part whose answer was lost comes again.
    if data["offset"] + len(content) != size or not size:
        require(data["offset"] == size, 409, "wrong_offset")
        _write(file, content, "ab")
    c.execute("UPDATE job_relay SET until=? WHERE job=?", (now + LEASE["audio"], row["job"]))
    if data["last"]:
        tasks.entitle(c, row["job"], _title(data))
        c.execute("UPDATE job_relay SET given='audio',duration=?,lease=NULL,until=0 WHERE job=?", (_seconds(data), row["job"]))
    return {"accepted": True}


def _failed(space, c, row, data, now):
    require(set(data) == {"id", "error", "refused"} and data["error"] in PASSING | FINAL and type(data["refused"]) is bool)
    error, key = data["error"], row["job"]
    path(space, key).unlink(missing_ok=True)
    c.execute("UPDATE job_relay SET lease=NULL,until=0 WHERE job=?", (key,))
    if error == "captions_appeared":
        # There was nothing to read at first, and now there is.
        c.execute("DELETE FROM job_audio WHERE job=?", (key,))
        return {"accepted": True}
    if (data["refused"] or error in PASSING) and row["tries"] + 1 < TRIES:
        # Being sent away says nothing about the video, so the task goes back into the queue for a while.
        c.execute("UPDATE job_relay SET tries=tries+1,due=? WHERE job=?", (now + PAUSE, key))
        return {"accepted": True}
    if error == "no_captions" and json.loads(row["payload"])["allowAudio"]:
        # The same relay may fetch the sound, now that there is nothing to read.
        c.execute("INSERT OR IGNORE INTO job_audio VALUES(?)", (key,))
        return {"accepted": True}
    from . import continuity, tasks
    forget(space, c, key)
    c.execute("UPDATE jobs SET state='failed',error=? WHERE id=?", (error, key))
    emit(c, row["owner"], "failed", key, "failed", at=now)
    continuity.record_activity(c, row["owner"], "task", "job", key, tasks.revision(c, key), 0, now, None)
    return {"accepted": True}
