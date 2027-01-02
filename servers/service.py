"""Spark v1. Require TLS outside loopback. Local uses direct dispatch without a socket."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import secrets
import sqlite3
import signal
import time
import subprocess
import tempfile
import threading
from contextlib import ExitStack, contextmanager
from http.server import BaseHTTPRequestHandler
from queue import Empty, SimpleQueue
from . import transport

from packages.episodes import speech
from packages.foundation import relays, research_tasks, review_answers, tracking_model
from packages.foundation.tasks import Stopped
from packages.foundation.turns import Turns
from packages.foundation.workspace import DEFAULT_QUOTA, Problem, Workspace, require

PROJECT = Path(__file__).resolve().parents[1]


# How long one step may take. Recognition runs at about the speed of speech.
LIMITS = {"collect": 3600, "transcribe": 14 * 3600, "summarize": 4 * 3600, "article": 2 * 3600, "digest": 2 * 3600, "test": 55, "answer": 900}


class ProcessWorker:
    """Runs every task in a process of its own, which can be stopped with everything it started."""

    def __init__(self, command, env, own_models=False, listening=True):
        self.command, self.env, self.own_models, self.listening = command, env, own_models, listening
        # Captions wait for YouTube, recognition for the processor, summaries for a model. None holds up the others.
        self.lanes = ("collect", "transcribe", "summarize", "summarize") if own_models else (None,)
        self.stopping = threading.Event()

    def __call__(self, payload):
        return self.run(payload, lambda: False)

    def run(self, payload, cancelled, note=None):
        require(not cancelled(), 409, "cancelled")
        data = json.dumps(payload, ensure_ascii=False).encode()
        # Killing a process leaves its files behind, so they lie in a folder of this side.
        with ExitStack() as stack:
            folder = stack.enter_context(tempfile.TemporaryDirectory(prefix="spark-episode-")) if self.own_models else None
            return self._run(data, payload["stage"], cancelled, note, dict(self.env, TMPDIR=folder) if folder else self.env)

    def _run(self, data, stage, cancelled, note, env):
        deadline = time.monotonic() + (LIMITS[stage] if self.own_models else 3600)
        lines, last = SimpleQueue(), b""
        with subprocess.Popen(self.command, env=env, cwd=PROJECT if self.own_models else None,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=None if self.own_models else subprocess.DEVNULL, start_new_session=True) as process:
            def feed():
                try:
                    with process.stdin as pipe:
                        pipe.write(data)
                except OSError:
                    pass  # The process ended early. Its exit status tells the rest.

            def listen():
                for line in process.stdout:
                    lines.put(line)
                lines.put(None)
            helpers = [threading.Thread(target=work, daemon=True) for work in (feed, listen)]
            for helper in helpers:
                helper.start()
            checked = time.monotonic()
            try:
                while True:
                    try:
                        line = lines.get(timeout=0.25)
                    except Empty:
                        line = b""
                    if line is None:
                        break
                    if line and self.own_models:
                        said = json.loads(line)
                        if "result" in said:
                            last = line
                        elif note:
                            note(said)
                    else:
                        last = line or last
                    if self.stopping.is_set() and lines.empty():
                        raise Stopped
                    now = time.monotonic()
                    require(now < deadline, 409, "interrupted")
                    if now >= checked + 0.25 * len(self.lanes):
                        checked = now
                        require(not cancelled(), 409, "interrupted")
            finally:
                if process.poll() is None:
                    try:
                        # A process that has closed its output is about to end by itself.
                        if line is not None:
                            os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    process.wait()
                for helper in helpers:
                    helper.join()
            require(process.returncode == 0)
            result = json.loads(last)
            return result["result"] if self.own_models else result


def environment(*names):
    env = {k: os.environ[k] for k in ("PATH", "HOME", "TMPDIR", *names) if k in os.environ}
    env["SPARK_NO_BROWSER"] = "1"
    return env


def worker(binary):
    binary = Path(binary).resolve(strict=True)
    require(binary.is_file() and os.access(binary, os.X_OK))
    return ProcessWorker([binary, "--episode-worker"], environment("SPARK_EPISODE_MODEL"))


def episodes(folder):
    """The worker for Linux servers, once its tools are installed. Without them the service runs as before."""
    folder = Path(folder)
    python = folder / "venv/bin/python"
    if not os.access(python, os.X_OK):
        return None
    env = environment()
    env.update(PATH=f"{folder}/venv/bin:{env.get('PATH', os.defpath)}", PYTHONPATH=str(PROJECT), PYTHONDONTWRITEBYTECODE="1",
               PYTHONIOENCODING="utf-8", SPARK_EPISODE_MODELS=str(folder / "models"))
    return ProcessWorker([python, "-m", "packages.episodes"], env, own_models=True,
                         listening=all((folder / "models" / name).exists() for name in (speech.QWEN, speech.PARAKEET, speech.VAD)))


class Session:
    def __init__(self, workspace, token):
        self.workspace = workspace
        self.token = token
        self.lock = threading.Lock()

    def __call__(self, op, **data):
        with self.lock:
            require(self.token, 403, "closed")
            return self.workspace.call(op, self.token, data)

    def close(self):
        with self.lock:
            self.token = None


@contextmanager
def private_state(root):
    """Hold the state directory exclusively."""
    root = Path(root)
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(not root.is_symlink() and root.stat().st_uid == os.getuid()
            and not root.stat().st_mode & 0o077, 403, "private_directory_required")
    with (root / "service.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield root


def write_token(path, secret):
    with open(path, "x", opener=lambda p, flags: os.open(p, flags, 0o600)) as out:
        out.write(secret)
        out.flush()
        os.fsync(out.fileno())


def settle_rotation(space, root):
    """Finish or drop a rotation that stopped between the database and the credential file."""
    pending = root / "owner.token.next"
    if pending.is_file():
        if space.owner_uses(pending.read_text()):
            pending.replace(root / "owner.token")
        else:
            pending.unlink()


def rotate_owner(root, mode):
    """Replace the owner credential of a stopped service."""
    with private_state(root) as root:
        db = root / "service.sqlite"
        require(db.is_file(), 403, "missing_or_unsafe_state")
        space = Workspace(db, mode)
        settle_rotation(space, root)
        secret = secrets.token_urlsafe(32)
        # Save the replacement first, so that a crash can never lose the only valid credential.
        write_token(root / "owner.token.next", secret)
        space.rotate_owner(secret)
        settle_rotation(space, root)


@contextmanager
def service(root, mode, *, initialize=False, execute=None, quota=DEFAULT_QUOTA):
    with private_state(root) as root:
        db = root / "service.sqlite"
        key = root / "owner.token"
        if initialize:
            require(not db.exists() and not key.exists(), 409, "already_initialized")
            write_token(key, secrets.token_urlsafe(32))
        require(key.is_file() and not key.is_symlink() and not key.stat().st_mode & 0o077
                and (initialize or db.is_file()), 403, "missing_or_unsafe_state")
        space = Workspace(db, mode, key.read_text() if initialize else None, enabled=bool(execute), quota=quota)
        settle_rotation(space, root)
        secret = key.read_text()
        identity = space.call("capabilities", secret, {})
        require(identity["role"] == "owner" and not identity["paired"], 403, "owner_primary_required")
        space.worker, space.own_models = execute, getattr(execute, "own_models", False)
        space.listening = getattr(execute, "listening", True)
        lanes = getattr(execute, "lanes", (None,)) if execute else ()
        space.recover()
        relays.tidy(space)
        stop = threading.Event()

        def consume(lane):
            while not stop.is_set():
                claimed = []
                try:
                    if not space.step(execute, lane, claimed):
                        stop.wait(0.25 * len(lanes))
                except sqlite3.Error:
                    # This process holds the workspace lock, and nobody else works on what this consumer took.
                    while not stop.wait(0.5):
                        try:
                            space.recover(claimed)
                            break
                        except sqlite3.Error:
                            continue

        threads = [threading.Thread(target=consume, args=(lane,), daemon=True) for lane in lanes]
        for thread in threads:
            thread.start()
        from packages.foundation import automation
        scheduler = automation.start(space, stop) if mode in ("team","cloud") else None
        space.research = research_tasks.settings(os.environ) if mode in ("team", "cloud") else None
        space.tracker = tracking_model.settings(os.environ) if space.research else None
        researchers = research_tasks.start(space, stop)
        session = Session(space, secret)
        try:
            with space.kept_open():
                yield session
        finally:
            session.close()
            stop.set()
            if scheduler:
                scheduler.join()
            for thread in researchers:
                # The small model may take minutes for an answer. Its thread writes nothing after the stop, so nobody waits for it.
                thread.join(2 if thread.name == "tracking" else None)
            if space.own_models:
                # The work goes on after the next start, and what was already answered is saved.
                execute.stopping.set()
                review_answers.close(space)
            for thread in threads:
                thread.join()


# Parsed JSON can take thirty times its size. A few large requests at once are enough for any library.
LARGE = 1_000_000
LARGE_TURNS = Turns(2)
# Without a valid credential nothing but short requests is ever needed, such as redeeming a code.
UNKNOWN = 65536


@contextmanager
def memory(size, caller):
    if size <= LARGE:
        yield
        return
    with LARGE_TURNS.turn(caller, 60, Problem(500, "busy")):
        yield


def deliver(stream, content):
    # The time limit covers one write, so a large reply goes out in parts for people on a slow line.
    for start in range(0, len(content), 65536):
        stream.write(content[start:start + 65536])


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(10)

    def do_GET(self):
        # Serve only the shipped client entry points, never a directory or arbitrary path.
        assets = {"/": ("index.html", "text/html"), "/index.html": ("index.html", "text/html"),
                  "/subscription.js": ("subscription.js", "text/javascript"),
                  "/subscription.css": ("subscription.css", "text/css"),
                  "/markdown.js": ("markdown.js", "text/javascript"),
                  "/reader-text.js": ("reader-text.js", "text/javascript"),
                  "/exact-marks.js": ("exact-marks.js", "text/javascript"),
                  "/pairing.js": ("pairing.js", "text/javascript"),
                  "/access.js": ("access.js", "text/javascript"),
                  "/shelf.js": ("shelf.js", "text/javascript"),
                  "/lookback.js": ("lookback.js", "text/javascript"),
                  "/editor.js": ("editor.js", "text/javascript"),
                  "/answers.js": ("answers.js", "text/javascript"),
                  "/digests.js": ("digests.js", "text/javascript"),
                  "/comfort.js": ("comfort.js", "text/javascript"),
                  "/look.js": ("look.js", "text/javascript"),
                  "/pdf-text.js": ("pdf-text.js", "text/javascript"),
                  "/pdf.mjs": ("pdf.mjs", "text/javascript"),
                  "/pdf-worker.mjs": ("pdf-worker.mjs", "text/javascript"),
                  "/pdf-maps.json": ("pdf-maps.json", "application/json"),
                  "/investment-analysis.js": ("investment-analysis.js", "text/javascript"),
                  "/investment-reviews.js": ("investment-reviews.js", "text/javascript"),
                  "/investment.js": ("investment.js", "text/javascript"),
                  "/investment.css": ("investment.css", "text/css"),
                  # The tab icon tells the two services apart.
                  "/icon.png": ("icon-cloud.png" if self.server.space.mode == "cloud" else "icon-team.png", "image/png")}
        asset = assets.get(self.path.partition("?")[0])
        if not asset:
            self.send_error(404)
            return
        path = Path(__file__).resolve().parents[1] / "clients" / "web" / asset[0]
        if path.is_symlink() or not path.is_file():
            self.send_error(404)
            return
        try:
            content = path.read_bytes()
        except OSError:
            self.send_error(503)
            return
        self.send_response(200)
        self.send_header("Content-Type", asset[1] + ("; charset=utf-8" if asset[1].startswith("text/") else ""))
        self.send_header("Content-Length", str(len(content)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'self'; img-src 'self' blob:; object-src 'none'; "
                         "base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
        self.end_headers()
        deliver(self.wfile, content)

    def do_POST(self):
        try:
            require(self.path.startswith("/v1/"), 400, "unsupported_version")
            auth = self.headers.get("Authorization", "")
            require(auth.startswith("Bearer "), 401, "missing_token")
            require(self.headers.get_content_type() == "application/json", 415, "expected_json")
            size = int(self.headers.get("Content-Length", -1))
            require(0 < size <= 16_777_216 and "Transfer-Encoding" not in self.headers, 413, "bad_size")
            if size > UNKNOWN and not self.server.space.recognizes(auth[7:]):
                # Take the rest without keeping it, so that the client can still read the answer.
                while size > 0 and (part := self.rfile.read(min(size, 65536))):
                    size -= len(part)
                require(False, 403, "access_denied")
            raw = self.rfile.read(size)
            require(len(raw) == size)
            with memory(size, self.server.space.caller(auth[7:])):
                body = json.loads(raw.decode())
                # Reject escaped unpaired surrogates before binding values to SQLite.
                json.dumps(body, ensure_ascii=False, allow_nan=False).encode()
                status, result = 200, self.server.space.call(self.path[4:], auth[7:], body)
                del body
            # A page reached over loopback cannot know the address a phone should use.
            if self.path == "/v1/pair" and result.get("confirm") and self.server.phone_entry:
                result.update(self.server.phone_entry())
        except Problem as exc:
            status, result = exc.code, {"error": exc.reason}
            # Research projects name the field or the records behind a refusal.
            result.update(exc.detail)
            for key in ("field", "records"):
                if getattr(exc, key, None):
                    result[key] = getattr(exc, key)
        except sqlite3.OperationalError:
            # Usually too many requests at once. The transaction was rolled back, so asking again is safe.
            status, result = 500, {"error": "busy"}
        except (ValueError, RecursionError, TimeoutError):
            status, result = 400, {"error": "invalid_request"}
        except Exception:
            status, result = 500, {"error": "internal"}
        content = json.dumps(result, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        deliver(self.wfile, content)


def listener(space, port, **options):
    return transport.create(space, Handler, port, **options)


@contextmanager
def phone_listener(space, root, port, local):
    """Serve the same workspace to phones on the local network, beside the loopback listener."""
    require(space.mode == "team", 400, "team_only")
    cert, key, digest = transport.phone_certificate(root)
    with listener(space, port, host="0.0.0.0", cert=cert, key=key) as server:
        actual = server.server_address[1]
        local.phone_entry = server.phone_entry = lambda: dict(at=transport.local_addresses(actual), cert=digest)
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            yield server
        finally:
            local.phone_entry = None
            server.shutdown()
            thread.join()


def settle_restore(root, mode, previous):
    """Apply to restored data what was withdrawn after the backup. The service must be stopped."""
    from packages.foundation.restoration import settle
    with private_state(root) as root:
        db = root / "service.sqlite"
        require(db.is_file() and (Path(previous) / "service.sqlite").is_file(), 403, "missing_or_unsafe_state")
        # Opening the workspace first brings an older backup to the current layout.
        print(json.dumps(settle(Workspace(db, mode), Path(previous) / "service.sqlite")))


def main(mode):
    parser = argparse.ArgumentParser()
    parser.add_argument("--state", required=True)
    parser.add_argument("--init", action="store_true")
    parser.add_argument("--rotate-owner", action="store_true",
                        help="replace the credential in owner.token while the service is stopped, then exit")
    parser.add_argument("--settle-restore", metavar="PREVIOUS",
                        help="after a restore, apply withdrawals recorded in the previous state directory, then exit")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--cert")
    parser.add_argument("--key")
    parser.add_argument("--phone-port", type=int,
                        help="Team only: also accept phones on the local network, over HTTPS on this port")
    parser.add_argument("--quota", type=int, default=DEFAULT_QUOTA)
    parser.add_argument("--worker")
    parser.add_argument("--episodes", metavar="FOLDER", help="tools that let a Linux server process episodes; ignored until installed")
    args = parser.parse_args()
    if args.rotate_owner:
        return rotate_owner(args.state, mode)
    if args.settle_restore:
        return settle_restore(args.state, mode, args.settle_restore)
    execute = worker(args.worker) if args.worker else episodes(args.episodes) if args.episodes else None
    with service(args.state, mode, initialize=args.init, execute=execute, quota=args.quota) as session:
        with listener(session.workspace, args.port, host=args.host, cert=args.cert, key=args.key) as server:
            print(mode, server.server_address, flush=True)
            with ExitStack() as stack:
                if args.phone_port is not None:
                    try:
                        stack.enter_context(phone_listener(session.workspace, args.state, args.phone_port, server))
                        print("手机入口已打开：", *transport.local_addresses(args.phone_port), flush=True)
                    except (OSError, Problem, subprocess.SubprocessError) as exc:
                        # The computer itself can still be used without the phone entry.
                        print("手机入口没有打开：", getattr(exc, "reason", None) or type(exc).__name__, flush=True)
                try:
                    server.serve_forever()
                except KeyboardInterrupt:
                    pass
