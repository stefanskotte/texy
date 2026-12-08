#!/bin/bash
# Usage: scripts/test.sh [Suite/test()]
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate --quiet
args=(test -project Texy.xcodeproj -scheme Texy -destination 'platform=macOS' -quiet)
if [ $# -gt 0 ]; then args+=("-only-testing:TexyCoreTests/$1"); fi
xcodebuild "${args[@]}"
