"""One task per process, like the worker of the Mac: a request on standard input, lines of JSON on standard output.

Every line but the last one reports a step, so that an interrupted task does not pay for it again."""
import base64
import hashlib
import json
import os
import sys
import tempfile
from threading import Lock

from . import captions, edition, models, notes, speech
from .captions import Failure

_LOCK = Lock()


def say(**line):
    data = json.dumps(line, ensure_ascii=False)
    with _LOCK:
        sys.stdout.write(data + "\n")
        sys.stdout.flush()


def progress(words):
    say(progress=words)


def manuscript(raw, form, lines, starts, duration, source):
    blocks, every = notes.paragraphs("\n".join(lines))
    if not blocks:
        raise Failure("stage_failed")
    result = dict(source=source, transcript="\n\n".join(blocks), highlights="\n".join(notes.highlights(every))[:20000],
                  rawTranscriptBase64=base64.b64encode(raw).decode("ascii"), rawTranscriptFormat=form,
                  rawTranscriptSHA256=hashlib.sha256(raw).hexdigest(),
                  duration=duration, starts=notes.chapter_starts(blocks, lines, starts, edition.CHAPTER_BUDGET))
    if source == "local_asr":
        result["asrVerified"] = "1"
    return result


def collect(task):
    if task.get("given"):
        with open(task["given"], "rb") as file:
            brought = json.load(file)
        found = captions.read(base64.b64decode(brought["captions"]), brought["format"], brought["duration"])
        return manuscript(base64.b64decode(brought["captions"]), brought["format"], *found[2:], "youtube")
    progress("正在取字幕")
    raw, form, lines, starts, duration = captions.fetch(task["video"])
    return manuscript(raw, form, lines, starts, duration, "youtube")


def transcribe(task):
    if not speech.installed():
        raise Failure("asr_missing")
    if task.get("given"):
        return listen(task["given"], task["expected"])
    with tempfile.TemporaryDirectory(prefix="spark-audio-") as folder:
        progress("正在下载音频")
        try:
            path, expected = captions.audio(task["video"], folder, speech.LONGEST)
        except Failure as change:
            if change.reason != "captions_appeared":
                raise
            return collect(task)
        return listen(path, expected)


def listen(path, expected):
    lines, starts, duration = speech.recognize(path, expected, progress)
    return manuscript("\n".join(lines).encode(), "txt", lines, starts, duration, "local_asr")


def summarize(task):
    choice = task.get("model")
    if not choice:
        raise Failure("model_unavailable")
    blocks, starts, video = task["transcript"].split("\n\n"), task.get("starts") or [], task["video"]

    def link(number):
        # Times that do not belong to these chapters would lead to the wrong place.
        if len(starts) == len(notes.chunks(blocks, edition.CHAPTER_BUDGET)):
            return f"[{edition.clock(starts[number])}](https://www.youtube.com/watch?v={video}&t={starts[number]}s)"
        return None
    summary, body = edition.write(
        blocks, lambda prompt, limit: models.complete(choice, prompt, limit),
        "\n".join((choice["provider"], choice.get("base", ""), choice["model"])),
        saved=task.get("steps"), keep=lambda key, value: say(step=key, value=value), progress=progress,
        title=task.get("title", ""), duration=task.get("duration", 0), link=link)
    origin = "服务器转写的文字" if task.get("source") == "local_asr" else "YouTube 字幕"
    return dict(summary=f"{summary}\n\n*由 {choice['model']} 根据{origin}整理，可能有误。*", transcript=body)


def test(task):
    reply = models.complete(task["model"], '把 "Blue sky" 译成中文，只返回 JSON，唯一字段为字符串 translation。', 2000)
    try:
        good = edition.chinese(json.loads(edition.unwrap(reply))["translation"])
    except (ValueError, KeyError, TypeError):
        good = False
    if not good:
        raise Failure("model_answer")
    return {"ok": True}


STAGES = dict(collect=collect, transcribe=transcribe, summarize=summarize, test=test)


def main():
    # What yt-dlp and ffmpeg write must not mix with the answer, and a tired server serves readers first.
    os.nice(10)
    try:
        # When memory runs out, this process ends and not the service.
        with open("/proc/self/oom_score_adj", "w") as score:
            score.write("800")
    except OSError:
        pass
    try:
        task = json.loads(sys.stdin.buffer.read())
        result = STAGES[task["stage"]](task)
    except Failure as problem:
        # Being refused as a server is not the same as a private video.
        result = {"error": problem.reason, **({"refused": True} if problem.detail.get("refused") else {})}
    except Exception as problem:
        # Neither the text nor the key belongs into a log.
        print("节目处理异常", type(problem).__name__, file=sys.stderr, flush=True)
        result = {"error": "stage_failed"}
    say(result=result)


if __name__ == "__main__":
    main()
