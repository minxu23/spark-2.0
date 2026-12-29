"""YouTube captions through yt-dlp. The rules for tracks and failures are those of the Mac (YouTubeCaptions.swift)."""
from datetime import datetime, timezone
import json
import os
from pathlib import Path
from urllib.parse import urlsplit
import re
import signal
import subprocess
import sys
import tempfile
import time

from packages.foundation.youtube_gate import RateLimited, channel_gate

MOST = 8_000_000
AUDIO_MOST = 500 * 1024 * 1024
PACING = ("--ignore-config", "--no-playlist", "--no-cache-dir", "--user-agent", "Spark/1.0", "--concurrent-fragments", "1",
          "--retries", "0", "--fragment-retries", "0", "--extractor-retries", "0", "--sleep-requests", "1")

# The relay on a Mac brings the program of yt-dlp instead of the module.
TOOL = [os.environ["SPARK_YTDLP"]] if os.environ.get("SPARK_YTDLP") else [sys.executable, "-m", "yt_dlp"]


class Failure(Exception):
    """Carries the reason code that the service stores with the task."""

    def __init__(self, reason, **detail):
        super().__init__(reason)
        self.reason, self.detail = reason, detail


def classify(message):
    """Name the failure, and say whether YouTube refuses this address, so that later requests should wait."""
    text = message.lower()

    def status(code):
        # Video identifiers and addresses can themselves contain 403 or 429.
        return text.strip() == code or re.search(r"\b(?:http(?:/[0-9.]+)?(?: error)?|status code):?\s+" + code + r"\b", text)

    if status("429") or "too many requests" in text:
        return "youtube_limited", True
    if "sign in to confirm" in text and "age" not in text or "not a bot" in text or "unusual traffic" in text:
        return "youtube_access", True
    if "private video" in text or "sign in" in text:
        return "youtube_access", False
    if status("403") or status("401"):
        return "youtube_access", True
    if "timed out" in text or "unable to download" in text or "resolve" in text:
        return "unavailable", False
    return "stage_failed", False


def _run(arguments, timeout):
    """Run yt-dlp. Return its output, and the reason of a failure with whether YouTube refuses this address."""
    # The program for the Mac starts itself a second time, so all of its processes must be ended together.
    # On the server the whole worker ends together already.
    apart = "SPARK_YTDLP" in os.environ
    with subprocess.Popen([*TOOL, *PACING, *arguments], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, start_new_session=apart) as done:
        try:
            # On a busy Mac the program alone took 16 seconds to start, and a question to YouTube half a minute.
            output, errors = done.communicate(timeout=max(timeout, 270) if apart else timeout)
        except subprocess.TimeoutExpired:
            raise Failure("unavailable") from None
        finally:
            if done.returncode is None:
                if apart:
                    os.killpg(done.pid, signal.SIGKILL)
                done.kill()
    reason, refused = classify(errors[:65536].decode("utf-8", "replace"))
    # yt-dlp can end well although YouTube answered with a check instead of the page.
    failed = done.returncode or refused or reason == "youtube_access"
    return output, reason if failed else "", refused


def tool(arguments, timeout, verify=None):
    """Run yt-dlp inside the cooldown that all YouTube requests on this computer share."""
    try:
        with channel_gate() as gate:
            output, reason, refused = _run(arguments, timeout)
            if refused:
                raise RateLimited(reason)
            if reason:
                raise Failure(reason)
            if verify is not None:
                output = verify()
                gate.calm()
            return output
    except RateLimited as refusal:
        raise Failure(str(refusal), refused=True) from None


# Tracks

def _normal(code):
    return code.lower().replace("_", "-")


def _family(code):
    language, *rest = code.split("-")
    if language == "zh":
        return "zh-hant" if {"hant", "tw", "hk", "mo"} & set(rest) else "zh-hans"
    return language


def _spoken(info):
    """The language that YouTube marks as the original among several voices, or None."""
    marked = {}
    formats = info.get("formats")
    if not isinstance(formats, list):
        return None
    for item in formats:
        if not isinstance(item, dict) or not isinstance(item.get("language"), str) or item.get("acodec") == "none":
            continue
        preference = item.get("language_preference")
        if isinstance(preference, (int, float)) and preference >= 10 or "original" in str(item.get("format_note")).lower():
            code = _normal(item["language"])
            marked.setdefault(_family(code), code)
    return next(iter(marked.values())) if len(marked) == 1 else None


def _audio_format(item):
    if not isinstance(item, dict):
        return False
    codec, url = item.get("acodec"), item.get("url")
    if not isinstance(codec, str) or codec.strip().lower() in ("", "none", "unknown"):
        return False
    if not isinstance(url, str) or any(c.isspace() for c in url):
        return False
    try:
        parts = urlsplit(url)
        return parts.scheme in ("http", "https") and bool(parts.hostname) and parts.port != 0
    except ValueError:
        return False


