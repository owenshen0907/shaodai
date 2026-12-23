#!/usr/bin/env bash
# 把已经签好名的应用做成可以发布的两个文件：
#   Shunshou-<版本>-<构建号>.dmg   安装包，新用户直接打开，老用户在线升级也用它
#   latest.json                    更新说明，应用每天看一次
# 用法：scripts/make_release.sh [应用] [输出目录]。NOTARIZE=1 时连安装包一起公证。
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-dist/顺手.app}"
OUT="${2:-dist}"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION="$(plist CFBundleShortVersionString)"
BUILD="$(plist CFBundleVersion)"
NOTES="docs/releases/${NOTES_VERSION:-$VERSION}.md"
[[ -f "$NOTES" ]] || { echo "缺少更新说明 $NOTES" >&2; exit 1; }

codesign --verify --strict "$APP"
# 用应用自己的签名身份签安装包。应用升级时会先验这个签名，再打开安装包。
IDENTITY="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p' | head -1)"
[[ -n "$IDENTITY" ]] || { echo "应用不是用 Developer ID 签的，不能做安装包" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/image" "$OUT"
ditto "$APP" "$WORK/image/顺手.app"
ln -s /Applications "$WORK/image/应用程序"
FILE="Shunshou-$VERSION-$BUILD.dmg"
hdiutil create -quiet -volname "顺手 $VERSION" -srcfolder "$WORK/image" -fs HFS+ -format ULFO -ov "$WORK/$FILE"
codesign --force --sign "$IDENTITY" --identifier "$(plist CFBundleIdentifier).dmg" "--timestamp${TIMESTAMP:+=$TIMESTAMP}" "$WORK/$FILE"
if [[ "${NOTARIZE:-0}" == 1 ]]; then
  xcrun notarytool submit "$WORK/$FILE" --key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER" --wait
  xcrun stapler staple "$WORK/$FILE"
fi
mv -f "$WORK/$FILE" "$OUT/$FILE"

python3 -I - "$OUT/$FILE" "$NOTES" "$VERSION" "$BUILD" "$(plist LSMinimumSystemVersion)" "$OUT/latest.json" <<'PY'
import hashlib, json, os, sys
image, notes, version, build, system, target = sys.argv[1:]
lines = [line[2:].strip() for line in open(notes, encoding="utf8") if line.startswith("- ")]
if not lines: sys.exit("更新说明里没有以「- 」开头的条目")
manifest = {"version": version, "build": int(build), "minimumSystem": system, "file": os.path.basename(image),
            "sha256": hashlib.sha256(open(image, "rb").read()).hexdigest(), "bytes": os.path.getsize(image), "notes": lines[:8]}
json.dump(manifest, open(target, "w", encoding="utf8"), ensure_ascii=False, indent=2)
PY
echo "$OUT/$FILE"
