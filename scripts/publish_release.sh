#!/usr/bin/env bash
# 把 dist/ 里做好的安装包和更新说明放到更新地址上。默认只检查、不上传；确认要发布时加 --publish。
# 顺序固定：先传安装包，从公网读回来对过，再换 latest.json。中途失败时，老用户看到的还是上一版。
# 断在半路就原样重跑：线上的安装包和本机的一样，就接着往下做。
# 发布过的版本不覆盖；发错了就出一个更高的版本，应用不会往回降。
set -euo pipefail
cd "$(dirname "$0")/.."
PUBLISH=0; [[ "${1:-}" == "--publish" ]] && PUBLISH=1
APP="dist/捎带.app"; MANIFEST="dist/latest.json"
FEED="$(/usr/libexec/PlistBuddy -c "Print :ShaodaiUpdateFeed" "$APP/Contents/Info.plist")"
BASE="${FEED%/latest.json}"
# https://<桶>.<地域>.aliyuncs.com/<目录>
HOST="$(sed -E 's#https://([^/]+)/.*#\1#' <<< "$FEED")"; BUCKET="${HOST%%.*}"; ENDPOINT="${HOST#*.}"; FOLDER="${BASE#https://"$HOST"/}"
field() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "${2:-$MANIFEST}" "$1"; }
DMG="dist/$(field file)"; VERSION="$(field version)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
FAILED=0
check() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then echo "通过	$name"; else echo "没通过	$name"; FAILED=1; fi; }
newer() { python3 -I -c 'import sys; v=lambda t: [int(x) for x in t.split(".")]; sys.exit(0 if v(sys.argv[1]) > v(sys.argv[2]) else 1)' "$1" "$2"; }

check "代码都已提交" test -z "$(git status --porcelain)"
check "版本和 VERSION 一致" test "$VERSION" = "$(tr -d '[:space:]' < VERSION)"
check "安装包和更新说明对得上" test "$(shasum -a 256 "$DMG" | cut -d' ' -f1)" = "$(field sha256)"
check "应用已公证" xcrun stapler validate "$APP"
check "安装包已公证" xcrun stapler validate "$DMG"
check "系统允许打开安装包" spctl --assess --type open --context context:primary-signature "$DMG"
# status <最多几秒> <存到哪> <网址>。没收完也算没连上：断在半路时服务器说的仍是 200。
status() { local code; if code="$(curl -s -m "$1" -o "$2" -w '%{http_code}' "$3")"; then echo "$code"; else echo "curl 出错 $?"; fi; }
ONLINE=0; UPLOADED=0
STATUS="$(status 20 "$WORK/live.json" "$FEED")"
case "$STATUS" in
  200)
    if cmp -s "$WORK/live.json" "$MANIFEST"; then ONLINE=1; echo "通过	线上的更新说明已经是这一版"
    else LIVE="$(field version "$WORK/live.json")"; check "比线上的 $LIVE 新" newer "$VERSION" "$LIVE"; fi ;;
  403|404) echo "通过	线上还没有发布过" ;;
  *) echo "没通过	更新地址连不上（${STATUS}）"; FAILED=1 ;;
esac
STATUS="$(status 120 "$WORK/live.dmg" "$BASE/$(basename "$DMG")")"
case "$STATUS" in
  200) if cmp -s "$WORK/live.dmg" "$DMG"; then UPLOADED=1; echo "通过	安装包已经在线上，和本机的一样"; else echo "没通过	线上已经有同名的安装包，内容不一样"; FAILED=1; fi ;;
  403|404) echo "通过	这个安装包没有发布过" ;;
  *) echo "没通过	看不了这个安装包有没有发布过（${STATUS}）"; FAILED=1 ;;
esac
[[ $FAILED == 0 ]] || { echo "有没通过的，不能发布"; exit 1; }
[[ $ONLINE$UPLOADED != 11 ]] || { echo "${VERSION} 已经在线上了，不用再发：$FEED"; exit 0; }
[[ $PUBLISH == 1 ]] || { echo "检查都过了。确认发布 $VERSION 到 $BASE 时加 --publish"; exit 0; }

put() { aliyun --profile "${ALIYUN_PROFILE:-site}" oss cp "$1" "oss://$BUCKET/$FOLDER/$(basename "$1")" --endpoint "$ENDPOINT" --acl public-read --meta "$2" "${@:3}"; }
[[ $UPLOADED == 1 ]] || put "$DMG" "Cache-Control:public, max-age=31536000, immutable"
curl -fsS -m 120 -o "$WORK/back.dmg" "$BASE/$(basename "$DMG")"
cmp "$WORK/back.dmg" "$DMG" || { echo "公网读回来的安装包不一样，没有换更新说明" >&2; exit 1; }
put "$MANIFEST" "Cache-Control:no-cache#Content-Type:application/json" -f
curl -fsS -m 20 -o "$WORK/back.json" "$FEED"
cmp "$WORK/back.json" "$MANIFEST" || { echo "公网读回来的更新说明不一样" >&2; exit 1; }
echo "已发布 ${VERSION}：$FEED"
