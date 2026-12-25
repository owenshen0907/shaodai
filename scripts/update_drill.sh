#!/usr/bin/env bash
# 在线升级演练：用 dist/捎带.app 做出旧版和新版，在本机起一个更新源，真的升级一次，再试几种坏情况。
# 不碰「应用程序」里的捎带，不碰历史和设置，不连外网。
set -euo pipefail
cd "$(dirname "$0")/.."
SOURCE="dist/捎带.app"
WORK="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/shaodai-drill.XXXXXX")" && pwd -P)"  # 要真实路径，不然收尾时停不掉卡住的程序
PORT=$((20000 + RANDOM % 20000))
IDENTITY="$(codesign -dvv "$SOURCE" 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p' | head -1)"
[[ -n "$IDENTITY" ]] || { echo "先用 Developer ID 打包" >&2; exit 1; }
NOTES_VERSION="$(tr -d '[:space:]' < VERSION)"
export NOTES_VERSION TIMESTAMP=none NOTARIZE=0
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
python3 -I - "$PORT" "$WORK" >/dev/null 2>&1 <<'PY' & SERVER=$!
import functools, http.server, os, sys
class Handler(http.server.SimpleHTTPRequestHandler):
    def copyfile(self, source, target):
        path = self.translate_path(self.path)
        if "下到一半断开" not in path or not path.endswith(".dmg"): return super().copyfile(source, target)
        target.write(source.read(os.fstat(source.fileno()).st_size // 2))  # 大小照实说，只发一半
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), functools.partial(Handler, directory=sys.argv[2])).serve_forever()
PY
cleanup() {
  { kill "$SERVER" && wait "$SERVER"; } 2>/dev/null || true
  pkill -f "$WORK/.*/Contents/MacOS/Shaodai" 2>/dev/null || true
  find "$WORK" -name '*.app' -maxdepth 4 -prune -exec "$LSREGISTER" -u {} \; 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

# make <路径> <版本> <更新源子目录> <签名身份>
make() {
  mkdir -p "$(dirname "$1")"
  ditto "$SOURCE" "$1"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $2" -c "Set :ShaodaiUpdateFeed http://127.0.0.1:$PORT/$3/latest.json" \
    -c "Add :NSAppTransportSecurity dict" -c "Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true" "$1/Contents/Info.plist"
  codesign --force --sign "$4" --options runtime --timestamp=none --entitlements App/Shaodai.entitlements "$1" 2>/dev/null
}
edit() { python3 -I -c 'import json,sys; p=sys.argv[1]; m=json.load(open(p)); exec(sys.argv[2]); json.dump(m,open(p,"w"))' "$1" "$2"; }
rehash='import hashlib,os; d=os.path.join(os.path.dirname(p),m["file"]); b=open(d,"rb").read(); m["sha256"]=hashlib.sha256(b).hexdigest(); m["bytes"]=len(b)'
installed() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$WORK/$1/app/捎带.app/Contents/Info.plist"; }

# scene <名字> <应当看到> <升级后应当是哪一版>
scene() {
  local name="$1" expected="$2" version="$3" done_file="$WORK/$1/done.txt" output
  # 要像用户那样用 open 打开。从终端直接运行会借用终端的权限，读安装包被系统拒绝时就发现不了。
  perl -e 'alarm 50; exec @ARGV' open -n -W "$WORK/$name/app/捎带.app" --stdout "$WORK/$name/out.txt" --args --update-drill "$done_file" 2>/dev/null || true
  output="$(cat "$WORK/$name/out.txt" 2>/dev/null || true)"
  if [[ "$version" == 99.0.0 ]]; then for _ in $(seq 1 75); do [[ -s "$done_file" ]] && break; sleep 0.2; done; output+=" 重新打开后是 $(cat "$done_file" 2>/dev/null || true)"; fi
  if [[ "$output" == *"$expected"* && "$output" != *没有删掉* && "$(installed "$name")" == "$version" ]] && codesign --verify --strict "$WORK/$name/app/捎带.app"; then echo "通过	$name"
  else echo "没通过	${name}：$(tr '\n' ' ' <<< "$output")，现在是 $(installed "$name")"; return 1; fi
}

make "$WORK/new/捎带.app" 99.0.0 none "$IDENTITY"
make "$WORK/fake/捎带.app" 99.0.0 none -
scripts/make_release.sh "$WORK/new/捎带.app" "$WORK/good" >/dev/null
DMG="$(basename "$WORK"/good/*.dmg)"
for name in 正常升级 下载损坏 下到一半断开 安装包换了签名 里面的应用换了签名 版本对不上 没有更新的版本 还没发布过; do make "$WORK/$name/app/捎带.app" 1.0.0 "$name" "$IDENTITY" & done; wait $(jobs -p | grep -v "^$SERVER$")
for name in 正常升级 下载损坏 下到一半断开 安装包换了签名 版本对不上 没有更新的版本; do cp "$WORK/good/$DMG" "$WORK/good/latest.json" "$WORK/$name/"; done
printf 'x' | dd of="$WORK/下载损坏/$DMG" bs=1 seek=200000 conv=notrunc 2>/dev/null
codesign --force --sign - "$WORK/安装包换了签名/$DMG" 2>/dev/null; edit "$WORK/安装包换了签名/latest.json" "$rehash"
mkdir "$WORK/image"; ditto "$WORK/fake/捎带.app" "$WORK/image/捎带.app"
hdiutil create -quiet -srcfolder "$WORK/image" -fs HFS+ -format ULFO "$WORK/里面的应用换了签名/$DMG"
codesign --force --sign "$IDENTITY" --timestamp=none "$WORK/里面的应用换了签名/$DMG" 2>/dev/null
cp "$WORK/good/latest.json" "$WORK/里面的应用换了签名/"; edit "$WORK/里面的应用换了签名/latest.json" "$rehash"
edit "$WORK/版本对不上/latest.json" 'm["version"]="99.0.1"'
edit "$WORK/没有更新的版本/latest.json" 'm["version"]="0.9.0"'

FAILED=0; PIDS=()
scene 正常升级 "重新打开后是 99.0.0" 99.0.0 & PIDS+=($!)
scene 下载损坏 "没有下载完整" 1.0.0 & PIDS+=($!)
scene 下到一半断开 "没有连上更新地址" 1.0.0 & PIDS+=($!)
scene 安装包换了签名 "不是同一个开发者" 1.0.0 & PIDS+=($!)
scene 里面的应用换了签名 "不是同一个开发者" 1.0.0 & PIDS+=($!)
scene 版本对不上 "版本和说明对不上" 1.0.0 & PIDS+=($!)
scene 没有更新的版本 "停下：current" 1.0.0 & PIDS+=($!)
scene 还没发布过 "还没有发布过版本" 1.0.0 & PIDS+=($!)
for pid in "${PIDS[@]}"; do wait "$pid" || FAILED=1; done
# 正式包不认演练开关，套个假的应用文件夹来启动也不认。同样的套法指到演练副本要能写出文件，不然只说明程序没跑起来。
shell() {
  mkdir -p "$WORK/$1/捎带.app/Contents/MacOS"; cp "$WORK/new/捎带.app/Contents/Info.plist" "$WORK/$1/捎带.app/Contents/"
  ln -s "$2/Contents/MacOS/Shaodai" "$WORK/$1/捎带.app/Contents/MacOS/Shaodai"
}
ask() { perl -e 'alarm 20; exec @ARGV' "$1/Contents/MacOS/Shaodai" --update-drill-done "$WORK/$2.txt" 2>/dev/null || true; }
shell 套正式包 "$PWD/$SOURCE"; shell 套演练副本 "$WORK/new/捎带.app"
REFUSED="$(ask "$SOURCE" refused) $(ask "$WORK/套正式包/捎带.app" refused)"; ask "$WORK/套演练副本/捎带.app" control >/dev/null
if [[ -e "$WORK/refused.txt" ]]; then echo "没通过	正式包认了演练开关"; FAILED=1
elif [[ "$REFUSED" != *才能演练*才能演练* || ! -s "$WORK/control.txt" ]]; then echo "没通过	验演练开关时程序没跑起来：$REFUSED"; FAILED=1
else echo "通过	正式包不认演练开关"; fi
REFUSED="$(perl -e 'alarm 20; exec @ARGV' "$SOURCE/Contents/MacOS/Shaodai" --render-previews "$WORK/previews" capture 2>/dev/null || true)"
if [[ -e "$WORK/previews" || "$REFUSED" != *才能出图* ]]; then echo "没通过	正式包能出预览图，或者没跑起来：$REFUSED"; FAILED=1; else echo "通过	正式包不能出预览图"; fi
MOUNTED="$(hdiutil info)"
if [[ "$MOUNTED" == *shaodai-drill* || "$MOUNTED" == */com.owen.shaodai/update-* ]]; then echo "没通过	有安装包没有推出"; FAILED=1; fi
# `URLSession.download` 会留下没下完的，大小正好是安装包的一半。
HALF=$(( $(stat -f %z "$WORK/good/$DMG") / 2 ))
if [[ -n "$(find "$(getconf DARWIN_USER_TEMP_DIR)" -maxdepth 1 -type f -size "${HALF}c" -newer "$WORK/good/latest.json" 2>/dev/null)" ]]; then echo "没通过	没下完的安装包留在了系统临时目录"; FAILED=1; fi
exit $FAILED
