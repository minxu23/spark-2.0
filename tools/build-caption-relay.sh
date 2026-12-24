#!/bin/bash
# 生成 Mac 字幕代取程序的安装包：dist/spark-caption-relay.zip
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$root/dist}"
mkdir -p "$output"
ROOT="$root" OUTPUT="$output" python3 - <<'PY'
import os, zipfile
from pathlib import Path
root, output = Path(os.environ["ROOT"]), Path(os.environ["OUTPUT"]) / "spark-caption-relay.zip"
files = {"install.sh": "tools/caption-relay/install.sh", "relay.py": "tools/caption-relay/relay.py", "说明.md": "docs/使用与迁移/Mac 代取字幕程序.md",
         "packages/episodes/captions.py": "packages/episodes/captions.py", "packages/foundation/youtube_gate.py": "packages/foundation/youtube_gate.py"}
with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
    for name, source in files.items():
        info = zipfile.ZipInfo("spark-caption-relay/" + name)
        info.external_attr = (0o755 if name.endswith(".sh") else 0o644) << 16
        info.compress_type = zipfile.ZIP_DEFLATED
        archive.writestr(info, (root / source).read_bytes())
print(output)
PY
