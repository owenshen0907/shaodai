#!/usr/bin/env bash
# 应用和安装包一起出，要有 Developer ID。正式发布时带公证：
#   NOTARIZE=1 CODESIGN_IDENTITY="Developer ID Application: …" scripts/package_release.sh
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/package_app.sh
rm -f dist/Shunshou-*.dmg dist/latest.json
scripts/make_release.sh
