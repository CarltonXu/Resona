#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sources=()
while IFS= read -r source; do
    sources+=("$source")
done < <(sed -n 's|.*"\$ROOT/\(Sources/[^" ]*\.swift\)".*|\1|p' scripts/run_core_tests.sh)

xcrun swiftc -Onone -parse-as-library "${sources[@]}" \
    Tests/SpeakerReplay/ReplayEnrollment.swift \
    Tests/SpeakerReplay/EnrollmentTests.swift \
    -o "$tmp/check"
"$tmp/check" "$tmp"
