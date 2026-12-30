"""Time the CLI's public JSONL events without persisting prompts, replies or error text."""
import contextlib
import json
import os
import re
from pathlib import Path
import subprocess
import threading
import time

_EVENTS = {"thread.started", "turn.started", "error", "turn.failed", "turn.completed"}
_FLAGS = ("reconnect", "stream disconnected", "retry", "overloaded", "timed out",
          "model is at capacity", "idle timeout", "connection reset", "connection closed", "quota", "rate limit",
          "too many requests", "bad gateway", "service unavailable", "network", "refused")


def retry_duration(line):
    """Codex CLI sampling retry logs. Never infer an advised delay from an event gap."""
    match = re.search(
        r"(?:retrying sampling request \(\d+/\d+ in |retrying response stream\b[^\n]*?\bdelay=)"
        r"(\d{1,8}(?:\.\d{1,12})?)(ms|s)\b", line)
    if match:
        return round(float(match[1])/(1000 if match[2]=="ms" else 1),3)
    return None


def observe(proc, text, target, timeout):
    """Drain both pipes concurrently. Keep stdout in memory as required by the caller.
    Only event kinds, relative times and allowlisted transport categories reach disk.
    A monitoring failure cannot erase a completed usage record.
    """
    target = Path(target)
    started = time.monotonic()
    origin = time.time()
    stdout, stderr = [], []
    lock = threading.Lock()
    events = []

    def mark(kind, raw=""):
        flags = [tag for tag in _FLAGS if tag in raw.lower()]
        if kind == "stderr" and not flags:
            return
        duration = retry_duration(raw) if kind == "stderr" else None
        with lock:
            if (kind == "stderr" and duration is None and events and events[-1]["kind"] == kind
                    and events[-1]["flags"] == flags and "retry_seconds" not in events[-1]):
                return
            events.append(dict(kind=kind, flags=flags, seconds=round(time.monotonic()-started, 3),
                               wall=round(time.time()-origin, 3)))
            if duration is not None:
                events[-1]["retry_seconds"] = duration
            try:
                tmp = target.with_suffix(target.suffix+".tmp")
                with open(tmp, "w", encoding="utf8", opener=lambda p, flags:os.open(p, flags, 0o600)) as f:
                    json.dump(events, f)
                tmp.replace(target)
            except OSError:
                pass

    def feed():
        with proc.stdin, contextlib.suppress(BrokenPipeError):
            proc.stdin.write(text)

    def drain(pipe, lines):
        with pipe:
            for line in pipe:
                lines.append(line)
                if pipe is proc.stderr:
                    mark("stderr", line)
                    continue
                try:
                    entry = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(entry, dict):
                    continue
                kind = entry.get("type")
                if isinstance(kind, str) and kind in _EVENTS:
                    mark(kind, line if kind in ("error", "turn.failed") else "")
                elif kind == "item.completed" and isinstance(entry.get("item"), dict):
                    if entry["item"].get("type") == "agent_message":
                        mark("answer.complete")

    mark("spawned")
    workers = [threading.Thread(target=drain, args=(proc.stdout, stdout)),
               threading.Thread(target=drain, args=(proc.stderr, stderr)),
               threading.Thread(target=feed)]
    for worker in workers:
        worker.start()
    expired = False
    try:
        proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        expired = True
        proc.kill()
        proc.wait()
    finally:
        for worker in workers:
            worker.join()
        mark("timeout" if expired else "exit")
    if expired and not any(event["kind"]=="turn.completed" for event in events):
        raise subprocess.TimeoutExpired("codex exec", timeout)
    return "".join(stdout), "".join(stderr)
