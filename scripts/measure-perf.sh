#!/bin/bash
# Usage: scripts/measure-perf.sh <scenario> [runs=1]
#
# Runs one PerfHarness scenario (Texy/Perf/PerfHarness.swift) `runs` times and prints its
# `perf key=value` lines, prefixed with the run number. Scenarios (paths are file paths):
#   restore | open:<path> | type:<path>:<count> | scroll:<path> | refuse:<path> | idle:<seconds>[:<png>]
#   multitype:<path>:<cursors|spread|spreadtop>:<count> | multicheck
# Builds Release, ad-hoc signed like measure-startup.sh, with the TEXY_PERF compilation condition
# (the harness exists only in this build) into build/perf-app. Set PERF_NO_BUILD=1 to reuse it.
# TEXY_SUPPORT_DIR defaults to a fresh empty temp folder per run (never the real support folder);
# set it to a seeded folder for `restore`. The build's binary path is printed for xctrace runs.
set -euo pipefail
cd "$(dirname "$0")/.."
scenario="${1:?scenario}"; runs="${2:-1}"
if [ "${PERF_NO_BUILD:-0}" != 1 ]; then
  xcodegen generate --quiet
  xcodebuild build -project Texy.xcodeproj -scheme Texy -configuration Release \
    -destination 'platform=macOS' -derivedDataPath build/perf-app -quiet \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" OTHER_CODE_SIGN_FLAGS="" \
    CODE_SIGN_ENTITLEMENTS=Texy/Texy.entitlements ENABLE_HARDENED_RUNTIME=NO \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS=TEXY_PERF
fi
bin="$PWD/build/perf-app/Build/Products/Release/Texy.app/Contents/MacOS/Texy"
echo "binary: $bin"
echo "load: $(sysctl -n vm.loadavg)"
for i in $(seq 1 "$runs"); do
  support="${TEXY_SUPPORT_DIR:-}"
  scratch=""
  if [ -z "$support" ]; then scratch=$(mktemp -d -t texy-perf); support="$scratch"; fi
  TEXY_SUPPORT_DIR="$support" TEXY_PERF="$scenario" "$bin" -ApplePersistenceIgnoreState YES | sed "s/^/run $i: /"
  [ -n "$scratch" ] && rm -rf "$scratch"
done
