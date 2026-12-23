#!/usr/bin/env bash
# 本地与 CI 共用的检查入口。
set -euo pipefail
cd "$(dirname "$0")/.."
plutil -lint -s App/Info.plist App/Shunshou.entitlements App/Finder-Info.plist App/Finder.entitlements
grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' VERSION || { echo "VERSION 不是 x.y.z" >&2; exit 1; }
python3 -I scripts/check_site.py
swift build
swift test
