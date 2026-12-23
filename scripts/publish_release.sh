#!/usr/bin/env bash
# 把 dist/ 里做好的安装包和更新说明放到更新地址上。默认只检查、不上传；确认要发布时加 --publish。
# 顺序固定：先传安装包，从公网读回来对过，再换 latest.json。中途失败时，老用户看到的还是上一版。
# 发布过的版本不覆盖；发错了就出一个更高的版本，应用不会往回降。
set -euo pipefail
cd "$(dirname "$0")/.."
PUBLISH=0; [[ "${1:-}" == "--publish" ]] && PUBLISH=1
APP="dist/顺手.app"; MANIFEST="dist/latest.json"
FEED="$(/usr/libexec/PlistBuddy -c "Print :ShunshouUpdateFeed" "$APP/Contents/Info.plist")"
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
STATUS="$(curl -s -m 20 -o "$WORK/live.json" -w '%{http_code}' "$FEED" || true)"
case "$STATUS" in
  200) LIVE="$(field version "$WORK/live.json")"; check "比线上的 $LIVE 新" newer "$VERSION" "$LIVE" ;;
  403|404) echo "通过	线上还没有发布过" ;;
  *) echo "没通过	更新地址连不上（$STATUS）"; FAILED=1 ;;
esac
check "这个安装包没有发布过" test "$(curl -s -m 20 -o /dev/null -w '%{http_code}' "$BASE/$(basename "$DMG")")" != 200
[[ $FAILED == 0 ]] || { echo "有没通过的，不能发布"; exit 1; }
[[ $PUBLISH == 1 ]] || { echo "检查都过了。确认发布 $VERSION 到 $BASE 时加 --publish"; exit 0; }

put() { aliyun --profile "${ALIYUN_PROFILE:-site}" oss cp "$1" "oss://$BUCKET/$FOLDER/$(basename "$1")" --endpoint "$ENDPOINT" --acl public-read --meta "$2" "${@:3}"; }
put "$DMG" "Cache-Control:public, max-age=31536000, immutable"
curl -fsS -m 120 -o "$WORK/back.dmg" "$BASE/$(basename "$DMG")"
cmp "$WORK/back.dmg" "$DMG" || { echo "公网读回来的安装包不一样，没有换更新说明" >&2; exit 1; }
put "$MANIFEST" "Cache-Control:no-cache#Content-Type:application/json" -f
curl -fsS -m 20 -o "$WORK/back.json" "$FEED"
cmp "$WORK/back.json" "$MANIFEST" || { echo "公网读回来的更新说明不一样" >&2; exit 1; }
echo "已发布 $VERSION：$FEED"
