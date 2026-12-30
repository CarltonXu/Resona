#!/bin/bash
# Run the production VoiceprintStore boundary checks in a temporary directory.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_ROOT="$(mktemp -d)"
OUT="$OUT_ROOT/resona-voiceprint-integration-tests"
trap 'rm -rf "$OUT_ROOT"' EXIT

swiftc -Onone -parse-as-library \
  "$ROOT/Sources/Resona/Foundation/Models.swift" \
  "$ROOT/Sources/Resona/App/AppWorkflowCore.swift" \
  "$ROOT/Sources/Resona/Presentation/L10n.swift" \
  "$ROOT/Sources/Resona/ASR/TranscriptHelper.swift" \
  "$ROOT/Sources/Resona/ASR/FuzzyGlossaryCore.swift" \
  "$ROOT/Sources/Resona/ASR/VoiceprintCore.swift" \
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
  "$ROOT/Sources/Resona/ASR/VoiceprintService.swift" \
  "$ROOT/Sources/Resona/ASR/VoiceprintTransaction.swift" \
  "$ROOT/Tests/VoiceprintIntegrationTests/VoiceprintTransactionTests.swift" \
  "$ROOT/Tests/VoiceprintIntegrationTests/main.swift" \
  -o "$OUT"

"$OUT"
