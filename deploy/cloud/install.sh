#!/bin/bash
# 安装或升级 Spark Cloud。在解压后的安装包目录内以 root 运行。
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/python.sh"
exec "$python" -I -B "$here/manage.py" install "$@"