def select(info):
    """The best track as (code, written by a person, format). Raise no_captions only when that is certain."""
    manual, automatic = info.get("subtitles"), info.get("automatic_captions")
    if not isinstance(manual, dict) or not isinstance(automatic, dict):
        raise Failure("stage_failed")
    if info.get("availability") in ("private", "premium_only", "subscriber_only", "needs_auth") and not manual and not automatic:
        raise Failure("youtube_access")
    tracks = []
    for written, listing in ((True, manual), (False, automatic)):
        for code, variants in listing.items():
            if code == "live_chat" or not re.fullmatch(r"[a-zA-Z][a-zA-Z0-9_-]{0,39}", code) or not isinstance(variants, list):
                continue
            formats = {item.get("ext") for item in variants if isinstance(item, dict)}
            form = next((name for name in ("vtt", "srt") if name in formats), None)
            if form:
                tracks.append((code, written, form))
    # The language of the whole listing is that of the format yt-dlp would download, which can be a dub.
    spoken = _spoken(info)
    reported = spoken or (_normal(info["language"]) if isinstance(info.get("language"), str) else "")
    originals = {_family(_normal(code)) for code, written, _ in tracks if not written and _normal(code).endswith("-orig")}
    # An unlabeled listing can identify the source only when its recognition tracks agree.
    if re.fullmatch(r"[a-z][a-z0-9]*(?:-[a-z0-9]+)*", reported) and reported != "und":
        source = reported
    else:
        source = next(iter(originals)) if len(originals) == 1 else None
    family = _family(source) if source else None
    wanted = [source] if source else []
    # With no mark and no recognition at all, what an uploader wrote is mostly beside a voice that is Chinese:
    # YouTube recognizes English nearly always, and often not a Chinese talk of several hours.
    # yt-dlp lists under automatic captions also the streamed copies of what the uploader wrote. They recognize nothing.
    if not source and set(map(_normal, automatic)) <= set(map(_normal, manual)):
        wanted += ["zh-hans", "zh-hant", "en"]
    if family != "en" and "en" not in wanted:
        wanted.append("en")
    if family not in ("zh-hans", "zh-hant") and "zh-hans" not in wanted:
        wanted.append("zh-hans")
    families = [_family(code) for code in wanted]
    ranked = []
    for code, written, form in tracks:
        name = _normal(code)
        original = not written and name.endswith("-orig")
        language = name.removesuffix("-orig") if original else name
        group = _family(language)
        if group not in families:
            continue
        priority = families.index(group)
        variant = int(language != wanted[priority])
        # A translation that the uploader wrote comes after every track of what was said.
        # Only when the source is certain: without a mark, the language of the listing can be that of a dub.
        translated = (spoken is not None or originals == {family}) and group != family
        if written:
            rank = (3 if translated else 0, priority, variant)
        elif original:
            # Other -orig tracks can be recognition of dubbed audio.
            if family != group:
                continue
            rank = (1, priority, variant)
        else:
            rank = (4 if translated else 2, priority, variant)
        ranked.append((*rank, code, (code, written, form)))
    if ranked:
        return min(ranked)[-1]
    if (set(manual) <= {"live_chat"} and not automatic and isinstance(info.get("formats"), list)
            and any(map(_audio_format, info["formats"]))
            and info.get("live_status") in ("not_live", "was_live") and info.get("availability") in ("public", "unlisted")):
        raise Failure("no_captions")
    raise Failure("stage_failed")


def length(info):
    value = info.get("duration")
    return round(value) if isinstance(value, (int, float)) and 1 <= value <= 864000 else 0


def title(info):
    value = info.get("title")
    return " ".join(value.split())[:500] if isinstance(value, str) else ""


def _pending(info, now):
    """YouTube writes its own captions some time after a video appears."""
    if "/shorts/" in str(info.get("webpage_url")) or 0 < length(info) <= 180:
        return False
    try:
        uploaded = datetime.strptime(str(info.get("upload_date")), "%Y%m%d").replace(tzinfo=timezone.utc)
    except ValueError:
        return False
    return 0 <= (datetime.fromtimestamp(now, timezone.utc) - uploaded).days <= 7


def listing(video, wait=time.sleep, now=time.time):
    """The description of a video and its best track. An absence is confirmed by asking a second time."""
    def ask():
        out = tool(["--skip-download", "--dump-single-json", "--", "https://www.youtube.com/watch?v=" + video], 90)
        try:
            info = json.loads(out)
        except ValueError:
            info = None
        if not isinstance(info, dict):
            raise Failure("stage_failed")
        return info

    info = ask()
    try:
        return info, select(info)
    except Failure as absent:
        if absent.reason != "no_captions":
            raise
    wait(10)
    first, info = info, ask()
    # Preserve timing evidence only. The new listing must establish access and tracks itself.
    if not length(info) and length(first):
        info["duration"] = first["duration"]
    for key in ("upload_date", "webpage_url"):
        if not info.get(key) and isinstance(first.get(key), str):
            info[key] = first[key]
    try:
        return info, select(info)
    except Failure as absent:
        if absent.reason == "no_captions" and _pending(info, now()):
            raise Failure("captions_pending") from None
        absent.detail["info"] = info
        raise


