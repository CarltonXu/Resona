#!/usr/bin/env python3
"""Resona ASR sidecar worker.

Protocol (stdin, binary frames):
  1 byte  track id (0 = system, 1 = microphone)
  4 bytes little-endian payload length
  payload PCM16 mono 16 kHz samples

Protocol (stdout, one JSON object per line):
  {"type": "ready"}
  {"type": "segment", "track": "system"|"mic", "start": sec, "end": sec,
   "language": "<|en|>", "raw_text": "...", "text": "..."}
  {"type": "partial", ...same fields as segment...}  streaming preview
  {"type": "error", "message": "..."}

The Swift app owns capture, translation, storage and UI. This worker only
does VAD segmentation + SenseVoice recognition, reusing the exact pipeline
validated in the stage-0 spike. It can later be replaced by the native
sherpa-onnx C API without changing the app architecture.
"""

from __future__ import annotations

import argparse
import json
import struct
import sys
from pathlib import Path

import numpy as np

TRACK_NAMES = {0: "system", 1: "mic"}


def emit(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def load_glossary(path: Path | None) -> list[tuple[str, str]]:
    if not path or not path.exists():
        return []
    pairs = []
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) >= 2:
            pairs.append((parts[0], parts[1]))
    return pairs


class TrackPipeline:
    def __init__(self, name: str, vad_model: Path, recognizer, glossary):
        import sherpa_onnx

        self.name = name
        self.recognizer = recognizer
        self.glossary = glossary
        config = sherpa_onnx.VadModelConfig()
        config.silero_vad.model = str(vad_model)
        # Match native resona_asr.c thresholds per track cleanly
        config.silero_vad.threshold = 0.35 if name == "system" else 0.55
        config.silero_vad.min_silence_duration = 0.28
        config.silero_vad.min_speech_duration = 0.2 if name == "system" else 0.3
        config.silero_vad.max_speech_duration = 7.0
        config.sample_rate = 16000
        self.vad = sherpa_onnx.VoiceActivityDetector(config, buffer_size_in_seconds=120)
        self.pending = np.zeros(0, dtype=np.float32)
        # Rolling history for streaming partial previews (mirrors the
        # native engine): re-decode the open utterance every ~0.6 s.
        self.history = np.zeros(0, dtype=np.float32)
        self.history_start = 0
        self.total_samples = 0
        self.last_final_end = 0
        self.last_partial_at = 0

    def feed(self, pcm16: bytes) -> None:
        samples = np.frombuffer(pcm16, dtype=np.int16).astype(np.float32) / 32768.0
        self.pending = np.concatenate([self.pending, samples])
        window = 512
        while len(self.pending) >= window:
            chunk = self.pending[:window]
            self.pending = self.pending[window:]
            self._append_history(chunk)
            self.total_samples += window
            self.vad.accept_waveform(chunk)
            self._drain()
            self._maybe_partial()

    def flush(self) -> None:
        if len(self.pending) > 0:
            padded = np.zeros(512, dtype=np.float32)
            padded[: len(self.pending)] = self.pending
            self.vad.accept_waveform(padded)
            self.pending = np.zeros(0, dtype=np.float32)
        self.vad.flush()
        self._drain()

    def _append_history(self, chunk) -> None:
        capacity = 20 * 16000
        self.history = np.concatenate([self.history, chunk])
        if len(self.history) > capacity:
            drop = len(self.history) - capacity
            self.history = self.history[drop:]
            self.history_start += drop

    def _maybe_partial(self) -> None:
        detected = getattr(self.vad, "is_speech_detected", None)
        if detected is None or not detected():
            return
        if self.total_samples - self.last_partial_at < 9600:
            return
        start = max(self.last_final_end, self.history_start)
        available = self.total_samples - start
        if available < 8000:
            return
        if available > 192000:
            start = self.total_samples - 192000
            available = 192000
        offset = start - self.history_start
        samples = self.history[offset:offset + available]
        if len(samples) < available:
            return
        self.last_partial_at = self.total_samples
        self._decode(start, samples, partial=True)

    def _drain(self) -> None:
        while not self.vad.empty():
            segment = self.vad.front
            samples = np.array(segment.samples, dtype=np.float32)
            self._decode(segment.start, samples)
            self.vad.pop()

    def _decode(self, start_sample: int, samples: np.ndarray, partial: bool = False) -> None:
        stream = self.recognizer.create_stream()
        stream.accept_waveform(16000, samples)
        if hasattr(self.recognizer, "decode_stream"):
            self.recognizer.decode_stream(stream)
        else:
            self.recognizer.decode(stream)
        result = stream.result
        raw_text = (getattr(result, "text", "") or "").strip()
        if not raw_text:
            return
        text = raw_text
        for source, target in self.glossary:
            text = text.replace(source, target)
        if not partial:
            self.last_final_end = start_sample + len(samples)
            self.last_partial_at = self.total_samples
        emit({
            "type": "partial" if partial else "segment",
            "track": self.name,
            "start": round(start_sample / 16000.0, 3),
            "end": round((start_sample + len(samples)) / 16000.0, 3),
            "language": str(getattr(result, "lang", "") or ""),
            "raw_text": raw_text,
            "text": text,
        })


