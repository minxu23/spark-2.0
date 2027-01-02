#!/bin/bash
# Bundle the already tested app and exactly the server files it needs.
set -euo pipefail
umask 077
project="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project"
app=${1:?请传入通过测试的 Mac 应用的绝对路径}
test -x "$app/Contents/MacOS/SparkMac"
codesign --verify --strict "$app"
source_app="$app"
python3 tools/verify-baseline.py verify "$source_app"
beta="$(dirname "$project")/Spark 2.0 Beta"
[[ ! -L "$beta" ]] || exit 1
mkdir -p "$beta"
if pgrep -f "^$beta/Spark 2[.]0[.]app/Contents/MacOS/SparkMac" >/dev/null || lsof -t +d "$beta/runtime" >/dev/null 2>&1; then
    echo "请先退出 Beta 应用并停止本机 Beta 服务。" >&2
    exit 1
fi
out=$(mktemp -d "$beta/.build.XXXXXXXX")
ditto "$app" "$out/Spark 2.0.app"
app="$out/Spark 2.0.app"
cmp "$source_app/Contents/MacOS/SparkMac" "$app/Contents/MacOS/SparkMac"
codesign --verify --strict "$app"
runtime="$out/runtime"
mkdir -p "$runtime"/{servers,packages/foundation,packages/episodes,clients/web,contracts/schemas/investment}
cp packages/foundation/*.py "$runtime/packages/foundation/"
cp packages/episodes/*.py "$runtime/packages/episodes/"
cp servers/{service,transport}.py "$runtime/servers/"
cp clients/web/{index.html,subscription.css,subscription.js,markdown.js,reader-text.js,exact-marks.js,pairing.js,access.js,shelf.js,lookback.js,editor.js,answers.js,digests.js,comfort.js,look.js,pdf-text.js,pdf.mjs,pdf-worker.mjs,pdf-maps.json,investment.css,investment-analysis.js,investment-reviews.js,investment.js,icon-team.png,icon-cloud.png} "$runtime/clients/web/"
cp contracts/schemas/investment/records.json "$runtime/contracts/schemas/investment/"
cp docs/使用与迁移/基线版使用说明.md "$out/使用说明.md"
python3 tools/verify-baseline.py launchers "$out"
swift tools/launcher-icons.swift design/system/service-icons "$out"
python3 tools/verify-baseline.py verify "$source_app" "$out"
# Exchange only packaged entries. Leave the library and all user files in place.
swift - "$out" "$beta" <<'SWIFT'
import Foundation
let fm = FileManager.default
let stage = URL(fileURLWithPath: CommandLine.arguments[1])
let beta = URL(fileURLWithPath: CommandLine.arguments[2])
let entries = try fm.contentsOfDirectory(atPath:stage.path).map {
    (stage.appendingPathComponent($0), beta.appendingPathComponent($0))
}
var done = [(URL, URL, Bool)]()
do {
    for (src,dst) in entries {
        let existed = fm.fileExists(atPath:dst.path)
        if existed {
            guard renamex_np(src.path,dst.path,UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
            }
        } else {
            try fm.moveItem(at:src,to:dst)
        }
        done.append((src,dst,existed))
    }
} catch {
    for (src,dst,existed) in done.reversed() {
        if existed { _ = renamex_np(src.path,dst.path,UInt32(RENAME_SWAP)) }
        else { try fm.moveItem(at:dst,to:src) }
    }
    throw error
}
if done.contains(where: { $0.2 }) {
    try fm.trashItem(at:stage,resultingItemURL:nil)
} else {
    _ = rmdir(stage.path) // empty staging directory
}
// 44 号起启动文件改名。旧文件校验的是旧运行包，留着也打不开。
for name in ["启动 Spark Team.command", "启动 Spark Cloud.command"] {
    let old = beta.appendingPathComponent(name)
    if fm.fileExists(atPath:old.path) { try fm.trashItem(at:old,resultingItemURL:nil) }
}
SWIFT
printf '%s\n' "$beta"
