#!/usr/bin/env python3
import argparse
import json
import math
import os
import pathlib
import shutil
import sys
import tempfile
import wave


DEV_IDS = ("ES2011a", "IS1008a", "TS3004a", "IB4001")
TEST_IDS = ("ES2004a", "IS1009a", "TS3003a", "EN2002a")
SAMPLE_RATE = 16000
SAMPLE_WIDTH = 2
CHANNELS = 1


def source_path(audio_dir, recording_id):
    for name in (f"{recording_id}.Mix-Headset.wav", f"{recording_id}.download"):
        path = audio_dir / name
        if path.is_file():
            return path
    raise ValueError(f"missing audio for {recording_id}")


def read_audio(path, seconds):
    frames_needed = SAMPLE_RATE * seconds
    bytes_needed = frames_needed * SAMPLE_WIDTH
    try:
        with wave.open(str(path), "rb") as source:
            params = source.getparams()
            if (params.nchannels, params.sampwidth, params.framerate, params.comptype) != (
                CHANNELS, SAMPLE_WIDTH, SAMPLE_RATE, "NONE"
            ):
                raise ValueError(f"audio format is not 16 kHz mono 16-bit PCM: {path}")
            if params.nframes < frames_needed:
                raise ValueError(f"audio is shorter than {seconds} seconds: {path}")
            audio = source.readframes(frames_needed)
    except (EOFError, wave.Error) as error:
        raise ValueError(f"invalid WAV audio: {path}: {error}") from error
    if len(audio) != bytes_needed:
        raise ValueError(f"audio data is truncated before {seconds} seconds: {path}")
    return audio


def parse_rttm(path, recording_id, seconds):
    segments = []
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError as error:
        raise ValueError(f"cannot read RTTM {path}: {error}") from error
    for line_number, line in enumerate(lines, 1):
        fields = line.split()
        if not fields or fields[0].startswith("#"):
            continue
        if len(fields) < 8 or fields[0].upper() != "SPEAKER" or fields[1] != recording_id:
            raise ValueError(f"invalid RTTM line {path}:{line_number}")
        try:
            start = float(fields[3])
            duration = float(fields[4])
        except ValueError as error:
            raise ValueError(f"invalid RTTM time {path}:{line_number}") from error
        if start < 0 or duration < 0 or not math.isfinite(start) or not math.isfinite(duration):
            raise ValueError(f"invalid RTTM time {path}:{line_number}")
        end = start + duration
        if not math.isfinite(end):
            raise ValueError(f"invalid RTTM time {path}:{line_number}")
        left = max(0.0, start)
        right = min(float(seconds), end)
        if right > left:
            segments.append((left, right, fields[7]))
    return segments


def validate_roots(audio_dir, rttm_root, output):
    if not audio_dir.is_dir():
        raise ValueError(f"audio directory does not exist: {audio_dir}")
    if not rttm_root.is_dir():
        raise ValueError(f"RTTM root does not exist: {rttm_root}")
    if output.exists():
        raise ValueError(f"output directory already exists: {output}")
    output_resolved = output.resolve()
    for root, label in ((audio_dir, "audio"), (rttm_root, "RTTM")):
        root_resolved = root.resolve()
        if output_resolved == root_resolved or root_resolved in output_resolved.parents:
            raise ValueError(f"output directory must not be inside {label} input: {output}")


def prepare(audio_dir, rttm_root, output, seconds):
    validate_roots(audio_dir, rttm_root, output)
    recordings = [(recording_id, "dev") for recording_id in DEV_IDS]
    recordings += [(recording_id, "test") for recording_id in TEST_IDS]

    parsed = {}
    speakers_by_split = {"dev": set(), "test": set()}
    for recording_id, split in recordings:
        rttm_path = rttm_root / split / f"{recording_id}.rttm"
        if not rttm_path.is_file():
            raise ValueError(f"missing RTTM for {recording_id}: {rttm_path}")
        audio = read_audio(source_path(audio_dir, recording_id), seconds)
        segments = parse_rttm(rttm_path, recording_id, seconds)
        if not segments:
            raise ValueError(f"RTTM has no valid reference in the evaluation interval: {rttm_path}")
        parsed[recording_id] = (split, audio, segments)
        speakers_by_split[split].update(speaker for _, _, speaker in segments)

    overlap = speakers_by_split["dev"] & speakers_by_split["test"]
    if overlap:
        raise ValueError("same speaker appears across dev/test")
    anonymous = {
        split: {speaker: f"anon-{index:03d}" for index, speaker in enumerate(sorted(speakers), 1)}
        for split, speakers in speakers_by_split.items()
    }

    parent = output.parent
    parent.mkdir(parents=True, exist_ok=True)
    temporary = pathlib.Path(tempfile.mkdtemp(prefix=f".{output.name}-", dir=parent))
    try:
        (temporary / "wav").mkdir()
        (temporary / "truth").mkdir()
        (temporary / "predictions").mkdir()
        manifest = []
        for recording_id, split in recordings:
            _, audio, segments = parsed[recording_id]
            wav_path = temporary / "wav" / f"{recording_id}.wav"
            with wave.open(str(wav_path), "wb") as destination:
                destination.setnchannels(CHANNELS)
                destination.setsampwidth(SAMPLE_WIDTH)
                destination.setframerate(SAMPLE_RATE)
                destination.writeframes(audio)
            truth_path = temporary / "truth" / f"{recording_id}.rttm"
            lines = [
                f"SPEAKER {recording_id} 1 {start:.6f} {end - start:.6f} <NA> <NA> {anonymous[split][speaker]} <NA> <NA>"
                for start, end, speaker in segments
            ]
            truth_path.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")
            manifest.append(
                {
                    "id": recording_id,
                    "group": recording_id[:-1] if recording_id[-1].isalpha() else recording_id,
                    "split": split,
                    "truth": f"truth/{recording_id}.rttm",
                    "predictions": f"predictions/{recording_id}",
                }
            )
        (temporary / "manifest.json").write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        os.replace(temporary, output)
    except Exception:
        shutil.rmtree(temporary, ignore_errors=True)
        raise


def main():
    parser = argparse.ArgumentParser(description="Prepare the fixed AMI speaker evaluation set")
    parser.add_argument("--audio-dir", type=pathlib.Path, required=True)
    parser.add_argument("--rttm-root", type=pathlib.Path, required=True)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    parser.add_argument("--seconds", type=int, default=300)
    args = parser.parse_args()
    if args.seconds <= 0:
        parser.error("--seconds must be a positive integer")
    try:
        prepare(args.audio_dir, args.rttm_root, args.output, args.seconds)
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
