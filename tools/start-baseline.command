#!/bin/bash
# Local trial only. Service state and credentials never travel with the application.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")" && pwd)"
case "$(basename "$0")" in
    '启动 Spark Team.command') mode=team; port=18761 ;;
    '启动 Spark Cloud.command') mode=cloud; port=18762 ;;
    *) echo '请从基线版文件夹运行对应的启动文件。'; exit 1 ;;
esac
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
export SPARK_NO_BROWSER=1
python3 -I -B -c 'import sys; sys.exit(sys.version_info < (3,11))' || {
    echo '需要 Python 3.11 或更新版本。'; exit 1
}
# Check both service entry points and their shared Web assets before opening state.
python3 -I -B - "$root" <<'PYTHON'
from pathlib import Path
import hashlib, sys
root = Path(sys.argv[1]).resolve(strict=True)
expected = __SPARK_RUNTIME_HASHES__
def check():
    team = root / "启动 Spark Team.command"
    cloud = root / "启动 Spark Cloud.command"
    if any(p.is_symlink() or not p.is_file() for p in (team, cloud)):
        return False
    if team.read_bytes() != cloud.read_bytes():
        return False
    worker = root / "Spark 2.0.app/Contents/MacOS/SparkMac"
    if not worker.is_file() or worker.resolve() != worker:
        return False
    actual = {worker.relative_to(root).as_posix(): hashlib.sha256(worker.read_bytes()).hexdigest()}
    runtime = root / "runtime"
    if runtime.is_symlink():
        return False
    for path in runtime.rglob("*"):
        if path.is_symlink():
            return False
        if path.is_dir() or path.name == ".DS_Store":
            continue
        key = path.relative_to(root).as_posix()
        if not path.is_file() or key not in expected:
            return False
        actual[key] = hashlib.sha256(path.read_bytes()).hexdigest()
    return actual == expected
if not check():
    sys.exit("Team、Cloud 与 Web 文件版本不一致或不完整，请重新安装完整的 Spark 2.0 Beta。")
PYTHON
state="$HOME/Library/Application Support/SparkBaseline14/$mode"
args=(--state "$state" --port "$port" --worker "$root/Spark 2.0.app/Contents/MacOS/SparkMac")
if [[ ! -e "$state" ]]; then args+=(--init); fi
if [[ -z "${SPARK_EPISODE_MODEL:-}" ]]; then
    echo '未指定小结模型。可输入已安装的 Ollama 模型名，直接回车仅保存整理稿，稍后可重试小结。'
    read -r SPARK_EPISODE_MODEL || exit 1
    export SPARK_EPISODE_MODEL
fi
cd "$root/runtime"
exec python3 -I -B -c '
import os, sys
sys.path.insert(0, os.getcwd())
from servers.service import main
mode = sys.argv.pop(1)
main(mode)
' "$mode" "${args[@]}"
