#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mktemp -d)/resona-intelligence-integration-tests"
trap 'rm -rf "$(dirname "$OUT")"' EXIT

swiftc -Onone -parse-as-library \
  "$ROOT/Sources/Resona/Foundation/Models.swift" \
  "$ROOT/Sources/Resona/Foundation/ExportFormatsCore.swift" \
  "$ROOT/Sources/Resona/Foundation/EventBus.swift" \
  "$ROOT/Sources/Resona/Foundation/LibraryCore.swift" \
  "$ROOT/Sources/Resona/Foundation/LibraryStore.swift" \
  "$ROOT/Sources/Resona/App/AppSettings.swift" \
  "$ROOT/Sources/Resona/Presentation/L10n.swift" \
  "$ROOT/Sources/Resona/ASR/FuzzyGlossaryCore.swift" \
  "$ROOT/Sources/Resona/ASR/VoiceprintCore.swift" \
  "$ROOT/Sources/Resona/ASR/SpeakerTimelineCore.swift" \
  "$ROOT/Sources/Resona/ASR/TranscriptHelper.swift" \
  "$ROOT/Sources/Resona/Session/PlaybackController.swift" \
  "$ROOT/Sources/Resona/Session/SessionCore.swift" \
  "$ROOT/Sources/Resona/Session/AudioPipelineCore.swift" \
  "$ROOT/Sources/Resona/Session/RecordingManifest.swift" \
  "$ROOT/Sources/Resona/Session/RecordingRepository.swift" \
  "$ROOT/Sources/Resona/Session/RecordingRecoveryService.swift" \
  "$ROOT/Sources/Resona/Session/RecordingStore.swift" \
  "$ROOT/Sources/Resona/Intelligence/AgentCore.swift" \
  "$ROOT/Sources/Resona/Intelligence/ConnectorService.swift" \
  "$ROOT/Sources/Resona/Intelligence/ExternalAgentRunner.swift" \
  "$ROOT/Sources/Resona/Intelligence/IntelligenceCore.swift" \
  "$ROOT/Sources/Resona/Intelligence/IntelligenceServiceSeams.swift" \
  "$ROOT/Sources/Resona/Intelligence/LLMClient.swift" \
  "$ROOT/Sources/Resona/Intelligence/InsightService.swift" \
  "$ROOT/Sources/Resona/Intelligence/LibraryQACore.swift" \
  "$ROOT/Sources/Resona/Intelligence/MCPClientService.swift" \
  "$ROOT/Sources/Resona/Intelligence/SkillService.swift" \
  "$ROOT/Sources/Resona/Intelligence/ScoutTentacle.swift" \
  "$ROOT/Sources/Resona/Intelligence/TranslationService.swift" \
  "$ROOT/Sources/Resona/Intelligence/AgentRuntime.swift" \
  "$ROOT/Sources/Resona/Intelligence/IntelligenceStore.swift" \
  "$ROOT/Sources/Resona/Intelligence/IntelligenceStore+Agent.swift" \
  "$ROOT/Sources/Resona/Intelligence/IntelligenceStore+LibraryQA.swift" \
  "$ROOT/Sources/Resona/Intelligence/IntelligenceStore+Minutes.swift" \
  "$ROOT/Sources/Resona/Intelligence/IntelligenceStore+ReplySprout.swift" \
  "$ROOT/Sources/Resona/Intelligence/TranscriptProofreadCore.swift" \
  "$ROOT/Sources/Resona/Intelligence/TranscriptProofreadService.swift" \
  "$ROOT/Sources/Resona/Intelligence/MinutesEnhancementCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetPanelCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetBehaviourCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetPhysicsCore.swift" \
  "$ROOT/Sources/Resona/Pet/PetWardrobeCore.swift" \
  "$ROOT/Sources/Resona/Pet/VoiceCore.swift" \
  "$ROOT/Sources/Resona/Perception/PerceptionCore.swift" \
  "$ROOT/Sources/Resona/Perception/PerceptionCore+Text.swift" \
  "$ROOT/Sources/Resona/Perception/VideoWatchCore.swift" \
  "$ROOT/Sources/Resona/Presentation/PresentationCore.swift" \
  "$ROOT/Tests/IntelligenceIntegrationTests/AudioTestSupport.swift" \
  "$ROOT/Tests/IntelligenceIntegrationTests/main.swift" \
  -o "$OUT"

"$OUT"
