#!/usr/bin/env bash
# 打出 dist/顺手.app。CODESIGN_IDENTITY 为空时用临时签名：能跑，但每次重装都要重新授权。
# 填自己的签名身份就不用重复授权，例如 CODESIGN_IDENTITY="Apple Development: …"。
set -euo pipefail
cd "$(dirname "$0")/.."
IDENTITY="${CODESIGN_IDENTITY:--}"
VERSION="$(tr -d '[:space:]' < VERSION)"
# 公开仓库之前有 9 个提交没带过来，加上它，构建号才会一直往上走。
BUILD=$(( $(git rev-list --count HEAD 2>/dev/null || echo 0) + 9 ))
APP="dist/顺手.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Shunshou" "$APP/Contents/MacOS/Shunshou"
cp App/AppIcon.icns "$APP/Contents/Resources/"
cp -R App/Art App/Templates "$APP/Contents/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
cp App/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
# 访达右键菜单的扩展。
FINDER="$APP/Contents/PlugIns/ShunshouFinder.appex"
mkdir -p "$FINDER/Contents/MacOS"
cp "$BIN/ShunshouFinder" "$FINDER/Contents/MacOS/ShunshouFinder"
cp App/Finder-Info.plist "$FINDER/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" "$FINDER/Contents/Info.plist"
# 强化运行时默认挡住日历、提醒事项和自动化，要在这里声明才会弹授权。
OPTIONS=(--force --sign "$IDENTITY")
[[ "$IDENTITY" == "-" ]] || OPTIONS+=(--options runtime --timestamp)
# 从里往外签：外层的签名里记着扩展的签名。
codesign "${OPTIONS[@]}" --entitlements App/Finder.entitlements "$FINDER"
codesign "${OPTIONS[@]}" --entitlements App/Shunshou.entitlements "$APP"
codesign --verify --strict --deep "$APP"

if [[ "${NOTARIZE:-0}" == 1 ]]; then
  ZIP="$(mktemp -d)/shunshou.zip"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER" --wait
  xcrun stapler staple "$APP"
fi
echo "$APP $VERSION ($BUILD)"
