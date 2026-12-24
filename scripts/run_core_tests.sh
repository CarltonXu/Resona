#!/bin/bash
# Run Resona's standalone core characterization tests.
#
# These cover pure Foundation logic only (transcript commit cursor,
# session lifecycle rules, update/setup version/checksum logic,
# library search/grouping/markdown, recording-store legacy compat,
# presentation geometry/scroll/pet physics+behaviour,
# session state-machine/device-change decisions, imported kind)
# and deliberately avoid a SwiftPM test target:
# the app executable target carries linker unsafeFlags (embedded
# Info.plist), which makes a test bundle an unnecessary build risk.
# Requires a Swift toolchain (macOS Command Line Tools or Xcode).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)/resona-core-tests"
trap 'rm -rf "$(dirname "$OUT")"' EXIT

swiftc -Onone \
  "$ROOT/Sources/Resona/Models.swift" \
  "$ROOT/Sources/Resona/L10n.swift" \
  "$ROOT/Sources/Resona/TranscriptHelper.swift" \
  "$ROOT/Sources/Resona/SessionLifecycle.swift" \
  "$ROOT/Sources/Resona/SessionCore.swift" \
  "$ROOT/Sources/Resona/UpdateCore.swift" \
  "$ROOT/Sources/Resona/SetupCore.swift" \
  "$ROOT/Sources/Resona/LibraryCore.swift" \
  "$ROOT/Sources/Resona/IntelligenceCore.swift" \
  "$ROOT/Sources/Resona/PresentationCore.swift" \
  "$ROOT/Sources/Resona/PerceptionCore.swift" \
  "$ROOT/Sources/Resona/VoiceCore.swift" \
  "$ROOT/Sources/Resona/RecordingStore.swift" \
  "$ROOT/Tests/CoreTests/main.swift" \
  -o "$OUT"

"$OUT"
