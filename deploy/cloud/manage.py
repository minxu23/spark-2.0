"""Install and operate Spark Cloud on a Linux server with systemd. Standard library only."""
import argparse
from contextlib import contextmanager
import fcntl
import hashlib
import http.client
import json
import os
from pathlib import Path
import pwd
import re
import secrets
import shutil
import signal
import socket
import sqlite3
import ssl
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request

HERE = Path(__file__).resolve().parent
USER = "spark-cloud"
APP = Path("/opt/spark-cloud")
CURRENT = APP / "current"
DATA = Path("/var/lib/spark-cloud")
STATE = DATA / "state"
BACKUPS = Path("/var/backups/spark-cloud")
SETTINGS = Path("/etc/spark-cloud.env")
EPISODES = APP / "episodes"
UNIT = Path("/etc/systemd/system/spark-cloud.service")
BACKUP_UNIT = UNIT.with_name("spark-cloud-backup.service")
BACKUP_TIMER = UNIT.with_name("spark-cloud-backup.timer")
COMMAND = Path("/usr/local/bin/spark-cloud")
NGINX = Path("/etc/nginx/conf.d/spark-cloud.conf")
WEBROOT = Path("/var/www/spark-cloud")
# Backups share the disk with the data by default. They must never use its last space.
DISK_RESERVE = 1024 * 1024 * 1024
STATE_FILES = ("service.sqlite", "owner.token")
DEFAULTS = {"SPARK_PORT": "18762", "SPARK_QUOTA": "100"}
# Off unless the administrator writes them. An upgrade keeps them.
OPTIONAL = {"SPARK_RESEARCH": r"[01]", "SPARK_RESEARCH_DAILY_USD": r"[0-9]{1,4}(\.[0-9]{1,2})?", "SPARK_RESEARCH_PRICE_USD": r"[0-9]{1,4}(\.[0-9]{1,2})?,[0-9]{1,4}(\.[0-9]{1,2})?",
            "SPARK_TRACKING_URL": r"http://[0-9A-Za-z.:\[\]]{1,60}(/[0-9A-Za-z._/-]*)?", "SPARK_TRACKING_MODEL": r"[!-~]{1,200}"}

# Open models that recognize speech on this server. The checksums make sure that nobody exchanged them.
MODELS_FROM = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"
MODELS = {
    "parakeet-tdt-0.6b-v3": ("sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
                             "a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1"),
    "qwen3-asr-0.6b": ("sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25.tar.bz2",
                       "393f8a14e2f5fb96746aaab342997a40641001fbd5bf9592a080a8329178ee96"),
    "silero_vad.onnx": ("silero_vad.onnx", "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"),
}
# yt-dlp follows every change of YouTube, so it is always the latest one.
TOOLS = ("yt-dlp[default,deno]", "sherpa-onnx==2.0.4", "numpy>=1.26,<3")


class Failure(Exception):
    pass


def need(ok, message):
    if not ok:
        raise Failure(message)


def run(*args, **options):
    return subprocess.run([str(a) for a in args], check=True, **options)


def systemctl(*args):
    run("systemctl", *args)


def start():
    # Earlier crashes must not make systemd refuse this start.
    subprocess.run(["systemctl", "reset-failed", "spark-cloud"], stderr=subprocess.DEVNULL)
    systemctl("restart", "spark-cloud")


def write(path, text, mode=0o644):
    tmp = path.with_name(f".{path.name}.{secrets.token_hex(4)}")
    with open(tmp, "x", opener=lambda p, flags: os.open(p, flags, 0o600)) as out:
        out.write(text)
    tmp.chmod(mode)
    tmp.replace(path)


def point(target):
    link = APP / f".current-{secrets.token_hex(4)}"
    link.symlink_to(target)
    link.replace(CURRENT)


