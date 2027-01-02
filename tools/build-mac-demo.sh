#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
package="$project/clients/apple/macOS"
output="$project/.local/macOS"
scratch="$output/build"
mkdir -p "$output" "$project/.local/review"

python3 "$project/tools/design.py"
snapshots="$(mktemp -d "$project/.local/review/native.XXXXXX")"
python3 "$project/tools/verify-baseline.py" begin "$snapshots/inputs.json"
# 默认不跑整套测试。只有要在 GitHub 上发布的版本才跑：设 SPARK_RELEASE_TESTS=1，一天最多一次。
# 窗口布局检查依赖测试生成的样例，所以跟着测试一起跑。
stamp="$project/.local/review/release-tests.day"
today="$(date +%Y-%m-%d)"
if [[ "${SPARK_RELEASE_TESTS:-}" = 1 ]]; then
    if [[ -f "$stamp" && "$(cat "$stamp")" = "$today" ]]; then
        echo "提醒：今天（$today）已经跑过整套测试，一天最多一次，本次不再跑。" >&2
    else
        SPARK_SNAPSHOT_DIR="$snapshots" swift test --package-path "$package" --scratch-path "$scratch"
        python3 "$project/tools/check-mac-layout.py" "$snapshots"
        printf '%s\n' "$today" > "$stamp"
    fi
else
    echo "未跑整套测试（默认）。要发布到 GitHub 的版本才设 SPARK_RELEASE_TESTS=1。"
fi
# 列出相对 SPARK_COMPARE_FROM 改过的产品代码文件；涉及删除、同步、保存的标出来，便于核对相关测试。
if [[ -n "${SPARK_COMPARE_FROM:-}" ]] && base="$(git -C "$project" rev-parse --verify --quiet "${SPARK_COMPARE_FROM}^{commit}")"; then
    echo "相对 $base 改过的代码文件："
    git -C "$project" diff --name-only "$base" -- clients packages servers contracts | while IFS= read -r f; do
        mark=""
        if git -C "$project" diff -U0 "$base" -- "$f" | grep -E '^[-+][^-+]' | grep -q -E 'removeItem|trashItem|unlink|rmdir|delete|Delete|moveItem|renamex?_np|rename\(|atomically|write\(|sync|Sync|删除|废纸篓|保存'; then
            mark="  [涉及删除/同步/保存]"
        fi
        printf '  %s%s\n' "$f" "$mark"
    done
fi
printf '本次样例窗口保存在 %s\n' "$snapshots"
# 不优化的版本打开大资料库要多花一倍时间。优化后的版本不含 --verify-installed-windows，那项检查要另建调试版。
swift build -c release --package-path "$package" --scratch-path "$scratch"
binary_dir="$(swift build -c release --package-path "$package" --scratch-path "$scratch" --show-bin-path)"
release_dir="$(mktemp -d "$output/demo.XXXXXX")"
app="$release_dir/Spark 2.0.app"
mkdir -p "$app/Contents/MacOS"
mkdir -p "$app/Contents/Resources"
cp -R "$binary_dir/SparkMac_SparkMac.bundle" "$app/Contents/Resources/"
cp "$binary_dir/SparkMac" "$app/Contents/MacOS/SparkMac"
cp "$project/THIRD_PARTY_NOTICES.txt" "$app/Contents/Resources/"
swift "$project/tools/mac-icon.swift" "$package/Sources/SparkMac/AppIcons" "$snapshots/Spark.iconset"
iconutil -c icns "$snapshots/Spark.iconset" -o "$app/Contents/Resources/Spark.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.spark2.macos.demo</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>CFBundleExecutable</key><string>SparkMac</string>
<key>CFBundleDisplayName</key><string>Spark 2.0</string>
<key>CFBundleIconFile</key><string>Spark.icns</string>
<key>CFBundleName</key><string>Spark 2.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSDockTilePlugIn</key><string>SparkDockTile.docktileplugin</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
if [[ "${1:-}" = --beta ]]; then
    plutil -replace CFBundleIdentifier -string local.spark2.macos.baseline14 "$app/Contents/Info.plist"
    plutil -replace CFBundleShortVersionString -string 0.1.17 "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string 94 "$app/Contents/Info.plist"
fi
plutil -lint "$app/Contents/Info.plist"
agents="$app/Contents/Library/LaunchAgents"
mkdir -p "$agents"
cp "$package/LaunchAgents/local.spark2.refresh.plist" "$agents/"
plutil -lint "$agents/local.spark2.refresh.plist"
plugin="$app/Contents/PlugIns/SparkDockTile.docktileplugin"
mkdir -p "$plugin/Contents/MacOS"
cp "$package/DockTile/Info.plist" "$plugin/Contents/"
plutil -lint "$plugin/Contents/Info.plist"
xcrun swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos15.0" -module-name SparkDockTile \
    -Xlinker -install_name -Xlinker @rpath/SparkDockTile \
    -emit-library -o "$plugin/Contents/MacOS/SparkDockTile" \
    "$package/DockTile/SparkDockTile.swift" "$package/Sources/SparkMac/AppIcon.swift"
if [[ "${1:-}" = --beta ]]; then strip -S -x "$plugin/Contents/MacOS/SparkDockTile"; fi
codesign --force --sign - "$plugin"
# 系统分享菜单的扩展。它在沙盒里，只能写应用自己名下的那一个交接文件夹。
app_id="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
share="$app/Contents/PlugIns/SparkShare.appex"
mkdir -p "$share/Contents/MacOS"
cp "$binary_dir/SparkShare" "$share/Contents/MacOS/SparkShare"
cp "$package/Share/Info.plist" "$share/Contents/"
# 安装包会公开发布，去掉程序里带着本机路径的调试符号。
if [[ "${1:-}" = --beta ]]; then strip -S -x "$app/Contents/MacOS/SparkMac" "$share/Contents/MacOS/SparkShare"; fi
plutil -replace CFBundleIdentifier -string "$app_id.share" "$share/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
    plutil -replace "$key" -string "$(plutil -extract "$key" raw "$app/Contents/Info.plist")" "$share/Contents/Info.plist"
done
plutil -lint "$share/Contents/Info.plist"
sed "s/SPARK_APP_ID/$app_id/" "$package/Share/Share.entitlements" > "$snapshots/Share.entitlements"
codesign --force --sign - --entitlements "$snapshots/Share.entitlements" "$share"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
python3 "$project/tools/verify-baseline.py" finish "$app" "$snapshots/inputs.json"
printf '%s\n' "$app"
