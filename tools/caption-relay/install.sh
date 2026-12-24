#!/bin/bash
# 在一台常开的 Mac 上安装 Spark 字幕代取程序。不需要管理员密码。
# 安装或更新：bash install.sh    移除：bash install.sh --remove
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
app="$HOME/Library/Application Support/Spark Caption Relay"
label=dev.spark.caption-relay
plist="$HOME/Library/LaunchAgents/$label.plist"
log="$HOME/Library/Logs/Spark Caption Relay.log"

[[ "$(uname)" == Darwin ]] || { echo '这个程序只能装在 Mac 上。' >&2; exit 1; }
stop() { launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true; }

if [[ "${1:-}" == --remove ]]; then
    stop
    rm -f "$plist"
    rm -rf "$app"
    echo '已移除。请到 Spark 网页「我的 → 代取字幕的电脑」撤销它的密钥。'
    exit 0
fi

if ! /usr/bin/python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
    echo '需要 macOS 的命令行工具。请先运行 xcode-select --install，装好后再试。' >&2
    exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
get() { curl -fsSL --proto '=https' --retry 3 -o "$2" "$1"; }

echo '正在下载 yt-dlp 和 deno…'
releases=https://github.com/yt-dlp/yt-dlp/releases/latest/download
get "$releases/yt-dlp_macos" "$work/yt-dlp_macos"
get "$releases/SHA2-256SUMS" "$work/sums"
(cd "$work" && grep ' yt-dlp_macos$' sums | shasum -a 256 -c - >/dev/null) || { echo 'yt-dlp 的校验值不符，没有安装。' >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] && arch=aarch64 || arch=x86_64
deno="deno-$arch-apple-darwin.zip"
get "https://github.com/denoland/deno/releases/latest/download/$deno" "$work/$deno"
get "https://github.com/denoland/deno/releases/latest/download/$deno.sha256sum" "$work/deno.sum"
(cd "$work" && shasum -a 256 -c deno.sum >/dev/null) || { echo 'deno 的校验值不符，没有安装。' >&2; exit 1; }
unzip -q "$work/$deno" -d "$work/deno"

address= key=
if [[ -f "$app/settings.json" ]]; then
    read -r -p '沿用已保存的地址和密钥吗？[Y/n] ' keep
    [[ "$keep" == [nN]* ]] || cp "$app/settings.json" "$work/settings.json"
fi
if [[ ! -f "$work/settings.json" ]]; then
    echo '请先在 Spark 网页「我的 → 代取字幕的电脑」添加一台电脑，得到密钥。'
    read -r -p 'Spark Cloud 的网址，以 https:// 开头：' address
    read -r -s -p '密钥（输入时不显示）：' key
    echo
    # 密钥经环境变量传入，不出现在进程参数里。
    (umask 077; ADDRESS="$address" KEY="$key" /usr/bin/python3 -c '
import json, os
print(json.dumps(dict(address=os.environ["ADDRESS"].strip(), key=os.environ["KEY"].strip())))' > "$work/settings.json")
fi

fresh="$work/app"
mkdir -p "$fresh/bin"
cp -R "$here/packages" "$fresh/packages"
cp "$here/relay.py" "$fresh/relay.py"
install -m 755 "$work/yt-dlp_macos" "$fresh/bin/yt-dlp"
install -m 755 "$work/deno/deno" "$fresh/bin/deno"
install -m 600 "$work/settings.json" "$fresh/settings.json"

# 先用新的设置试连。连不上时，原来装好的程序不受影响。
echo '正在连接 Spark Cloud…'
/usr/bin/python3 "$fresh/relay.py" check

stop
rm -rf "$app"
mkdir -p "$(dirname "$app")" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
mv "$fresh" "$app"
chmod 700 "$app"

LABEL="$label" APP="$app" LOG="$log" PLIST="$plist" /usr/bin/python3 -c '
import os, plistlib
with open(os.environ["PLIST"], "wb") as out:
    plistlib.dump(dict(Label=os.environ["LABEL"], ProgramArguments=["/usr/bin/python3", os.environ["APP"] + "/relay.py"],
                       RunAtLoad=True, KeepAlive=dict(SuccessfulExit=False), ThrottleInterval=60, ProcessType="Background",
                       StandardOutPath=os.environ["LOG"], StandardErrorPath=os.environ["LOG"]), out)'
# 刚停下的程序要过一会儿才完全退出。
for _ in 1 2 3 4 5; do
    launchctl bootstrap "gui/$(id -u)" "$plist" 2>/dev/null && started=1 && break
    sleep 2
done
[[ -n "${started:-}" ]] || { echo "没有启动成功。重新登录这台 Mac 后会再试。" >&2; exit 1; }
echo "已安装并启动，登录这台 Mac 后会自动运行。日志：$log"
