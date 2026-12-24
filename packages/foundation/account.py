"""Cloud member self-service. A deadline never triggers data removal."""
import base64
import io
import secrets
import zipfile

from . import member_models, relays
from .workspace import cancel_jobs, emit, fingerprint, require, string

OPERATIONS = {"account_export", "account_delete_request", "account_delete_cancel"}
WAIT = 30 * 86400
MAX_BYTES = 8 * 1024 * 1024
MAX_FILES = 1000
SCOPE = "仅本人未归档 Markdown（标题、正文）和已完成节目（标题、摘要、转写、高亮）。不含附件、音视频、字幕文件、批注、研究项目、他人分享或账户信息。研究项目请在项目里单独导出。"


def status(c, me, now):
    row = c.execute("SELECT due,frozen FROM account_deletions WHERE member=?", (me,)).fetchone()
    return deadline(row[0], now, row[1]) if row else dict(deletionState="active", deletionDueAt=0)


def deadline(due, now, frozen=False):
    return dict(deletionState="pending" if not frozen and now < due else "frozen", deletionDueAt=due)


def export(c, me, now):
    from .reading import CLOSED
    buf = io.BytesIO()
    total = 0
    counts = {}
    queries = {
        # A report that quotes what this member may no longer read stays out.
        "documents": f"""SELECT title,body FROM docs d WHERE owner=:me
                         AND NOT EXISTS (SELECT 1 FROM trash WHERE doc=d.id) AND NOT {CLOSED}""",
        "programs": """SELECT t.title,j.summary,j.transcript,j.highlights FROM jobs j
                       LEFT JOIN job_titles t ON t.job=j.id WHERE j.owner=:me AND j.state='done'"""
    }
    with zipfile.ZipFile(buf, "w") as archive:
        for folder, query in queries.items():
            counts[folder] = 0
            for row in c.execute(query, dict(me=me, guest=False, now=now)):
                counts[folder] += 1
                require(sum(counts.values()) <= MAX_FILES, 413, "export_too_large")
                parts = [value or "" for value in row]
                require(total + sum(map(len, parts)) <= MAX_BYTES, 413, "export_too_large")
                content = ("# " + "\n\n".join(parts)).encode()
                total += len(content)
                require(total <= MAX_BYTES, 413, "export_too_large")
                archive.writestr(zipfile.ZipInfo(f"{folder}/{counts[folder]:04d}.md"), content)
    require(buf.tell() <= MAX_BYTES, 413, "export_too_large")
    return dict(zipBase64=base64.b64encode(buf.getbuffer()).decode(), scope=SCOPE, **counts)


def call(space, c, op, user, data, now, state):
    me = user["id"]
    if op == "account_delete_request":
        require(set(data) == {"primaryToken", "confirm"} and data["confirm"] is True)
        require(secrets.compare_digest(fingerprint(string(data, "primaryToken")), user["token"]),
                403, "invalid_primary")
        c.execute("INSERT INTO account_deletions(member,due) VALUES(?,?)", (me, now + WAIT))
        cancel_jobs(c, me)
        # Nobody could remove the key any more once the account is closed.
        member_models.forget(space, c, me)
        relays.clear(c, me)
    else:
        require(not data)
        if op == "account_export":
            result = export(c, me, now)
            emit(c, me, op, me, at=now)
            return result
        require(op == "account_delete_cancel" and state == "pending", 409, "not_pending")
        c.execute("DELETE FROM account_deletions WHERE member=?", (me,))
    emit(c, me, op, me, at=now)
    return status(c, me, now)
