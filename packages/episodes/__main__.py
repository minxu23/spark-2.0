"""One task per process, like the worker of the Mac: a request on standard input, lines of JSON on standard output.

Every line but the last one reports a step, so that an interrupted task does not pay for it again."""
import base64
import hashlib
import json
import os
import sys
import tempfile
import time
from threading import Lock

from . import answers, articles, captions, digest, edition, models, notes, speech
from .captions import Failure
from packages.foundation import subscription_fetch

AUDIO_MOST = 500 * 1024 * 1024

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
    if task.get("podcast"):
        return published(task["podcast"], task["allowAudio"])
    progress("正在取字幕")
    raw, form, lines, starts, duration, title = captions.fetch(task["video"])
    return dict(manuscript(raw, form, lines, starts, duration, "youtube"), title=title)


def published(podcast, listening):
    """The transcript that a podcast publishes itself. Without a usable one the sound decides."""
    if not podcast["captions"]:
        raise Failure("no_captions")
    progress("正在取文字稿")
    with tempfile.TemporaryDirectory(prefix="spark-captions-") as folder:
        path = os.path.join(folder, "captions")
        try:
            subscription_fetch.save(podcast["captions"], path, captions.MOST - 1, 60)
            with open(path, "rb") as file:
                raw = file.read()
            _, form, lines, starts, _ = captions.read(raw, podcast["form"], podcast["duration"])
        except Exception as problem:
            print("播客文字稿不可用", type(problem).__name__, file=sys.stderr, flush=True)
            # The sound helps, if there is some that may be used. Otherwise say whether another try can.
            if podcast["audio"] and listening:
                raise Failure("no_captions") from None
            if isinstance(problem, Failure):
                raise Failure("captions_incomplete" if problem.reason == "captions_incomplete" else "no_captions") from None
            raise Failure("unavailable" if isinstance(problem, OSError) else "no_captions") from None
        return manuscript(raw, form, lines, starts, podcast["duration"] or starts[-1], "podcast")


def transcribe(task):
    if not speech.installed():
        raise Failure("asr_missing")
    if task.get("given"):
        return listen(task["given"], task["expected"])
    with tempfile.TemporaryDirectory(prefix="spark-audio-") as folder:
        progress("正在下载音频")
        if task.get("podcast"):
            path = os.path.join(folder, "audio")
            try:
                whole = subscription_fetch.save(task["podcast"]["audio"], path, AUDIO_MOST, 3600)
            except Exception as problem:
                print("播客音频下载失败", type(problem).__name__, file=sys.stderr, flush=True)
                raise Failure("audio_unavailable") from None
            # Feeds get lengths wrong at times, so theirs counts only when nothing else tells a part from the whole.
            return listen(path, 0 if whole else task["podcast"]["duration"])
        try:
            path, expected, title = captions.audio(task["video"], folder, speech.LONGEST)
        except Failure as change:
            if change.reason != "captions_appeared":
                raise
            return collect(task)
        return dict(listen(path, expected), title=title)


def listen(path, expected):
    lines, starts, duration = speech.recognize(path, expected, progress)
    return manuscript("\n".join(lines).encode(), "txt", lines, starts, duration, "local_asr")


def counting(task):
    """One request of a summary. The service is told before it goes out, and no more go out than it still allows.
    A request that was sent and not answered is not repeated."""
    choice, left = task["model"], [task.get("calls")]
    if left[0] is None:
        return lambda prompt, limit: models.complete(choice, prompt, limit)
    lock = Lock()

    def spend():
        with lock:
            if left[0] <= 0:
                raise Failure("call_limit")
            left[0] -= 1
            say(sent=1)
    return lambda prompt, limit: models.complete(choice, prompt, limit, once=True, spend=spend)


def summarize(task):
    choice = task.get("model")
    if not choice:
        raise Failure("model_unavailable")
    blocks, starts, video = task["transcript"].split("\n\n"), task.get("starts") or [], task["video"]

    def link(number):
        # Times that do not belong to these chapters would lead to the wrong place.
        if video and len(starts) == len(notes.chunks(blocks, edition.CHAPTER_BUDGET)):
            return f"[{edition.clock(starts[number])}](https://www.youtube.com/watch?v={video}&t={starts[number]}s)"
        return None
    summary, body = edition.write(
        blocks, counting(task),
        "\n".join((choice["provider"], choice.get("base", ""), choice["model"])),
        saved=task.get("steps"), keep=lambda key, value: say(step=key, value=value), progress=progress,
        title=task.get("title", ""), duration=task.get("duration", 0), link=link)
    origin = {"local_asr": "服务器转写的文字", "podcast": "播客自带的文字稿"}.get(task.get("source"), "YouTube 字幕")
    return dict(summary=f"{summary}\n\n*由 {choice['model']} 根据{origin}整理，可能有误。*", transcript=body)


def article(task):
    """A summary above an article, and a translation below each paragraph in another language."""
    choice = task.get("model")
    if not choice:
        raise Failure("model_unavailable")
    return articles.write(
        task["body"], lambda prompt, limit: models.complete(choice, prompt, limit),
        "\n".join((choice["provider"], choice.get("base", ""), choice["model"])), writer=choice["model"],
        saved=task.get("steps"), keep=lambda key, value: say(step=key, value=value), progress=progress, title=task.get("title", ""))


def digests(task):
    choice = task.get("model")
    if not choice:
        raise Failure("model_unavailable")
    return digest.write(
        task["prompts"], task["checks"], lambda prompt, limit: models.complete(choice, prompt, limit, wait=900, once=True),
        "\n".join((choice["provider"], choice.get("base", ""), choice["model"])), 16000,
        saved=task.get("steps"), keep=lambda key, value: say(step=key, value=value), progress=progress)


def test(task):
    reply = models.complete(task["model"], '把 "Blue sky" 译成中文，只返回 JSON，唯一字段为字符串 translation。', 2000)
    try:
        good = edition.chinese(json.loads(edition.unwrap(reply))["translation"])
    except (ValueError, KeyError, TypeError):
        good = False
    if not good:
        raise Failure("model_answer")
    return {"ok": True}


def answer(task):
    # The service stops this stage after 15 minutes. Correcting the citations has to fit in as well.
    end = time.monotonic() + 840
    used = []
    found = answers.write(task, lambda prompt, limit: models.complete(
        task["model"], prompt, limit, wait=600, once=True, end=end, used=used.append, most=task.get("most")))
    if used and all(used):
        found["usage"] = [sum(one[0] for one in used), sum(one[1] for one in used)]
        if all(one[2] is not None for one in used):
            found["cost"] = sum(one[2] for one in used)
    return found


STAGES = dict(collect=collect, transcribe=transcribe, summarize=summarize, test=test, answer=answer, article=article, digest=digests)


def main():
    # What yt-dlp and ffmpeg write must not mix with the answer, and a tired server serves readers first.
    try:
        os.nice(10)
    except PermissionError:
        # A restricted worker can still process the request at its inherited priority.
        pass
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
