"""Fetches YouTube captions on this Mac for a Spark Cloud on a server that YouTube refuses.

It asks the server for work over HTTPS, so nothing on this Mac listens for connections. Runs with the Python of macOS (3.9).
"""
import base64
import http.client
import json
import os
from pathlib import Path
import signal
import ssl
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit

HERE = Path(__file__).resolve().parent
SETTINGS = HERE / "settings.json"
IDLE, OFFLINE_MOST = 60, 600
PART = 4 * 1024 * 1024
LONGEST = 10 * 3600


class Refused(Exception):
    """The key is no longer valid."""


class Lost(Exception):
    """The server gave this task to nobody or to somebody else, for example because it was cancelled."""


def say(*words):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), *words, flush=True)


class Server:
    def __init__(self, address, key):
        parts = urlsplit(address)
        local = parts.hostname in ("127.0.0.1", "localhost")
        if not parts.hostname or parts.username or parts.path.strip("/") or parts.query or parts.scheme != "https" and not (local and parts.scheme == "http"):
            raise ValueError("地址应以 https:// 开头，只写到域名。")
        self.parts, self.key = parts, key

    def ask(self, operation, **data):
        host, port = self.parts.hostname, self.parts.port
        connection = (http.client.HTTPSConnection(host, port, timeout=120, context=ssl.create_default_context())
                      if self.parts.scheme == "https" else http.client.HTTPConnection(host, port, timeout=120))
        try:
            connection.request("POST", "/v1/" + operation, json.dumps(data).encode(), {
                "Content-Type": "application/json", "Authorization": "Bearer " + self.key, "User-Agent": "Spark/1.0"})
            response = connection.getresponse()
            status, content = response.status, response.read()
        finally:
            connection.close()
        try:
            answer = json.loads(content)
        except ValueError:
            answer = {}
        if status in (401, 403) and answer.get("error") == "access_denied":
            raise Refused
        if status == 409:
            raise Lost
        if status != 200 or not isinstance(answer, dict):
            raise OSError("服务器回答 {}".format(status))
        return answer

    def patiently(self, operation, **data):
        """Something was fetched already, so a short failure of the network must not waste it."""
        for pause in (5, 15, 45, None):
            try:
                return self.ask(operation, **data)
            except (OSError, http.client.HTTPException):
                if pause is None:
                    raise
                time.sleep(pause)


def fetch(server, task):
    from packages.episodes import captions
    video, lease = task["video"], task["id"]
    say("开始", video, "音频" if task["want"] == "audio" else "字幕")
    with tempfile.TemporaryDirectory(prefix="spark-relay-") as folder:
        try:
            if task["want"] == "captions":
                data, form, _, _, duration, title = captions.fetch(video)
            else:
                path, duration, title = captions.audio(video, folder, LONGEST)
        except Exception as problem:
            # A fault of this Mac must reach the server too. Otherwise the task would come back forever.
            known = isinstance(problem, captions.Failure)
            reason = problem.reason if known else "unavailable"
            say("没有取到", video, reason if known else "{}: {}".format(type(problem).__name__, problem))
            server.patiently("relay_submit", id=lease, error=reason, refused=bool(known and problem.detail.get("refused")))
            return
        # A server from before this field existed refuses it.
        named = dict(title=title) if task.get("titles") else {}
        if task["want"] == "captions":
            server.patiently("relay_submit", id=lease, captions=base64.b64encode(data).decode(), format=form, duration=duration, **named)
        else:
            size, offset = path.stat().st_size, 0
            with path.open("rb") as file:
                while offset < size:
                    part = file.read(PART)
                    server.patiently("relay_audio", id=lease, offset=offset, data=base64.b64encode(part).decode(),
                                     last=offset + len(part) == size, duration=duration, **named)
                    offset += len(part)
    say("已推送", video)


def update(day):
    """YouTube changes often. yt-dlp replaces itself after checking the published checksum."""
    today = time.strftime("%Y-%m-%d")
    if day != today:
        try:
            subprocess.run([os.environ["SPARK_YTDLP"], "--ignore-config", "-U"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=300)
        except (OSError, subprocess.TimeoutExpired):
            pass
    return today


def main():
    # Leave through the usual way out when launchd stops this program, so that a download stops too.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    os.environ["SPARK_YTDLP"] = str(HERE / "bin/yt-dlp")
    os.environ["PATH"] = str(HERE / "bin") + ":/usr/bin:/bin"
    sys.path.insert(0, str(HERE))
    saved = json.loads(SETTINGS.read_text())
    server = Server(saved["address"], saved["key"])
    if sys.argv[1:] == ["check"]:
        try:
            server.ask("relay_check")
        except Refused:
            sys.exit("密钥无效，请在 Spark 网页重新添加。")
        except (OSError, http.client.HTTPException, Lost) as problem:
            sys.exit("连不上服务器：{}".format(problem))
        return
    say("代取程序已启动")
    day, offline = "", 0
    while True:
        try:
            task = server.ask("relay_claim")
            if offline:
                say("已重新连上服务器")
            offline = 0
            if task.get("id"):
                day = update(day)
                fetch(server, task)
                continue
            pause = IDLE
        except Refused:
            # launchd does not start a program again that ended well.
            say("密钥已撤销，程序停止。需要时在 Spark 网页重新添加，再运行安装程序。")
            return
        except Lost:
            say("任务已取消或已交给别的电脑")
            pause = 5
        except (OSError, http.client.HTTPException) as problem:
            offline = min(OFFLINE_MOST, offline * 2 or IDLE)
            say("连不上服务器，{} 秒后再试：{}".format(offline, problem))
            pause = offline
        time.sleep(pause)


if __name__ == "__main__":
    try:
        main()
    except ValueError as problem:
        sys.exit(str(problem))
