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

"$OUT"
