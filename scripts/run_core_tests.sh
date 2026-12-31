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
  "$ROOT/Sources/Resona/Foundation/Models.swift" \
  "$ROOT/Sources/Resona/App/AppWorkflowCore.swift" \
  "$ROOT/Sources/Resona/Presentation/L10n.swift" \
  "$ROOT/Sources/Resona/ASR/TranscriptHelper.swift" \
  "$ROOT/Sources/Resona/ASR/FuzzyGlossaryCore.swift" \
  "$ROOT/Sources/Resona/ASR/VoiceprintCore.swift" \
  "$ROOT/Sources/Resona/ASR/SpeakerMergeSuggestionCore.swift" \
  "$ROOT/Sources/Resona/ASR/SpeakerTimelineCore.swift" \
  "$ROOT/Sources/Resona/Session/SessionLifecycle.swift" \
  "$ROOT/Sources/Resona/Session/SessionIntegrationCore.swift" \
  "$ROOT/Sources/Resona/Session/RecordingManifest.swift" \
  "$ROOT/Sources/Resona/Session/SessionCore.swift" \
  "$ROOT/Sources/Resona/Session/AudioPipelineCore.swift" \
  "$ROOT/Sources/Resona/Foundation/UpdateCore.swift" \
  "$ROOT/Sources/Resona/Foundation/SetupCore.swift" \
  "$ROOT/Sources/Resona/Foundation/LibraryCore.swift" \
  "$ROOT/Sources/Resona/Foundation/ExportFormatsCore.swift" \
  "$ROOT/Sources/Resona/Intelligence/IntelligenceCore.swift" \
  "$ROOT/Sources/Resona/Intelligence/TranscriptProofreadCore.swift" \
  "$ROOT/Sources/Resona/Intelligence/MinutesEnhancementCore.swift" \
  "$ROOT/Sources/Resona/Intelligence/LibraryQACore.swift" \
  "$ROOT/Sources/Resona/Intelligence/AgentCore.swift" \
  "$ROOT/Sources/Resona/Presentation/PresentationCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetPhysicsCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetGooCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetBehaviourCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetPanelCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetAttachCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetWardrobeCore.swift" \
  "$ROOT/Sources/Resona/Perception/PerceptionCore.swift" \
  "$ROOT/Sources/Resona/Perception/PerceptionCore+Text.swift" \
  "$ROOT/Sources/Resona/Perception/VideoWatchCore.swift" \
  "$ROOT/Sources/Resona/Perception/DesktopAgentCore.swift" \
  "$ROOT/Sources/Resona/Pet/VoiceCore.swift" \
  "$ROOT/Sources/Resona/Pet/VoiceCore+TTSPolicy.swift" \
  "$ROOT/Sources/Resona/Session/RecordingRepository.swift" \
  "$ROOT/Sources/Resona/Session/RecordingRecoveryService.swift" \
  "$ROOT/Sources/Resona/Session/RecordingStore.swift" \
  "$ROOT/Tests/CoreTests/SpeakerMergeSuggestionTests.swift" \
  "$ROOT/Tests/CoreTests/SpeakerTimelineTests.swift" \
  "$ROOT/Tests/CoreTests/TranscriptEvidenceTests.swift" \
  "$ROOT/Tests/CoreTests/TranscriptPerformanceTests.swift" \
  "$ROOT/Tests/CoreTests/ReclusterTests.swift" \
  "$ROOT/Tests/CoreTests/VoiceprintSamplesTests.swift" \
  "$ROOT/Tests/CoreTests/BackupSafetyTests.swift" \
  "$ROOT/Tests/CoreTests/main.swift" \
  -o "$OUT"

set +e
"$OUT"
STATUS=$?
set -e

if [ "$STATUS" -ne 0 ]; then
  echo "Core tests failed or crashed with exit code $STATUS" >&2
  sw_vers >&2 || true
  swiftc --version >&2 || true
  sleep 1
  python3 - "$HOME/Library/Logs/DiagnosticReports" "/Library/Logs/DiagnosticReports" <<'PY' >&2 || true
import glob, json, os, sys
candidates = []
for directory in sys.argv[1:]:
    if os.path.isdir(directory):
        candidates.extend(glob.glob(os.path.join(directory, "*resona-core-tests*")))
if not candidates:
    print("No DiagnosticReports crash log found for resona-core-tests.")
    sys.exit(0)
latest = max(candidates, key=os.path.getmtime)
print(f"=== Crash report: {latest} ===")
raw = open(latest, "r", errors="replace").read().splitlines()
if latest.endswith(".ips") and len(raw) >= 2:
    try:
        payload = json.loads("\n".join(raw[1:]))
        print("termination:", json.dumps(payload.get("termination"), ensure_ascii=False))
        print("exception:", json.dumps(payload.get("exception"), ensure_ascii=False))
        images = payload.get("usedImages", [])
        idx = payload.get("faultingThread", 0)
        threads = payload.get("threads", [])
        if 0 <= idx < len(threads):
            for frame in threads[idx].get("frames", [])[:25]:
                img = images[frame["imageIndex"]]["name"] if "imageIndex" in frame and frame["imageIndex"] < len(images) else "?"
                print(f"  {img} {frame.get('symbol', '')} +{frame.get('symbolLocation', frame.get('imageOffset', 0))}")
        sys.exit(0)
    except Exception:
        pass
print("\n".join(raw[:80]))
PY
  exit "$STATUS"
fi
