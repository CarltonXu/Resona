#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

xcrun swiftc -O -parse-as-library -target "$(uname -m)-apple-macosx14.4" \
    Sources/Resona/Session/{AudioFileCommit,AudioPipelineCore,RecordingAudioFiles}.swift \
    Tests/RecordingStability/*.swift \
    -o "$tmp/check"
"$tmp/check" "$tmp"
