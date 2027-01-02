"""Build the Spark Cloud server package: service, Web client, installer and a checksum manifest."""
import argparse
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
PROJECT = HERE.parents[1]
# The service hard-codes these client files. Anything else in clients/web is for development.
WEB = ("index.html", "subscription.css", "subscription.js", "markdown.js", "reader-text.js", "exact-marks.js", "pairing.js", "access.js", "shelf.js", "lookback.js", "editor.js", "answers.js", "digests.js", "comfort.js", "look.js", "pdf-text.js", "pdf.mjs", "pdf-worker.mjs", "pdf-maps.json", "investment.css", "investment-analysis.js", "investment-reviews.js", "investment.js", "icon-cloud.png")
# Research projects read their field table from here.
RULES = "contracts/schemas/investment/records.json"
INSTALLER = ("install.sh", "python.sh", "manage.py", "spark-cloud.service",
             "spark-cloud-backup.service", "spark-cloud-backup.timer", "nginx.conf")
GUIDE = PROJECT / "docs/使用与迁移/Spark Cloud 服务器安装说明.md"


def sources():
    yield PROJECT / "servers/service.py", "runtime/servers/service.py"
    yield PROJECT / "servers/transport.py", "runtime/servers/transport.py"
    yield PROJECT / "servers/cloud/__main__.py", "runtime/servers/cloud/__main__.py"
    for path in sorted((PROJECT / "packages/foundation").glob("*.py")):
        yield path, "runtime/packages/foundation/" + path.name
    for path in sorted((PROJECT / "packages/episodes").glob("*.py")):
        yield path, "runtime/packages/episodes/" + path.name
    yield PROJECT / RULES, "runtime/" + RULES
    for name in WEB:
        yield PROJECT / "clients/web" / name, "runtime/clients/web/" + name
    for name in INSTALLER:
        yield HERE / name, name
    yield GUIDE, "安装说明.md"
    yield PROJECT / "THIRD_PARTY_NOTICES.txt", "THIRD_PARTY_NOTICES.txt"


def base_version():
    # The Mac packaging script holds the product version, so all parts share one number.
    script = (PROJECT / "tools/build-mac-demo.sh").read_text()
    found = re.search(r"CFBundleShortVersionString -string (\d+(?:\.\d+)+)", script)
    if not found:
        sys.exit("无法从 tools/build-mac-demo.sh 读取版本号。")
    return found[1]


def commit():
    """Return the commit, or an empty string for a source archive without Git history."""
    def git(*args):
        return subprocess.run(["git", "-C", PROJECT, *args], capture_output=True, text=True, check=True).stdout.strip()
    try:
        if Path(git("rev-parse", "--show-toplevel")).resolve() != PROJECT:
            return ""
        return git("rev-parse", "--short=10", "HEAD") + ("（含未提交修改）" if git("status", "--porcelain") else "")
    except (OSError, subprocess.CalledProcessError):
        return ""


def archive(stage, name, target):
    # Fixed owners, order and times: the same source always gives the same package.
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.PAX_FORMAT) as tar:
        for path in sorted(p for p in stage.rglob("*") if p.is_file()):
            info = tarfile.TarInfo(f"{name}/{path.relative_to(stage).as_posix()}")
            info.size = path.stat().st_size
            info.mode = 0o755 if path.name == "install.sh" else 0o644
            with path.open("rb") as data:
                tar.addfile(info, data)
    target.write_bytes(gzip.compress(raw.getvalue(), mtime=0))


def main():
    parser = argparse.ArgumentParser(description="生成 Spark Cloud 安装包")
    parser.add_argument("--output", type=Path, default=PROJECT / "dist", help="输出目录，默认为仓库下的 dist")
    output = parser.parse_args().output.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp) / "package"
        for source, name in sources():
            target = stage / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
            if source.suffix == ".py":
                compile(source.read_bytes(), str(source), "exec")
        files = {p.relative_to(stage).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                 for p in sorted(stage.rglob("*")) if p.is_file()}
        digest = hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest()
        version = f"{base_version()}-{digest[:8]}"
        (stage / "manifest.json").write_text(json.dumps(
            dict(version=version, commit=commit(), files=files), ensure_ascii=False, indent=1) + "\n")
        print("正在试运行打包后的服务和 Web 客户端…", flush=True)
        subprocess.run([sys.executable, "-I", "-B", stage / "manage.py", "check"], check=True)
        output.mkdir(parents=True, exist_ok=True)
        name = "spark-cloud-" + version
        package = output / (name + ".tar.gz")
        archive(stage, name, package)
        checksum = output / (name + ".tar.gz.sha256")
        checksum.write_text(f"{hashlib.sha256(package.read_bytes()).hexdigest()}  {package.name}\n")
    print(package)


if __name__ == "__main__":
    main()
