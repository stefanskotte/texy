#!/bin/bash
# Usage: scripts/trace-perf.sh <template> <scenario> <output.trace> [seconds=30]
#
# Records an Instruments trace (`xctrace record --attach`) of one PerfHarness scenario run by the
# build from scripts/measure-perf.sh (run that first). `xctrace --launch` is not used: it starts the
# app through LaunchServices, which may pick another registered Texy.app (e.g. a Debug build).
# The app starts with TEXY_PERF_DELAY=3 so the recording is running before the scenario begins.
set -euo pipefail
cd "$(dirname "$0")/.."
template="$1"; scenario="$2"; out="$3"; seconds="${4:-30}"
bin="$PWD/build/perf-app/Build/Products/Release/Texy.app/Contents/MacOS/Texy"
support=$(mktemp -d -t texy-perf)
log=$(mktemp -t texy-perf-log)
trap 'rm -rf "$support" "$log"' EXIT
echo "load: $(sysctl -n vm.loadavg)"
TEXY_SUPPORT_DIR="${TEXY_SUPPORT_DIR:-$support}" TEXY_PERF="$scenario" TEXY_PERF_DELAY=3 "$bin" -ApplePersistenceIgnoreState YES > "$log" &
pid=$!
sleep 1
rm -rf "$out"
xcrun xctrace record --template "$template" --attach "$pid" --time-limit "${seconds}s" --output "$out" >/dev/null 2>&1 || true
wait "$pid" 2>/dev/null || true
cat "$log"
echo "trace: $out"
