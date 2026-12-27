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
# SPARK_TESTED_COMMIT=<已整套通过的提交> 时，若它是当前提交的祖先，且两者之间只改了 docs/、
# 构建号（CFBundleVersion 或 CFBundleShortVersionString 所在的行），就沿用它的测试结果，不再跑整套。
# 没设变量或条件不符时，照旧跑整套。
skip_tests=0
if [[ -n "${SPARK_TESTED_COMMIT:-}" ]]; then
    tested="$(git -C "$project" rev-parse --verify --quiet "${SPARK_TESTED_COMMIT}^{commit}" || true)"
    if [[ -z "$tested" ]]; then
        echo "SPARK_TESTED_COMMIT 不是有效提交，照旧跑整套测试。" >&2
    elif ! git -C "$project" merge-base --is-ancestor "$tested" HEAD; then
        echo "$tested 不是当前提交的祖先，照旧跑整套测试。" >&2
    else
        ok=1
        small_files=()
        while IFS= read -r path; do
            [[ -z "$path" ]] && continue
            case "$path" in
                docs/*) ;;
                tools/build-mac-demo.sh)
                    bad="$(git -C "$project" diff -U0 "$tested" -- "$path" | grep -E '^[-+][^-+]' | grep -v -E 'CFBundle(Short)?Version' || true)"
                    if [[ -n "$bad" ]]; then
                        [[ "${SPARK_SMALL_CHANGE:-}" = 1 ]] && small_files+=("$path") || ok=0
                    fi ;;
                *)
                    if [[ "${SPARK_SMALL_CHANGE:-}" = 1 ]]; then small_files+=("$path"); else ok=0; fi ;;
            esac
        done < <(git -C "$project" diff --name-only "$tested")
        if [[ "${SPARK_SMALL_CHANGE:-}" = 1 && ${#small_files[@]} -gt 0 ]]; then
            # 小改动模式的安全门：只看产品代码。测试文件、tools/ 和 docs/ 不算。
            # 文件名命中只提醒；产品代码改动行里出现删除、写入、同步的，拒绝。
            product=()
            for f in "${small_files[@]}"; do
                case "$f" in
                    tools/*|*/Tests/*|*/test/*|*Tests.swift|*Test.kt) ;;
                    *) product+=("$f") ;;
                esac
            done
            warn="$(printf '%s\n' "${product[@]+"${product[@]}"}" | grep -i -E 'sync|library|store|storage|trash|delete|remov|save|persist|migrat|cleanup|vault|ledger|backup|同步|删除|资料' || true)"
            if [[ -n "$warn" ]]; then
                echo "提醒：这些产品代码文件名含资料相关字样，请确认改动只涉及识别或显示：" >&2
                printf '  %s\n' $warn >&2
            fi
            risky_lines=""
            if [[ ${#product[@]} -gt 0 ]]; then
                risky_lines="$(git -C "$project" diff -U0 "$tested" -- "${product[@]}" | grep -E '^[-+][^-+]' | grep -E 'removeItem|trashItem|unlink|rmdir|delete|Delete|moveItem|renamex?_np|rename\(|atomically|write\(|sync|Sync|删除|废纸篓|保存' || true)"
            fi
            if [[ -n "$risky_lines" ]]; then
                echo "小改动的产品代码里有删除、写入或同步，不能用 SPARK_SMALL_CHANGE，请先告诉协调会话：" >&2
                printf '%s\n' "$risky_lines" >&2
                ok=0
            fi
        fi
        if [[ "$ok" = 1 ]]; then
            skip_tests=1
            if [[ ${#small_files[@]} -gt 0 ]]; then
                printf '沿用 %s 的测试结果：小改动模式，没有跑整套测试，只跑了相关测试。改动的代码文件：\n' "$tested"
                printf '  %s\n' "${small_files[@]}"
            else
                printf '沿用 %s 的测试结果：之后只改了文档和构建号，跳过整套测试与窗口布局检查（布局检查依赖测试生成的样例）。\n' "$tested"
            fi
        else
            echo "$tested 之后的改动不符合跳过条件，照旧跑整套测试。" >&2
        fi
    fi
fi
if [[ "$skip_tests" = 0 ]]; then
    SPARK_SNAPSHOT_DIR="$snapshots" swift test --package-path "$package" --scratch-path "$scratch"
    python3 "$project/tools/check-mac-layout.py" "$snapshots"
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
    plutil -replace CFBundleVersion -string 69 "$app/Contents/Info.plist"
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
