"""Episode API. A preview has no network, file or queue side effects."""
import json
import re

from .workspace import require, string


def describe(data):
    video = string(data, "video")
    audio = data.get("allowAudio", False)
    require(re.fullmatch(r"[A-Za-z0-9_-]{11}", video) and type(audio) is bool)
    require(set(data) <= {"request", "video", "allowAudio"})
    return dict(video=video, allowAudio=audio)


def preview(mode, data, quota):
    payload = describe(data)
    return dict(**payload, service=mode, sends=["video", "allowAudio"],
                result="private", paidModel=False, remaining=quota, audioUploadBytes=0,
                modelCost=0, downloadBytes=None,
                policy="captions_then_confirmed_absence" if payload["allowAudio"] else "captions_only")


def recent(db, member):
    rows = db.execute("""SELECT id,state,created,payload,request,transcript IS NOT NULL AS collected,
                         (SELECT MAX(at) FROM audit WHERE actor=? AND target=jobs.id) AS updated
                         FROM jobs WHERE owner=? ORDER BY created DESC,rowid DESC LIMIT 100""",
                      (member, member))
    return {"items": [dict(id=row["id"], state=row["state"], created=row["created"],
                           updated=row["updated"], request=row["request"],
                           stage="summarize" if row["collected"] else "collect",
                           **json.loads(row["payload"])) for row in rows]}