# Cues

_TIME = r"(?:\d+:)?[0-5]\d:[0-5]\d[.,]\d{3}"
_TIMING = re.compile(rf"({_TIME})\s+-->\s+({_TIME})(?=\s|$)")


def _seconds(clock):
    value = 0
    for part in re.split(r"[.,]", clock)[0].split(":"):
        value = value * 60 + int(part)
    return value


def parse(data, form):
    """The lines of a caption file with the second each one starts, and the end of the last one."""
    if len(data) >= MOST or b"\0" in data:
        raise Failure("stage_failed")
    try:
        raw = data.decode("utf-8-sig").replace("\r\n", "\n")
    except UnicodeDecodeError:
        raise Failure("stage_failed") from None
    if form == "vtt" and not raw.startswith("WEBVTT"):
        raise Failure("stage_failed")
    lines, starts, last = [], [], None
    start = end = None
    comment = False
    for line in raw.split("\n"):
        if not line:
            end = None
            comment = False
            continue
        if form == "vtt" and end is None and (line == "NOTE" or line.startswith(("NOTE ", "NOTE\t"))):
            comment = True
        if comment:
            continue
        line = line.strip()
        if not line:
            continue
        if "-->" in line:
            end = None
            timing = _TIMING.match(line)
            if timing and _seconds(timing[2]) >= _seconds(timing[1]):
                start, end = _seconds(timing[1]), _seconds(timing[2])
            continue
        if end is None:
            continue
        # A change of voice starts a turn.
        line = re.sub(r"<v(?:\.[^ >]+)*\s+([^<>]{1,100})>", r"&gt;&gt; \1: ", line)
        line = re.sub(r"<[^>]+>", "", line).strip()
        if not line:
            continue
        last = end if last is None else max(last, end)
        if not lines or line != lines[-1]:
            lines.append(line)
            starts.append(start)
    if not lines:
        raise Failure("stage_failed")
    return lines, starts, last


def incomplete(last, duration):
    missing = duration - last
    return duration >= 120 and 0 <= last < duration and missing > 120 and missing > duration / 5


def fetch(video):
    """Captions of one video as (bytes, format, lines, starts, duration, title)."""
    info, (code, written, form) = listing(video)
    with tempfile.TemporaryDirectory(prefix="spark-captions-") as folder:
        def verified():
            path = Path(folder, f"video.{code}.{form}")
            if path.is_symlink() or not path.is_file() or path.stat().st_size >= MOST:
                raise Failure("stage_failed")
            return *read(path.read_bytes(), form, length(info)), title(info)

        return tool(["--skip-download", "--write-subs" if written else "--write-auto-subs", "--sub-langs", code,
                     "--sub-format", form, "-o", folder + "/video.%(ext)s", "--",
                     "https://www.youtube.com/watch?v=" + video], 90, verify=verified)


def read(data, form, duration):
    """Check that these captions belong to the whole video."""
    lines, starts, last = parse(data, form)
    if duration and incomplete(last, duration):
        raise Failure("captions_incomplete")
    return data, form, lines, starts, duration


def audio(video, folder, longest):
    """Download the sound only. Speech recognition needs no better quality than a small track."""
    try:
        listing(video)
    except Failure as absent:
        if absent.reason != "no_captions":
            raise
        info = absent.detail["info"]
    else:
        raise Failure("captions_appeared")
    if length(info) > longest:
        raise Failure("audio_unavailable")
    known = Path(folder, "video.json")
    known.write_text(json.dumps(info))
    # The original language comes first, because a dub can be the smallest track. The media servers are not those that
    # refuse a crowd, so nobody else waits for this download.
    _, reason, refused = _run(["--load-info-json", str(known), "--max-filesize", str(AUDIO_MOST), "-f", "bestaudio[abr>=48]/bestaudio",
                               "-S", "lang,+abr", "-o", folder + "/audio.%(ext)s"], 1800)
    if refused:
        try:
            with channel_gate():
                raise RateLimited(reason)
        except RateLimited:
            pass
    if reason:
        raise Failure(reason, refused=refused)
    files = [path for path in Path(folder).iterdir() if path.is_file() and path.name.startswith("audio.") and path.suffix != ".part"]
    if len(files) != 1 or not 0 < files[0].stat().st_size <= AUDIO_MOST:
        raise Failure("audio_unavailable")
    return files[0], length(info), title(info)
