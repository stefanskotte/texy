#!/bin/bash
# Usage: scripts/measure-startup.sh [runs=10] [--launchservices]
#
# What is measured: startup_ms = time from the kernel's process start time (p_starttime, set at
# fork) until the window's content view has drawn and Core Animation has committed that frame.
# Default mode launches the binary by direct exec from this shell, so the figure includes the
# shell's fork/exec overhead (small, but not zero). With --launchservices each run goes through
# `open -W -n`, so LaunchServices' launch is included; the app appends startup_ms to the file
# named by TEXY_STARTUP_LOG, which this script reads.
# Builds Release (ad-hoc signed) into build/measure. The first run is discarded as cold. The hardened
# runtime is off in this build only: with it, library validation refuses to load the embedded
# Sparkle.framework into an ad-hoc signed app (neither has a Team ID). Release builds keep it.
# Set TEXY_SUPPORT_DIR to measure with a scratch session folder instead of the real one, e.g. an
# empty folder (no session) or one seeded with a session (its tabs load only after the first frame).
set -euo pipefail
cd "$(dirname "$0")/.."
runs=10; ls_mode=0
for a in "$@"; do
  case "$a" in
    --launchservices) ls_mode=1 ;;
    *) runs="$a" ;;
  esac
done
xcodegen generate --quiet
xcodebuild build -project Texy.xcodeproj -scheme Texy -configuration Release \
  -destination 'platform=macOS' -derivedDataPath build/measure -quiet \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" OTHER_CODE_SIGN_FLAGS="" \
  CODE_SIGN_ENTITLEMENTS=Texy/Texy.entitlements ENABLE_HARDENED_RUNTIME=NO
app="build/measure/Build/Products/Release/Texy.app"
bin="$app/Contents/MacOS/Texy"
log=$(mktemp -t texy-startup)
trap 'rm -f "$log"' EXIT

run_once() {
  if [ "$ls_mode" = 1 ]; then
    : > "$log"
    open -W -n --env TEXY_STARTUP_LOG="$log" ${TEXY_SUPPORT_DIR:+--env TEXY_SUPPORT_DIR="$TEXY_SUPPORT_DIR"} \
      "$app" --args --measure-startup -ApplePersistenceIgnoreState YES
    grep '^startup_ms=' "$log" | tail -1
  else
    "$bin" --measure-startup -ApplePersistenceIgnoreState YES | grep '^startup_ms='
  fi
}

run_once >/dev/null || true   # cold run, discarded
results=()
for i in $(seq 1 "$runs"); do
  out=$(run_once)
  ms=${out#startup_ms=}
  echo "run $i: ${ms} ms"
  results+=("$ms")
done
median=$(printf '%s\n' "${results[@]}" | sort -n | awk '{a[NR]=$1} END {print (NR%2)?a[(NR+1)/2]:int((a[NR/2]+a[NR/2+1])/2)}')
mode=direct-exec; [ "$ls_mode" = 1 ] && mode=launchservices
echo "median startup_ms=$median ($mode)"
