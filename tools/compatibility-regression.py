"""Run the 44 Spark compatibility checks with disposable fixtures, or verify complete suite logs."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MATRIX = Path(__file__).with_name("compatibility-tests.txt")
EXPECTED = {f"{letter}{index:02}" for letter, n in zip("ABCD", (14, 11, 11, 8)) for index in range(1, n + 1)}
MODULES = "subscription_flow subscription_sources subscription_fetch asr_reuse youtube_gate podcast_episodes cloud_episodes episode_captions migrate_legacy_library attachment_integrity library stage20_sync"


def matrix():
    cases = {}
    for row in MATRIX.read_text().splitlines():
        code, *tests = row.split()
        if code in cases or not tests or any(not re.fullmatch(r"(Mac|Shared|Python):\w+", t) for t in tests):
            raise ValueError(row)
        cases[code] = set(tests)
    if set(cases) != EXPECTED:
        raise ValueError(set(cases) ^ EXPECTED)
    return cases


def check(cases, logs):
    passed = set()
    complete = True
    for target, path in logs.items():
        text = path.read_text(errors="replace")
        if target == "Python":
            matches = re.findall(r"::(test_\w+)(?:\[.*?\])? PASSED", text)
            done = re.search(r"^=+ .*\d+ passed.*in [\d.]+s(?: \([0-9:]+\))? =+", text, re.M)
            bad = re.search(r"^.* (?:FAILED|ERROR) |^(?:FAILED|ERROR|SUBFAILED)\b", text, re.M)
        else:
            matches = re.findall(r"✔ Test (\w+)\([^\n]*?\)(?: with \d+ test cases?)? passed after", text)
            done = re.search(r"✔ Test run with .* passed after", text)
            bad = re.search(r"✘ Test |error: (?:Process|fatalError)|^error:|targets reported failures", text, re.M)
        if not done or bad:
            print(f"{target} 未通过或日志不完整，见 {path}")
            complete = False
            continue
        passed.update(target + ":" + name for name in matches)
    missing = {code: tests - passed for code, tests in cases.items() if tests - passed}
    for code, tests in missing.items():
        print(code, "未取得通过记录", *sorted(tests))
    print(f"{len(cases)-len(missing)}/44 项有完整通过记录")
    return int(not complete or bool(missing))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--logs", nargs=3, type=Path, metavar=("MAC", "SHARED", "PYTHON"))
    parser.add_argument("--wechat-html", type=Path, help="离线公众号回归样本")
    args = parser.parse_args()
    cases = matrix()
    if args.logs:
        return check(cases, dict(zip(("Mac", "Shared", "Python"), args.logs)))
    if not args.wechat_html or not args.wechat_html.is_file():
        parser.error("请用 --wechat-html 指定离线文章样本")
    source = ROOT / "test_valut"
    if not source.exists() and ROOT.parent.name == ".local":
        source = ROOT.parent.parent / "test_valut"
    if source.is_symlink() or not source.is_dir() or any(p.is_symlink() for p in source.rglob("*")):
        parser.error("test_valut 不可用或含符号链接")
    output = Path(tempfile.mkdtemp(prefix="spark-compat-", dir="/private/tmp"))
    print("测试日志", output, flush=True)
    logs = {}
    with tempfile.TemporaryDirectory(dir=output) as work:
        home = Path(work)
        shutil.copytree(source, home / "vault", symlinks=True)
        env = dict(PATH=os.environ["PATH"], HOME=work, CFFIXED_USER_HOME=work, TMPDIR=work+"/",
                   SPARK_NO_BROWSER="1", SPARK_STAGED_COPY=str(home / "vault"),
                   SPARK_WECHAT_FIXTURE=str(args.wechat_html.resolve()), PYTHONDONTWRITEBYTECODE="1",
                   PYTHONPATH=".:tests/integration", PYTEST_DISABLE_PLUGIN_AUTOLOAD="1")
        for target, package in (("Shared", "Shared"), ("Mac", "macOS"), ("Python", None)):
            if package:
                names = sorted({t.split(":")[1] for ts in cases.values() for t in ts if t.startswith(target+":")})
                cmd = ["swift","test","--no-parallel","--package-path","clients/apple/"+package,
                       "--scratch-path",str(home / package), "--filter", "|".join(names)]
            else:
                cmd = [sys.executable,"-m","pytest","-v","-p","no:cacheprovider","--tb=short"]
                cmd += ["tests/integration/test_"+n+".py" for n in MODULES.split()]
            logs[target] = output / (target+".log")
            with logs[target].open("w") as log:
                result = subprocess.run(cmd, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT)
            if result.returncode:
                print(target, "失败，见", logs[target])
                return 1
    return check(cases, logs)


if __name__ == "__main__":
    sys.exit(main())
