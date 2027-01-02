"""Reject stale Mac builds and incomplete staged Beta distributions."""
import hashlib
import json
import plistlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MAC = ROOT / "clients/apple/macOS"
INGEST = ROOT / "packages/ingestion"


def digest(path):
    if path.is_symlink() or not path.is_file():
        raise SystemExit(f"缺少常规文件或存在符号链接 {path}")
    return hashlib.sha256(path.read_bytes()).hexdigest()


def tree(base, paths):
    result = {}
    for path in paths:
        if path.is_symlink():
            raise SystemExit(f"构建目录存在符号链接 {path}")
        if path.is_dir():
            result.update(tree(base, sorted(path.iterdir())))
        elif path.name != ".DS_Store":
            result[str(path.relative_to(base))] = digest(path)
    return result


def packaged_files():
    files = {f"runtime/packages/{folder}/{p.name}": p for folder in ("foundation", "episodes")
             for p in (ROOT / "packages" / folder).glob("*.py")}
    for f in ("servers/service.py", "servers/transport.py", "clients/web/index.html",
              "clients/web/subscription.css", "clients/web/subscription.js", "clients/web/markdown.js", "clients/web/reader-text.js", "clients/web/exact-marks.js", "clients/web/pairing.js", "clients/web/access.js", "clients/web/shelf.js", "clients/web/lookback.js", "clients/web/editor.js", "clients/web/answers.js", "clients/web/digests.js", "clients/web/comfort.js", "clients/web/look.js", "clients/web/pdf-text.js", "clients/web/pdf.mjs", "clients/web/pdf-worker.mjs", "clients/web/pdf-maps.json", "clients/web/investment.css",
              "clients/web/investment-analysis.js", "clients/web/investment-reviews.js", "clients/web/investment.js",
              "clients/web/icon-team.png", "clients/web/icon-cloud.png", "contracts/schemas/investment/records.json"):
        files["runtime/" + f] = ROOT / f
    files["使用说明.md"] = ROOT / "docs/使用与迁移/基线版使用说明.md"
    return {name: digest(p) for name, p in files.items()}


BINARY = "Spark 2.0.app/Contents/MacOS/SparkMac"


def launcher(files, binary):
    template = (ROOT / "tools/start-baseline.command").read_bytes()
    hashes = {name: value for name, value in files.items() if name.startswith("runtime/")}
    hashes[BINARY] = digest(binary)
    marker = b"__SPARK_RUNTIME_HASHES__"
    if template.count(marker) != 1:
        raise SystemExit("启动文件缺少运行包校验位置。")
    return template.replace(marker, json.dumps(hashes, sort_keys=True).encode())


LAUNCHERS = ("Spark Team.command", "Spark Cloud.command")


def runtime(binary):
    files = packaged_files()
    stamp = hashlib.sha256(launcher(files, binary)).hexdigest()
    return {**files, **dict.fromkeys(LAUNCHERS, stamp)}


def inputs():
    paths = [base / name for base in (MAC, INGEST, MAC.parent / "Shared") for name in ("Sources", "Package.swift")]
    paths += [MAC.parent / "Shared/Tests", MAC / "Tests", MAC / "LaunchAgents", MAC / "DockTile", MAC / "Share", ROOT / "design/system"]
    paths += [ROOT / "tools" / name for name in ("build-mac-demo.sh", "package-baseline.sh",
              "verify-baseline.py", "mac-icon.swift", "launcher-icons.swift", "design.py", "check-mac-layout.py")]
    paths.append(ROOT / "tools/start-baseline.command")
    return {"sources": tree(ROOT, paths), "runtime": packaged_files()}


def check(actual, expected):
    if actual != expected:
        raise SystemExit("构建输入或产物已变更，请重新构建并验收。")


def main():
    mode, path, *extra = sys.argv[1:]
    path = Path(path)
    if mode == "launchers":
        script = launcher(packaged_files(), path / BINARY)
        for name in LAUNCHERS:
            target = path / name
            with target.open("xb") as stream:
                stream.write(script)
            target.chmod(0o700)
        return
    current = inputs()
    if mode == "begin":
        path.write_text(json.dumps(current, sort_keys=True))
        return
    receipt = path.parent / "build-receipt.json"
    if mode == "finish":
        check(current, json.loads(Path(extra[0]).read_text()))
    current["app"] = tree(path, [path])
    if mode == "finish":
        receipt.write_text(json.dumps(current, sort_keys=True))
    elif mode == "verify":
        check(current, json.loads(receipt.read_text()))
        if extra:
            stage = Path(extra[0])
            app = stage / "Spark 2.0.app"
            check(tree(app, [app]), current["app"])
            with (app / "Contents/Info.plist").open("rb") as stream:
                if plistlib.load(stream).get("CFBundleIdentifier") != "local.spark2.macos.baseline14":
                    raise SystemExit("请使用 bash tools/build-mac-demo.sh --beta 构建。")
            expected = runtime(path / "Contents/MacOS/SparkMac")
            check(tree(stage, [stage / "runtime"] + [stage / k for k in expected
                  if not k.startswith("runtime/")]), expected)
    else:
        raise SystemExit("未知校验模式")


if __name__ == "__main__":
    main()
