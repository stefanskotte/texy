#!/bin/bash
# Usage: scripts/measure-startup.sh [runs=10]
# Builds Release (ad-hoc signed) into build/measure and reports startup_ms per run + median.
# The first run is discarded as cold.
set -euo pipefail
cd "$(dirname "$0")/.."
runs="${1:-10}"
xcodegen generate --quiet
xcodebuild build -project Texy.xcodeproj -scheme Texy -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build/measure -quiet \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" OTHER_CODE_SIGN_FLAGS="" \
  CODE_SIGN_ENTITLEMENTS=Texy/Texy.entitlements
bin="build/measure/Build/Products/Release/Texy.app/Contents/MacOS/Texy"
"$bin" --measure-startup >/dev/null || true   # cold run, discarded
results=()
for i in $(seq 1 "$runs"); do
  out=$("$bin" --measure-startup | grep '^startup_ms=')
  ms=${out#startup_ms=}
  echo "run $i: ${ms} ms"
  results+=("$ms")
done
median=$(printf '%s\n' "${results[@]}" | sort -n | awk '{a[NR]=$1} END {print (NR%2)?a[(NR+1)/2]:int((a[NR/2]+a[NR/2+1])/2)}')
echo "median startup_ms=$median"
