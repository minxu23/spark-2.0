#!/bin/bash
# Run from the worktree root. Build a loopback-only copy, never modify the user's Mac app.
set -euo pipefail
case "${1:-}" in
    ""|--delivery) ;;
    *) echo "usage: bash prepare.sh [--delivery]" >&2; exit 2 ;;
esac
umask 077
D=$(mktemp -d /private/tmp/spark-usb.XXXXXX)
echo "Fixture directory: $D"
H=clients/apple/macOS
mkdir -p "$D"/{home,tmp,cache}
git archive HEAD "$H" clients/apple/Shared packages/ingestion | tar -xf - -C "$D"
if [[ "${1:-}" == --delivery ]]; then
    cp tools/android-usb/CableDelivery.swift "$D/$H/Sources/SparkMac/"
    target=(--product SparkMac)
else
    cp tools/android-usb/USBCableLive.swift "$D/$H/Tests/SparkMacTests/"
    target=(--build-tests)
fi
python3 - "$D/$H/Sources/SparkMac" "${1:-}" <<'PY'
from pathlib import Path
import sys
def change(name, old, new):
    path = Path(sys.argv[1])/name
    src = path.read_text()
    if src.count(old) != 1:
        raise RuntimeError("Check loopback isolation in " + name)
    path.write_text(src.replace(old, new))
change("PersonalServer.swift", "parameters.allowLocalEndpointReuse = true",
       "parameters.allowLocalEndpointReuse = true; parameters.requiredInterfaceType = .loopback")
if sys.argv[2] == "--delivery":
    change("BackgroundRefresh.swift", "@main @MainActor enum SparkEntry", "@MainActor enum SparkEntry")
else:
    change("PersonalShare.swift", "var addresses = Self.addresses(openPort)",
       r'var addresses = [URL(string: "https://127.0.0.1:\(openPort)")!]')
PY
cd "$D/$H"
export HOME="$D/home" CFFIXED_USER_HOME="$D/home" TMPDIR="$D/tmp" CLANG_MODULE_CACHE_PATH="$D/cache"
swift build "${target[@]}" --disable-sandbox --scratch-path "$D/build" --cache-path "$D/cache"
