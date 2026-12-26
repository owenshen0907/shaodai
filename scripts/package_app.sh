#!/usr/bin/env bash
# 打出 dist/捎带.app。CODESIGN_IDENTITY 为空时用临时签名：能跑，但每次重装都要重新授权。
# 填自己的签名身份就不用重复授权，例如 CODESIGN_IDENTITY="Apple Development: …"。
set -euo pipefail
cd "$(dirname "$0")/.."
IDENTITY="${CODESIGN_IDENTITY:--}"
VERSION="$(tr -d '[:space:]' < VERSION)"
# 公开仓库之前有 9 个提交没带过来，加上它，构建号才会一直往上走。
BUILD=$(( $(git rev-list --count HEAD 2>/dev/null || echo 0) + 9 ))
APP="dist/捎带.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Shaodai" "$APP/Contents/MacOS/Shaodai"
# 命令行 shaodai。不能放进 MacOS：磁盘不分大小写，会和 Shaodai 撞名。
mkdir -p "$APP/Contents/Helpers"
cp "$BIN/ShaodaiCLI" "$APP/Contents/Helpers/shaodai"
# 样例数据只能调试版认。正式包要是也认，别的程序就能绕过用户的开关和名单。
if LC_ALL=C grep -aq -e SHAODAI_SAMPLE -e "又在备忘录里复制了一次" "$APP/Contents/Helpers/shaodai"; then echo "命令行里混进了调试开关" >&2; exit 1; fi
cp App/AppIcon.icns "$APP/Contents/Resources/"
cp -R App/Art App/Templates "$APP/Contents/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
cp App/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
# 访达右键菜单的扩展。
FINDER="$APP/Contents/PlugIns/ShaodaiFinder.appex"
mkdir -p "$FINDER/Contents/MacOS"
cp "$BIN/ShaodaiFinder" "$FINDER/Contents/MacOS/ShaodaiFinder"
cp App/Finder-Info.plist "$FINDER/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$FINDER/Contents/Info.plist"
# 强化运行时默认挡住日历、提醒事项和自动化，要在这里声明才会弹授权。
OPTIONS=(--force --sign "$IDENTITY")
[[ "$IDENTITY" == "-" ]] || OPTIONS+=(--options runtime --timestamp)
# 从里往外签：外层的签名里记着里面两个的签名。命令行不需要任何授权，所以不带授权文件。
codesign "${OPTIONS[@]}" --identifier com.owen.shaodai.cli "$APP/Contents/Helpers/shaodai"
codesign "${OPTIONS[@]}" --entitlements App/Finder.entitlements "$FINDER"
codesign "${OPTIONS[@]}" --entitlements App/Shaodai.entitlements "$APP"
codesign --verify --strict --deep "$APP"

if [[ "${NOTARIZE:-0}" == 1 ]]; then
  ZIP="$(mktemp -d)/shaodai.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER" --wait
  xcrun stapler staple "$APP"
fi
echo "$APP $VERSION ($BUILD)"