@contextmanager
def exclusive():
    """Only one command may change the installation at a time."""
    with open("/run/spark-cloud-manage.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Failure("另一个 Spark Cloud 管理命令正在运行。") from None
        yield


# Service access

def request(port, method, path, token=None, body=None, timeout=10):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    try:
        headers = {"Content-Type": "application/json", "Authorization": f"Bearer {token}"} if token else {}
        connection.request(method, path, json.dumps(body).encode() if token else None, headers)
        response = connection.getresponse()
        return response.status, response.read()
    finally:
        connection.close()


def call(port, token, operation, **data):
    status, content = request(port, "POST", "/v1/" + operation, token, data)
    result = json.loads(content)
    need(status == 200, f"服务拒绝了 {operation}：{result.get('error', status)}")
    return result


def probe(port, token, release):
    """The API must answer as Cloud and serve exactly the Web client of this release."""
    identity = call(port, token, "capabilities")
    need(identity["service"] == "cloud" and identity["role"] == "owner", "端口上的服务不是本机的 Spark Cloud。")
    for path in ("index.html", "subscription.js", "subscription.css", "markdown.js", "reader-text.js", "exact-marks.js", "pairing.js", "access.js", "shelf.js", "lookback.js", "editor.js", "answers.js", "digests.js", "comfort.js", "look.js", "pdf-text.js", "pdf.mjs", "pdf-worker.mjs", "pdf-maps.json", "investment-analysis.js", "investment-reviews.js", "investment.js", "investment.css"):
        status, content = request(port, "GET", "/" + path)
        need(status == 200 and content == (release / "runtime/clients/web" / path).read_bytes(),
             f"Web 客户端文件不一致：{path}")
    return identity


def wait_ready(port, release, seconds=40):
    token = (STATE / "owner.token").read_text()
    deadline = time.monotonic() + seconds
    while True:
        try:
            return probe(port, token, release)
        except (OSError, http.client.HTTPException, ValueError, Failure) as exc:
            if time.monotonic() > deadline:
                raise Failure(f"服务没有正常启动：{exc}。查看日志：journalctl -u spark-cloud -n 50") from exc
            time.sleep(0.5)


# Package

def verify(package):
    try:
        manifest = json.loads((package / "manifest.json").read_text())
    except (OSError, ValueError) as exc:
        raise Failure("安装包不完整，缺少 manifest.json。请在 build.sh 生成的安装包内运行。") from exc
    actual = {}
    for path in package.rglob("*"):
        name = path.relative_to(package).as_posix()
        need(not path.is_symlink(), f"安装包含有意外的链接：{name}")
        if path.is_file() and "__pycache__" not in path.parts and name != "manifest.json":
            actual[name] = hashlib.sha256(path.read_bytes()).hexdigest()
    changed = sorted(k for k in actual.keys() | manifest["files"].keys() if actual.get(k) != manifest["files"].get(k))
    need(not changed, "安装包文件缺失或被改动：" + "、".join(changed))
    return manifest


def check(package):
    """Run the packaged service on temporary data before anything on the server changes.

    Return the manifest and the database columns that this version knows.
    """
    manifest = verify(package)
    with tempfile.TemporaryDirectory(prefix="spark-cloud-check-") as tmp:
        env = {"PATH": os.environ.get("PATH", os.defpath), "HOME": tmp, "PYTHONUNBUFFERED": "1"}
        with subprocess.Popen([sys.executable, "-B", "-m", "servers.cloud", "--state", tmp + "/state", "--init"],
                              cwd=package / "runtime", env=env, stdout=subprocess.PIPE, text=True) as process:
            try:
                started = re.fullmatch(r"cloud \('127\.0\.0\.1', (\d+)\)\n", process.stdout.readline())
                need(started, "打包后的服务无法在这台机器上启动。")
                port, token = int(started[1]), Path(tmp, "state/owner.token").read_text()
                probe(port, token, package)
                call(port, token, "put", id="check", title="check", body="正文", base=0, request="check")
                need(call(port, token, "read", id="check")["body"] == "正文", "正文读写检查失败。")
                need(request(port, "POST", "/v1/capabilities", "wrong", {})[0] == 403, "身份检查没有生效。")
                known = columns(Path(tmp, "state"))
            finally:
                process.send_signal(signal.SIGINT)
                try:
                    process.wait(30)
                except subprocess.TimeoutExpired:
                    process.kill()
    return manifest, known


# Settings and data

def settings():
    values = dict(DEFAULTS)
    if SETTINGS.exists():
        for line in SETTINGS.read_text().splitlines():
            key, separator, value = line.partition("=")
            if separator and (key.strip() in DEFAULTS or key.strip() in OPTIONAL and value.strip()):
                values[key.strip()] = value.strip()
    for key, value in values.items():
        need(re.fullmatch(OPTIONAL.get(key, r"[1-9][0-9]{0,8}"), value), f"{SETTINGS} 中的 {key} " + ("写错了，请按更新说明填写。" if key in OPTIONAL else "应为正整数。"))
    need(1024 <= int(values["SPARK_PORT"]) <= 65535, f"{SETTINGS} 中的 SPARK_PORT 应在 1024 至 65535 之间。")
    return values


def port():
    return int(settings()["SPARK_PORT"])


def own(path):
    account = pwd.getpwnam(USER)
    for item in (path, *path.rglob("*")):
        os.chown(item, account.pw_uid, account.pw_gid, follow_symlinks=False)


def as_service(*args, cwd, **options):
    account = pwd.getpwnam(USER)
    return run(*args, cwd=cwd, **options, user=account.pw_uid, group=account.pw_gid, extra_groups=[], umask=0o077,
        env={"PATH": os.defpath, "HOME": str(DATA)})


def open_database(directory):
    return sqlite3.connect(f"file:{directory}/service.sqlite?mode=rw", uri=True, timeout=30)


def columns(directory):
    database = open_database(directory)
    try:
        return set(database.execute("""SELECT t.name,c.name FROM sqlite_schema t, pragma_table_info(t.name) c
                                       WHERE t.type='table' AND t.name NOT LIKE 'sqlite_%'"""))
    finally:
        database.close()


def unknown_tables(present, known, package):
    """Name the tables that this package cannot have written, including known tables with extra columns."""
    fresh = {table for table, _ in known}
    # Some tables appear only after an optional import, so look for their names in the code as well.
    source = "\n".join(path.read_text() for path in (package / "runtime/packages").rglob("*.py"))
    return sorted({table for table, _ in present - known
                   if table in fresh or not re.search(rf"CREATE TABLE IF NOT EXISTS\s+{re.escape(table)}\b", source)})


def inspect_state(directory):
    """Confirm that the database is intact and that the saved owner token opens it."""
    database = open_database(directory)
    try:
        need(database.execute("PRAGMA quick_check").fetchone()[0] == "ok", "数据库校验未通过。")
        need(database.execute("SELECT 1 FROM space WHERE mode='cloud'").fetchone(), "这不是 Spark Cloud 的数据。")
        digest = hashlib.sha256((directory / "owner.token").read_bytes()).hexdigest()
        need(database.execute("SELECT 1 FROM members WHERE role='owner' AND token=?", (digest,)).fetchone(),
             "管理员令牌与数据库不匹配。")
    except sqlite3.DatabaseError as exc:
        raise Failure(f"数据库无法读取：{exc}") from exc
    finally:
        database.close()


def replace_token():
    """Give the stopped service a new owner token."""
    as_service(sys.executable, "-B", "-m", "servers.cloud", "--state", STATE, "--rotate-owner",
               cwd=CURRENT.resolve() / "runtime")


def settle_restore(previous):
    """Apply to the restored data what was withdrawn after the backup. Return None if that is unknown."""
    try:
        done = as_service(sys.executable, "-B", "-m", "servers.cloud", "--state", STATE, "--settle-restore", previous,
                          cwd=CURRENT.resolve() / "runtime", stdout=subprocess.PIPE, text=True)
        return json.loads(done.stdout)
    except (subprocess.CalledProcessError, ValueError):
        return None


def revives_retired_token(previous):
    """Tell whether the restored data would accept an owner token that was replaced on this server."""
    database = open_database(STATE)
    try:
        # Keep the full list, so that restoring yet another backup later is still recognised.
        database.execute("ATTACH ? AS previous", (f"file:{previous}/service.sqlite?mode=ro",))
        with database:
            database.execute("INSERT OR IGNORE INTO retired_tokens SELECT token FROM previous.retired_tokens")
        return bool(database.execute("""SELECT 1 FROM members WHERE role='owner'
                                        AND token IN (SELECT token FROM retired_tokens)""").fetchone())
    finally:
        database.close()


def backup(directory):
    need((STATE / "service.sqlite").is_file(), "没有可备份的数据。")
    if not directory.exists():
        directory.mkdir(mode=0o700, parents=True)
    # The copy and its compressed archive exist side by side for a moment.
    size = sum(path.stat().st_size for path in (STATE / "service.sqlite", STATE / "service.sqlite-wal") if path.exists())
    need(shutil.disk_usage(directory).free >= size * 2 + DISK_RESERVE,
         f"磁盘空间不足，没有备份。{directory} 至少需要 {(size * 2 + DISK_RESERVE) / 1073741824:.1f} GiB 可用空间。")
    name = f"spark-cloud-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}.tar.gz"
    with tempfile.TemporaryDirectory(prefix=".backup-", dir=directory) as tmp:
        tmp = Path(tmp)
        # SQLite's own copy stays consistent while the service keeps running.
        source = open_database(STATE)
        copy = sqlite3.connect(tmp / "service.sqlite")
        try:
            source.backup(copy)
            # The running service keeps its newest changes in a second file. A backup is one file by itself.
            copy.execute("PRAGMA journal_mode=DELETE")
        finally:
            copy.close()
            source.close()
        shutil.copyfile(STATE / "owner.token", tmp / "owner.token")
        inspect_state(tmp)
        with tarfile.open(tmp / name, "w:gz") as tar:
            for item in STATE_FILES:
                tar.add(tmp / item, item)
        (tmp / name).chmod(0o600)
        (tmp / name).replace(directory / name)
    return directory / name


def swap_state(archive):
    """Replace the data of a stopped service. Return where the previous data was kept."""
    fresh = Path(tempfile.mkdtemp(prefix=".restore-", dir=DATA))
    try:
        with tarfile.open(archive) as tar:
            members = {m.name: m for m in tar.getmembers()}
            need(set(members) == set(STATE_FILES) and all(m.isfile() for m in members.values()),
                 "这不是 spark-cloud backup 生成的备份。")
            for name in STATE_FILES:
                with tar.extractfile(members[name]) as source, open(
                        fresh / name, "xb", opener=lambda p, flags: os.open(p, flags, 0o600)) as out:
                    shutil.copyfileobj(source, out)
        inspect_state(fresh)
        own(fresh)
        previous = DATA / f"state.before-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"
        if STATE.exists():
            STATE.rename(previous)
        fresh.rename(STATE)
        return previous
    except tarfile.TarError as exc:
        raise Failure(f"备份文件无法读取：{exc}") from exc
    finally:
        shutil.rmtree(fresh, ignore_errors=True)


# Commands

def remove_units():
    for path in (BACKUP_TIMER, UNIT):
        if path.exists():
            systemctl("disable", "--now", "--quiet", path.name)
    for path in (BACKUP_TIMER, BACKUP_UNIT, UNIT):
        path.unlink(missing_ok=True)
    systemctl("daemon-reload")


def install(args):
    need(Path("/run/systemd/system").is_dir(), "安装程序需要使用 systemd 的 Linux 服务器。")
    need(HERE.parent != APP / "releases", "请从新安装包的目录运行 install.sh。")
    print("正在校验安装包，并用临时数据试运行…")
    manifest, known = check(HERE)
    version = manifest["version"]
    values = settings()
    if args.port:
        values["SPARK_PORT"] = str(args.port)
    present = [(STATE / name).is_file() for name in STATE_FILES]
    need(all(present) or not any(present), f"{STATE} 中的数据不完整，已停止安装。请先恢复备份。")
    upgrade = all(present)
    # An unmounted data disk looks the same as a new server. Never start an empty library in its place.
    need(upgrade or not UNIT.exists(), f"这台服务器装过 Spark Cloud，但 {STATE} 中没有数据。"
         "请先检查数据盘是否已挂载。确实要从头开始时，先运行 spark-cloud uninstall。")
    if upgrade and not args.allow_older:
        newer = unknown_tables(columns(STATE), known, HERE)
        need(not newer, "现有数据由更新的版本写过，这个安装包不认识其中的 " + "、".join(newer[:5]) +
             "。请使用更新的安装包，或恢复升级前的备份。确认可以忽略时，加 --allow-older。")

    try:
        pwd.getpwnam(USER)
    except KeyError:
        run("useradd", "--system", "--user-group", "--home-dir", DATA, "--no-create-home",
            "--shell", shutil.which("nologin") or "/bin/false", USER)
    DATA.mkdir(mode=0o700, parents=True, exist_ok=True)
    account = pwd.getpwnam(USER)
    os.chown(DATA, account.pw_uid, account.pw_gid)
    DATA.chmod(0o700)

    releases = APP / "releases"
    releases.mkdir(parents=True, exist_ok=True)
    for leftover in releases.glob(".new-*"):
        shutil.rmtree(leftover)
    staged = releases / f".new-{secrets.token_hex(4)}"
    shutil.copytree(HERE, staged, ignore=shutil.ignore_patterns("__pycache__"))
    for item in (staged, *staged.rglob("*")):
        os.chown(item, 0, 0)
        item.chmod(0o755 if item.is_dir() or item.name == "install.sh" else 0o644)
    run(sys.executable, "-I", "-m", "compileall", "-q", staged / "runtime")

    old_release = CURRENT.resolve() if CURRENT.exists() else None
    old_files = {path: path.read_text() if path.exists() else None for path in (UNIT, BACKUP_UNIT, BACKUP_TIMER, SETTINGS, COMMAND)}
    if old_files[UNIT] is not None:
        systemctl("stop", "spark-cloud")
    saved = None
    try:
        with socket.socket() as probe_socket:
            probe_socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                probe_socket.bind(("127.0.0.1", int(values["SPARK_PORT"])))
            except OSError:
                raise Failure(f"端口 {values['SPARK_PORT']} 已被占用。用 --port 指定其他端口。") from None
        if upgrade:
            saved = backup(BACKUPS)
            print(f"已备份现有数据：{saved}")
        release = releases / version
        if release.exists():
            shutil.rmtree(release)
        staged.rename(release)
        point(release)
        write(UNIT, (release / "spark-cloud.service").read_text().replace("@PYTHON@", sys.executable))
        for path in (BACKUP_UNIT, BACKUP_TIMER):
            write(path, (release / path.name).read_text())
        write(SETTINGS, "".join(f"{k}={v}\n" for k, v in values.items()))
        write(COMMAND, f'#!/bin/sh\nexec {sys.executable} -I {CURRENT}/manage.py "$@"\n', 0o755)
        if not upgrade:
            as_service(sys.executable, "-B", "-c",
                       "import sys; from servers.service import service\n"
                       "with service(sys.argv[1], 'cloud', initialize=True): pass", STATE,
                       cwd=release / "runtime")
        else:
            # Bringing a large database to the new layout can take longer than the start of the service may.
            as_service(sys.executable, "-B", "-c",
                       "import sys; from packages.foundation.workspace import Workspace\n"
                       "Workspace(sys.argv[1], 'cloud')", STATE / "service.sqlite", cwd=release / "runtime")
        systemctl("daemon-reload")
        systemctl("enable", "--quiet", "spark-cloud")
        systemctl("enable", "--now", "--quiet", BACKUP_TIMER.name)
        start()
        wait_ready(int(values["SPARK_PORT"]), release)
    except BaseException:
        shutil.rmtree(staged, ignore_errors=True)
        if old_release and old_files[UNIT] is not None:
            print("安装没有完成，正在恢复原来的版本…", file=sys.stderr)
            try:
                systemctl("stop", "spark-cloud")
                if old_release.exists():
                    point(old_release)
                for path, text in old_files.items():
                    if text is None:
                        path.unlink(missing_ok=True)
                    else:
                        write(path, text, 0o755 if path == COMMAND else 0o644)
                if saved:
                    print(f"新版本启动后的数据保留在 {swap_state(saved)}", file=sys.stderr)
                systemctl("daemon-reload")
                start()
            except (Failure, OSError, subprocess.CalledProcessError) as exc:
                # Report this as well, but keep the reason the installation failed.
                print(f"原来的版本没有恢复运行：{exc}", file=sys.stderr)
        elif UNIT.exists():
            remove_units()
        raise

    keep = {release, old_release}
    for item in releases.iterdir():
        if item not in keep:
            shutil.rmtree(item)
    print(f"\nSpark Cloud {version} 已{'升级' if upgrade else '安装'}，正在 127.0.0.1:{values['SPARK_PORT']} 运行。")
    if NGINX.exists():
        if old_files[SETTINGS] is not None and f"127.0.0.1:{values['SPARK_PORT']};" not in NGINX.read_text():
            print("端口已改变，请重新运行 spark-cloud https。")
    else:
        print("下一步，开启 HTTPS 访问：sudo spark-cloud https --domain 你的域名")
    if not upgrade:
        print("查看管理员令牌：sudo spark-cloud token")


def status(args):
    release = CURRENT.resolve(strict=True)
    manifest = verify(release)
    print("版本　　", manifest["version"], f"（提交 {manifest['commit']}）" if manifest["commit"] else "")
    identity = wait_ready(port(), release, seconds=3)
    size = (STATE / "service.sqlite").stat().st_size / 1048576
    print("服务　　 正常，仅监听", f"127.0.0.1:{port()}")
    print("Web　　　正常，与安装包一致")
    print("数据　　", f"{size:.1f} MiB，{STATE}")
    disk = shutil.disk_usage(STATE)
    print("磁盘　　", f"剩余 {disk.free / 1073741824:.1f} GiB" + ("，即将写满，请尽快清理或扩容" if disk.free < disk.total / 10 else ""))
    saved = sorted(BACKUPS.glob("spark-cloud-*.tar.gz"), key=lambda path: path.stat().st_mtime)
    print("最近备份", time.strftime("%Y-%m-%d %H:%M", time.localtime(saved[-1].stat().st_mtime)) if saved else "还没有")
    speech = all((EPISODES / "models" / name).exists() for name in MODELS)
    print("节目整理", "不可用，运行 spark-cloud episodes 安装" if not identity["episode"] else
          "可用" if speech else "可用，但不能转写没有字幕的节目")
    domain = re.search(r"server_name (\S+);", NGINX.read_text()) if NGINX.exists() else None
    print("公网地址", f"https://{domain[1]}" if domain else "未配置，运行 spark-cloud https")


def fetch_model(name, folder):
    file, digest = MODELS[name]
    print(f"正在下载转写模型 {name}…")
    with tempfile.TemporaryDirectory(prefix=".new-", dir=folder) as tmp:
        tmp = Path(tmp)
        actual = hashlib.sha256()
        with urllib.request.urlopen(MODELS_FROM + file, timeout=60) as source, open(tmp / file, "wb") as out:
            while block := source.read(1 << 20):
                actual.update(block)
                out.write(block)
        need(actual.hexdigest() == digest, f"下载的 {file} 与预期不符，没有安装。请重试。")
        if name == file:
            (tmp / file).rename(folder / name)
            return
        with tarfile.open(tmp / file) as tar:
            # The checksum has just confirmed the contents. Early releases of Python 3.11 lack the filter.
            tar.extractall(tmp / "out", **({"filter": "data"} if hasattr(tarfile, "data_filter") else {}))
        unpacked, = (tmp / "out").iterdir()
        shutil.rmtree(unpacked / "test_wavs", ignore_errors=True)
        unpacked.rename(folder / name)


def episodes(args):
    """Install or update what the service needs to process episodes on this server."""
    if args.remove:
        shutil.rmtree(EPISODES, ignore_errors=True)
        start()
        wait_ready(port(), CURRENT.resolve())
        print("已移除节目处理工具。已经整理好的节目不受影响。")
        return
    need(shutil.which("ffmpeg") and shutil.which("ffprobe"), "请先安装 ffmpeg，例如 sudo apt install ffmpeg。")
    folder = EPISODES / "models"
    folder.mkdir(parents=True, exist_ok=True)
    for leftover in (*folder.glob(".new-*"), *EPISODES.glob("venv-*")):
        if leftover.resolve() != (EPISODES / "venv").resolve():
            shutil.rmtree(leftover)
    missing = [] if args.captions_only else [name for name in MODELS if not (folder / name).exists()]
    room = 6 if missing else 2
    need(shutil.disk_usage(EPISODES).free >= room * 1073741824, f"磁盘空间不足，{EPISODES} 至少需要 {room} GiB 可用空间。")
    fresh = EPISODES / f"venv-{secrets.token_hex(4)}"
    try:
        print("正在安装字幕和转写工具…")
        try:
            run(sys.executable, "-m", "venv", fresh)
        except subprocess.CalledProcessError:
            raise Failure("Python 缺少 venv 模块。请先安装，例如 sudo apt install python3-venv。") from None
        run(fresh / "bin/python", "-m", "pip", "install", "--quiet", "--disable-pip-version-check", "--no-cache-dir",
            "--only-binary=:all:", *TOOLS)
        run(fresh / "bin/python", "-c", "import yt_dlp, sherpa_onnx, numpy")
        for name in missing:
            fetch_model(name, folder)
        # The service reads these files under another account.
        run("chmod", "-R", "a+rX,go-w", EPISODES)
        link = EPISODES / ".venv-new"
        link.unlink(missing_ok=True)
        link.symlink_to(fresh.name)
        previous = (EPISODES / "venv").resolve()
        link.replace(EPISODES / "venv")
    except BaseException:
        shutil.rmtree(fresh, ignore_errors=True)
        raise
    start()
    wait_ready(port(), CURRENT.resolve())
    if previous != EPISODES / "venv" and previous != fresh:
        shutil.rmtree(previous, ignore_errors=True)
    memory = os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") / 1073741824
    if not args.captions_only and memory < 5:
        print(f"注意：这台服务器有 {memory:.1f} GiB 内存，转写约需 3 GiB，可能因内存不够而失败。建议 8 GiB。")
    print("这台服务器可以整理节目了。成员要在网页「我的 → 整理节目的模型」选择自己的模型，才会翻译和写小结。")


def token(args):
    print((STATE / "owner.token").read_text())


def rotate_token(args):
    systemctl("stop", "spark-cloud")
    try:
        replace_token()
    finally:
        start()
    wait_ready(port(), CURRENT.resolve())
    print("新的管理员令牌：")
    token(args)
    print("旧令牌已失效，管理员已配对的设备和所有未使用的邀请也已失效。成员的令牌不受影响。\n"
          "如果旧令牌泄露过，请在 Mac 客户端的「成员与设备」中检查是否有不认识的成员。", file=sys.stderr)


def add_member(args):
    owner = (STATE / "owner.token").read_text()
    invitation = call(port(), owner, "invite", role="member", seconds=300)["invitation"]
    member = call(port(), invitation, "join")
    print("成员 ID ", member["id"])
    print("访问令牌", member["token"])
    print("令牌只显示这一次，请通过可靠的渠道交给本人。", file=sys.stderr)


def nginx_text():
    return NGINX.read_text() if NGINX.exists() else None


def configure_nginx(text):
    previous = nginx_text()
    try:
        with socket.socket(socket.AF_INET6) as probe_socket:
            probe_socket.bind(("::1", 0))
    except OSError:
        text = re.sub(r"(?m)^\s*listen \[::\].*\n", "", text)
    write(NGINX, text)
    try:
        run("nginx", "-t", "-q")
        systemctl("reload-or-restart", "nginx")
    except subprocess.CalledProcessError as exc:
        if previous is None:
            NGINX.unlink()
        else:
            write(NGINX, previous)
        raise Failure("nginx 没有接受新配置，已还原。请查看上面的错误。") from exc


def remove_nginx():
    NGINX.unlink()
    if subprocess.run(["nginx", "-t", "-q"]).returncode == 0:
        systemctl("reload-or-restart", "nginx")


def check_https(domain):
    deadline = time.monotonic() + 8
    while True:
        try:
            with socket.create_connection(("127.0.0.1", 443), timeout=10) as raw:
                with ssl.create_default_context().wrap_socket(raw, server_hostname=domain) as tls:
                    tls.sendall(f"GET / HTTP/1.0\r\nHost: {domain}\r\n\r\n".encode())
                    need(tls.recv(64).split()[1:2] == [b"200"], "nginx 没有正确转发到 Spark Cloud。请检查 nginx 日志。")
            return
        except (OSError, Failure) as exc:
            # nginx applies a reload in the background, so the first attempts can reach the old settings.
            if time.monotonic() < deadline:
                time.sleep(0.5)
            elif isinstance(exc, ssl.SSLCertVerificationError):
                print(f"注意：这台服务器不信任该证书（{exc.verify_message}）。浏览器会警告，Mac 客户端会拒绝连接。")
                return
            elif isinstance(exc, Failure):
                raise
            else:
                raise Failure(f"无法通过 443 端口连接 nginx：{exc}") from exc


def https(args):
    need(shutil.which("nginx") and NGINX.parent.is_dir(), "请先安装 nginx。")
    need(re.fullmatch(r"(?=.{1,253}$)([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z0-9-]{2,63}", args.domain),
         "域名格式不正确。")
    need(bool(args.cert) == bool(args.key), "--cert 和 --key 需要一起提供。")
    wait_ready(port(), CURRENT.resolve(), seconds=3)
    template = (CURRENT / "nginx.conf").read_text().replace("@DOMAIN@", args.domain).replace("@PORT@", str(port()))
    if args.cert:
        cert, key = (Path(os.path.abspath(p)) for p in (args.cert, args.key))
        for path in (cert, key):
            need(path.is_file() and re.fullmatch(r"[\w./@+-]+", str(path)), f"证书文件不存在，或路径含有特殊字符：{path}")
    else:
        need(shutil.which("certbot"), "请先安装 certbot，或用 --cert 和 --key 提供已有证书。")
        previous = nginx_text()
        live = Path("/etc/letsencrypt/live") / args.domain
        cert, key = live / "fullchain.pem", live / "privkey.pem"
        if not cert.exists():
            # Until a certificate exists, serve only the certificate challenge and never the service itself.
            (WEBROOT / ".well-known/acme-challenge").mkdir(parents=True, exist_ok=True)
            for path in (WEBROOT, WEBROOT / ".well-known", WEBROOT / ".well-known/acme-challenge"):
                path.chmod(0o755)
            configure_nginx(template[:template.index("server {\n    listen 443")])
        try:
            run("certbot", "certonly", "--webroot", "-w", WEBROOT, "-d", args.domain, "--cert-name", args.domain,
                "--keep-until-expiring", "--deploy-hook", "systemctl reload nginx",
                *(["--email", args.email] if args.email else []), *args.certbot)
            need(cert.exists(), "certbot 没有生成证书。")
        except BaseException:
            # A failed request for a new domain must not take down the site that already works.
            if previous:
                configure_nginx(previous)
            else:
                remove_nginx()
            raise
    configure_nginx(template.replace("@CERT@", str(cert)).replace("@KEY@", str(key)))
    check_https(args.domain)
    print(f"HTTPS 已配置：https://{args.domain}\n请从另一台设备打开该地址，确认防火墙已放行 80 和 443 端口。")


def make_backup(args):
    directory = args.directory.resolve()
    created = backup(directory)
    print(created)
    # Old copies go only after a new one has been written and verified.
    if args.keep_days:
        for path in directory.glob("spark-cloud-*.tar.gz"):
            if path != created and path.stat().st_mtime < time.time() - args.keep_days * 86400:
                path.unlink()


def restore(args):
    archive = args.archive.resolve(strict=True)
    systemctl("stop", "spark-cloud")
    try:
        previous = swap_state(archive)
    except BaseException:
        start()
        raise
    replaced = None
    try:
        try:
            replaced = revives_retired_token(previous)
        except sqlite3.Error:
            pass  # The previous data is missing or damaged, so its history is unknown.
        if replaced:
            replace_token()
        settled = settle_restore(previous)
        start()
        wait_ready(port(), CURRENT.resolve())
    except (Failure, subprocess.CalledProcessError):
        if previous.exists():
            systemctl("stop", "spark-cloud")
            STATE.rename(DATA / f"state.failed-{secrets.token_hex(4)}")
            previous.rename(STATE)
            start()
            raise Failure("恢复后的服务没有正常启动，已换回原来的数据。") from None
        raise
    if settled and settled["same"]:
        print("已恢复。备份之后移除的成员、更换的成员令牌、解除的设备、取消的共享和撤回的公开内容继续有效，没有随备份恢复。")
        if settled["removed"]:
            print(f"其中有 {settled['removed']} 位成员在备份之后被移除，仍保持移除。")
    else:
        print("已恢复。无法核对备份之后的变动：成员、令牌、设备、共享和公开内容都回到了备份时的状态。\n"
              "备份之后移除过的成员、撤回过的共享和公开内容，需要重新处理。")
    if replaced:
        print("备份里的管理员令牌已经作废，因此换成了新的。查看：sudo spark-cloud token")
    elif replaced is None:
        print("无法读取恢复前的数据，管理员令牌以备份时的为准。它若曾经泄露，请运行 sudo spark-cloud rotate-token")
    if previous.exists():
        print(f"恢复前的数据保留在 {previous}")


def uninstall(args):
    remove_units()
    if NGINX.exists():
        remove_nginx()
    COMMAND.unlink(missing_ok=True)
    shutil.rmtree(APP, ignore_errors=True)
    print(f"程序已卸载。数据、备份和设置仍保留：\n  {DATA}\n  {BACKUPS}\n  {SETTINGS}\n"
          "重新安装会继续使用这些数据。确认不再需要后，可自行删除。")


def main():
    parser = argparse.ArgumentParser(prog="spark-cloud", description="管理本机的 Spark Cloud")
    commands = parser.add_subparsers(dest="command", required=True)

    def command(name, action, text, change=False):
        sub = commands.add_parser(name, help=text, description=text)
        sub.set_defaults(action=action, change=change)
        return sub

    sub = command("install", install, "安装或升级，由 install.sh 调用", True)
    sub.add_argument("--port", type=int, choices=range(1024, 65536), metavar="端口", help="本机端口，默认 18762")
    sub.add_argument("--allow-older", action="store_true", help="允许用旧版本打开新版本写过的数据")
    command("check", lambda args: check(HERE), "校验安装包并用临时数据试运行")
    command("status", status, "查看版本和运行状态")
    sub = command("episodes", episodes, "安装或更新节目处理工具，服务会重启", True)
    sub.add_argument("--captions-only", action="store_true", help="只取字幕，不下载转写模型")
    sub.add_argument("--remove", action="store_true", help="移除节目处理工具")
    command("token", token, "显示管理员令牌")
    command("rotate-token", rotate_token, "更换管理员令牌，旧令牌立即失效", True)
    command("add-member", add_member, "新增成员并显示其访问令牌")
    sub = command("https", https, "配置 nginx 和 HTTPS 证书", True)
    sub.add_argument("--domain", required=True, help="已指向这台服务器的域名")
    sub.add_argument("--email", help="证书到期提醒邮箱，交给 certbot")
    sub.add_argument("--cert", help="已有证书的完整链")
    sub.add_argument("--key", help="已有证书的私钥")
    sub.add_argument("certbot", nargs="*", help="-- 之后的参数原样交给 certbot")
    sub = command("backup", make_backup, "备份数据，服务不停机", True)
    sub.add_argument("--keep-days", type=int, choices=range(1, 3651), metavar="天数", help="备份成功后删除更早的备份")
    sub.add_argument("directory", nargs="?", type=Path, default=BACKUPS, help=f"备份目录，默认 {BACKUPS}")
    command("restore", restore, "从备份恢复", True).add_argument("archive", type=Path, help="备份文件")
    command("uninstall", uninstall, "卸载程序，保留数据", True)
    args = parser.parse_args()
    sys.stdout.reconfigure(line_buffering=True)
    try:
        if args.command != "check":
            need(sys.platform == "linux" and os.geteuid() == 0, "请用 root 权限运行，例如在命令前加 sudo。")
            os.umask(0o022)
            need(args.command == "install" or CURRENT.exists(), "这台服务器还没有安装 Spark Cloud。")
        if args.change:
            with exclusive():
                args.action(args)
        else:
            args.action(args)
    except Failure as exc:
        sys.exit(str(exc))
    except subprocess.CalledProcessError as exc:
        sys.exit(f"命令执行失败：{' '.join(map(str, exc.cmd[:4]))}（退出码 {exc.returncode}）")
    except (OSError, http.client.HTTPException) as exc:
        sys.exit(f"操作失败：{exc}。可用 journalctl -u spark-cloud -n 50 查看服务日志。")


if __name__ == "__main__":
    main()
