#!/usr/bin/env bash
# Run Resona in development, reusing the stage-0 spike's Python venv
# and downloaded SenseVoice models.
# Usage: ./scripts/run_dev.sh [path-to-bridgenote-spike]
set -euo pipefail
cd "$(dirname "$0")/.."

SPIKE_DIR="${1:-$HOME/Downloads/bridgenote-spike}"
if [ ! -d "$SPIKE_DIR/models" ]; then
  # No spike checkout: build and launch plain; the onboarding wizard
  # installs the native engine + models into Application Support.
  ./scripts/build_app.sh
  pkill -x Resona 2>/dev/null || true
  open build/Resona.app
  exit 0
fi

export RESONA_PYTHON="$SPIKE_DIR/.venv/bin/python"
export RESONA_MODEL_DIR="$SPIKE_DIR/models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
export RESONA_VAD_MODEL="$SPIKE_DIR/models/silero_vad.onnx"
export RESONA_WORKER="$PWD/asr/worker.py"

./scripts/build_app.sh
echo "Launching with spike models from $SPIKE_DIR"
# `open` launches via LaunchServices and does NOT inherit this shell's
# exported variables, so pass them explicitly with --env. Kill any earlier
# instance first, otherwise `open` just fronts it and the new env is ignored.
pkill -x Resona 2>/dev/null || true
open --env "RESONA_PYTHON=$RESONA_PYTHON" \
     --env "RESONA_MODEL_DIR=$RESONA_MODEL_DIR" \
     --env "RESONA_VAD_MODEL=$RESONA_VAD_MODEL" \
     --env "RESONA_WORKER=$RESONA_WORKER" \
     build/Resona.app