def read_exact(stream, count: int) -> bytes:
    chunks = []
    remaining = count
    while remaining > 0:
        chunk = stream.read(remaining)
        if not chunk:
            break
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def main() -> int:
    parser = argparse.ArgumentParser(description="Resona ASR worker")
    parser.add_argument("--model-dir", type=Path, required=True)
    parser.add_argument("--vad-model", type=Path, required=True)
    parser.add_argument("--glossary", type=Path, default=None)
    parser.add_argument("--user-glossary", type=Path, default=None)
    parser.add_argument("--threads", type=int, default=4)
    args = parser.parse_args()

    try:
        import sherpa_onnx
    except ImportError:
        emit({"type": "error", "message": "sherpa-onnx is not installed in this Python environment"})
        return 2

    model_file = args.model_dir / "model.int8.onnx"
    if not model_file.exists():
        model_file = args.model_dir / "model.onnx"
    tokens_file = args.model_dir / "tokens.txt"
    for required in (model_file, tokens_file, args.vad_model):
        if not required.exists():
            emit({"type": "error", "message": f"Missing model file: {required}"})
            return 2

    recognizer = sherpa_onnx.OfflineRecognizer.from_sense_voice(
        model=str(model_file),
        tokens=str(tokens_file),
        num_threads=args.threads,
        use_itn=True,
    )
    glossary = load_glossary(args.glossary)
    if args.user_glossary:
        user_pairs = load_glossary(args.user_glossary)
        user_keys = {src for src, _ in user_pairs}
        glossary = [p for p in glossary if p[0] not in user_keys] + user_pairs
    pipelines = {
        track_id: TrackPipeline(name, args.vad_model, recognizer, glossary)
        for track_id, name in TRACK_NAMES.items()
    }

    emit({"type": "ready"})
    stdin = sys.stdin.buffer
    while True:
        header = read_exact(stdin, 5)
        if len(header) < 5:
            break
        track_id = header[0]
        length = struct.unpack("<I", header[1:5])[0]
        payload = read_exact(stdin, length)
        if len(payload) < length:
            break
        pipeline = pipelines.get(track_id)
        if pipeline is not None and payload:
            try:
                pipeline.feed(payload)
            except Exception as exc:  # keep the worker alive per frame
                emit({"type": "error", "message": f"{pipeline.name} pipeline: {exc}"})

    for pipeline in pipelines.values():
        try:
            pipeline.flush()
        except Exception as exc:
            emit({"type": "error", "message": f"{pipeline.name} flush: {exc}"})
    emit({"type": "done"})
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
