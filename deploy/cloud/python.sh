# 供 build.sh 和 install.sh 引用。选出 3.11 或更新的 Python，结果放在 $python。
python=${SPARK_PYTHON:-}
if [[ -z "$python" ]]; then
    for name in python3 python3.15 python3.14 python3.13 python3.12 python3.11; do
        found=$(command -v "$name" || true)
        if [[ -n "$found" ]] && "$found" -I -c 'import sys, sqlite3, ssl; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
            python=$found
            break
        fi
    done
fi
if [[ -z "$python" ]] || ! "$python" -I -c 'import sys, sqlite3, ssl; sys.exit(sys.version_info < (3, 11))'; then
    echo '需要 Python 3.11 或更新版本。安装后重试，或用 SPARK_PYTHON=/路径/python3 指定。' >&2
    exit 1
fi
