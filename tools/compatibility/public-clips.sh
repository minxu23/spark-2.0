#!/bin/bash
# Explicit online acceptance only. Contacts WeChat and its CDN, arXiv, FxTwitter and example.org.
# Arguments are the frozen test_valut snapshot and a folder of Spark 1.0 comparison outputs.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
base=${1:?Pass an absolute path to the frozen test_valut copy}
legacy=${2:?Pass an absolute path to the 1.0 results}
[[ "$base" = /* && "$legacy" = /* && -d "$base/播客" && -d "$base/剪藏" && -f "$legacy/wx/article.json" && -f "$legacy/X/article.json" ]]
[[ ! -L "$base" && -z "$(find "$base" -type l -print -quit)" ]]
d=$(mktemp -d /private/tmp/spark-check76-XXXXXXXX)
echo "$d"
mkdir -p "$d"/{clients/apple/macOS/Tests/SparkMacTests,clients/apple/Shared,packages/ingestion,tmp}
cp -Rp "$base" "$d/Spark"
for p in clients/apple/Shared clients/apple/macOS packages/ingestion; do
  cp -Rp "$p"/{Package.swift,Sources} "$d/$p/"
done
cp -Rp clients/apple/macOS/Share "$d/clients/apple/macOS/"
cp tools/compatibility/Probe.swift "$d/clients/apple/macOS/Tests/SparkMacTests/"
env -i PATH="$PATH" HOME="$d" CFFIXED_USER_HOME="$d" TMPDIR="$d/tmp/" SPARK_CHECK_ROOT="$d/Spark" \
  swift test --no-parallel --package-path "$d/clients/apple/macOS" --scratch-path "$d/build" --filter AuditPublicClips
python3 tools/verify-compatibility-output.py --library "$d/Spark" --legacy "$legacy" --baseline "$base"
