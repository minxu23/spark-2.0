#!/bin/bash
# 从源码生成 Spark Cloud 安装包，含 Cloud 服务和 Web 客户端。不需要 root，不联网。
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/python.sh"
exec "$python" -I -B "$here/build.py" "$@"
