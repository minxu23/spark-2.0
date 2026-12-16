#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
package="$project/clients/apple/macOS"
output="$project/.local/macOS"
scratch="$output/build"
mkdir -p "$output" "$project/.local/review"

python3 "$project/tools/design.py"
snapshots="$(mktemp -d "$project/.local/review/native.XXXXXX")"
SPARK_SNAPSHOT_DIR="$snapshots" swift test --package-path "$package" --scratch-path "$scratch"
python3 "$project/tools/check-mac-layout.py" "$snapshots"
printf '本次样例窗口保存在 %s\n' "$snapshots"
swift build --package-path "$package" --scratch-path "$scratch"
binary_dir="$(swift build --package-path "$package" --scratch-path "$scratch" --show-bin-path)"
release_dir="$(mktemp -d "$output/demo.XXXXXX")"
app="$release_dir/Spark 2.0.app"
mkdir -p "$app/Contents/MacOS"
mkdir -p "$app/Contents/Resources"
cp -R "$binary_dir/SparkMac_SparkMac.bundle" "$app/Contents/Resources/"
cp "$binary_dir/SparkMac" "$app/Contents/MacOS/SparkMac"
swift "$project/tools/mac-icon.swift" "$project/design/system/icons/spark.svg" "$snapshots/Spark.iconset"
iconutil -c icns "$snapshots/Spark.iconset" -o "$app/Contents/Resources/Spark.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.spark2.macos.demo</string>
<key>CFBundleExecutable</key><string>SparkMac</string>
<key>CFBundleDisplayName</key><string>Spark 2.0</string>
<key>CFBundleIconFile</key><string>Spark.icns</string>
<key>CFBundleName</key><string>Spark 2.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
agents="$app/Contents/Library/LaunchAgents"
mkdir -p "$agents"
cat > "$agents/local.spark2.refresh.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>Label</key><string>local.spark2.refresh</string>
<key>BundleProgram</key><string>Contents/MacOS/SparkMac</string>
<key>ProgramArguments</key><array><string>SparkMac</string><string>--refresh-subscriptions</string></array>
<key>StartInterval</key><integer>3600</integer>
<key>ProcessType</key><string>Background</string>
</dict></plist>
PLIST
plutil -lint "$agents/local.spark2.refresh.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
