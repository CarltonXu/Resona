#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

sources=()
while IFS= read -r source; do
    sources+=("$source")
done < <(sed -n 's|.*"\$ROOT/\(Sources/[^" ]*\.swift\)".*|\1|p' scripts/run_core_tests.sh)

xcrun swiftc -Onone -parse-as-library "${sources[@]}" \
    Sources/Resona/Session/PlaybackController.swift \
    Tests/PlaybackTests/main.swift \
    -o "$WORK/playback-tests"
"$WORK/playback-tests" "$WORK"
