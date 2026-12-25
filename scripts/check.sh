#!/usr/bin/env bash
# 本地与 CI 共用的检查入口。
set -euo pipefail
cd "$(dirname "$0")/.."
plutil -lint -s App/Info.plist App/Shaodai.entitlements App/Finder-Info.plist App/Finder.entitlements
grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' VERSION || { echo "VERSION 不是 x.y.z" >&2; exit 1; }
# macOS 自带的 bash 3.2 在 UTF-8 终端里，会把紧跟着的全角标点也当成变量名的一部分。
perl -ne 'if (/\$[A-Za-z_][A-Za-z0-9_]*[^\x00-\x7f]/) { print "$ARGV:$.: $_"; $bad = 1 } close ARGV if eof; END { $? = 1 if $bad }' scripts/*.sh || { echo "变量后面紧跟中文时要写成 \${变量}" >&2; exit 1; }
python3 -I scripts/check_site.py
swift build
swift test
