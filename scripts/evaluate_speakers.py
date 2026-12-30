#!/usr/bin/env python3
import argparse
import json
import math
import pathlib
import sys


UNKNOWN = {"", "unknown", "unk", "none", "null", "<unk>", "<unknown>"}


def number(value, field):
    try:
        result = float(value)
    except (TypeError, ValueError):
        raise ValueError(f"invalid {field}")
    if not math.isfinite(result):
        raise ValueError(f"invalid {field}")
    return result


def speaker_value(item):
    for key in ("speakerID", "speaker_id", "speaker", "label", "name"):
        if key in item and item[key] is not None:
            value = str(item[key]).strip()
            lowered = value.lower()
            if lowered in UNKNOWN or lowered.startswith("local-unknown-"):
                return None
            return value
    return None


def read_json(path):
    value = json.loads(path.read_text(encoding="utf-8"))
    if isinstance(value, list):
        return value
    if isinstance(value, dict) and isinstance(value.get("segments"), list):
        return value["segments"]
    raise ValueError("JSON must be an array or an object with a segments array")


def read_rttm(path):
    result = []
    for line in path.read_text(encoding="utf-8").splitlines():
        fields = line.split()
        if not fields or fields[0].startswith("#"):
            continue
        if len(fields) < 8 or fields[0].upper() != "SPEAKER":
            raise ValueError("invalid RTTM line")
        start = number(fields[3], "RTTM start")
        duration = number(fields[4], "RTTM duration")
        result.append({"start": start, "end": start + duration, "speaker": fields[7]})
    return result


def load_segments(path):
    path = pathlib.Path(path)
    if path.is_dir():
        path = path / "segments.json"
    if not path.is_file():
        raise ValueError("input file does not exist")
    if path.suffix.lower() == ".rttm":
        raw = read_rttm(path)
    else:
        raw = read_json(path)
    result = []
    for item in raw:
        if not isinstance(item, dict):
            raise ValueError("every segment must be an object")
        if item.get("isPartial") is True:
            continue
        if "start" not in item:
            raise ValueError("segment is missing start")
        start = number(item["start"], "start")
        if "end" in item:
            end = number(item["end"], "end")
        elif "duration" in item:
            end = start + number(item["duration"], "duration")
        else:
            raise ValueError("segment is missing end or duration")
        if end < start:
            raise ValueError("segment end precedes start")
        result.append({"start": start, "end": end, "speaker": speaker_value(item)})
    return result


def assignment(reference_labels, hypothesis_labels, weights):
    size = max(len(reference_labels), len(hypothesis_labels))
    if size == 0:
        return {}
    maximum = max(weights.values(), default=0.0)
    cost = [[maximum for _ in range(size)] for _ in range(size)]
    for row, reference in enumerate(reference_labels):
        for column, hypothesis in enumerate(hypothesis_labels):
            cost[row][column] = maximum - weights[(reference, hypothesis)]
    potentials_row = [0.0] * (size + 1)
    potentials_column = [0.0] * (size + 1)
    matching = [0] * (size + 1)
    predecessor = [0] * (size + 1)
    for row in range(1, size + 1):
        matching[0] = row
        column = 0
        minimum = [float("inf")] * (size + 1)
        used = [False] * (size + 1)
        while True:
            used[column] = True
            current_row = matching[column]
            delta = float("inf")
            next_column = 0
            for candidate in range(1, size + 1):
                if not used[candidate]:
                    reduced = cost[current_row - 1][candidate - 1] - potentials_row[current_row] - potentials_column[candidate]
                    if reduced < minimum[candidate]:
                        minimum[candidate] = reduced
                        predecessor[candidate] = column
                    if minimum[candidate] < delta:
                        delta = minimum[candidate]
                        next_column = candidate
            for candidate in range(size + 1):
                if used[candidate]:
                    potentials_row[matching[candidate]] += delta
                    potentials_column[candidate] -= delta
                else:
                    minimum[candidate] -= delta
            column = next_column
            if matching[column] == 0:
                break
        while True:
            previous = predecessor[column]
            matching[column] = matching[previous]
            column = previous
            if column == 0:
                break
    result = {}
    for column in range(1, size + 1):
        row = matching[column]
        if 1 <= row <= len(reference_labels) and column <= len(hypothesis_labels):
            reference = reference_labels[row - 1]
            hypothesis = hypothesis_labels[column - 1]
            if weights[(reference, hypothesis)] > 0:
                result[reference] = hypothesis
    return result


def timeline(reference, hypothesis):
    events = {}
    for side, segments in (("reference", reference), ("hypothesis", hypothesis)):
        for item in segments:
            if item["end"] <= item["start"]:
                continue
            events.setdefault(item["start"], []).append((side, item["speaker"], 1))
            events.setdefault(item["end"], []).append((side, item["speaker"], -1))
    points = sorted(events)
    active = {"reference": {}, "hypothesis": {}}
    segment_counts = {"reference": 0, "hypothesis": 0}
    for index, point in enumerate(points[:-1]):
        for side, speaker, delta in events[point]:
            if speaker is not None:
                active[side][speaker] = active[side].get(speaker, 0) + delta
                if active[side][speaker] == 0:
                    del active[side][speaker]
            segment_counts[side] += delta
        next_point = points[index + 1]
        if next_point > point:
            yield point, next_point, set(active["reference"]), set(active["hypothesis"]), segment_counts["reference"], segment_counts["hypothesis"]


def evaluate(reference, hypothesis):
    ref_labels = sorted({item["speaker"] for item in reference if item["speaker"] is not None and item["end"] > item["start"]})
    hyp_labels = sorted({item["speaker"] for item in hypothesis if item["speaker"] is not None and item["end"] > item["start"]})
    weights = {(ref, hyp): 0.0 for ref in ref_labels for hyp in hyp_labels}
    spans = list(timeline(reference, hypothesis))
    for left, right, ref_active, hyp_active, _, _ in spans:
        for ref in ref_active:
            for hyp in hyp_active:
                weights[(ref, hyp)] += right - left
    mapping = assignment(ref_labels, hyp_labels, weights)
    missed = false_alarm = confusion = reference_track = 0.0
    reference_union = hypothesis_union = covered_reference = 0.0
    reference_overlap = hypothesis_overlap = 0.0
    reference_runs = {ref: 0 for ref in ref_labels}
    hypothesis_runs = {(ref, hyp): 0 for ref in ref_labels for hyp in hyp_labels}
    previous_ref_active = set()
    previous_pairs = set()
    for left, right, ref_known, hyp_known, ref_segment_count, hyp_segment_count in spans:
        span = right - left
        ref_speech = ref_segment_count > 0
        hyp_speech = hyp_segment_count > 0
        if ref_speech:
            reference_union += span
            if hyp_speech:
                covered_reference += span
        if hyp_speech:
            hypothesis_union += span
        if ref_segment_count > 1:
            reference_overlap += span
        if hyp_segment_count > 1:
            hypothesis_overlap += span
        correct = sum(1 for ref in ref_known if mapping.get(ref) in hyp_known)
        unmatched_ref = len(ref_known) - correct
        unmatched_hyp = len(hyp_known) - correct
        confusion_count = min(unmatched_ref, unmatched_hyp)
        missed += (unmatched_ref - confusion_count) * span
        confusion += confusion_count * span
        false_alarm += (unmatched_hyp - confusion_count) * span
        reference_track += len(ref_known) * span
        for ref in ref_known - previous_ref_active:
            reference_runs[ref] += 1
        correct_pairs = {(ref, mapping[ref]) for ref in ref_known if ref in mapping and mapping[ref] in hyp_known}
        matched_refs = {ref for ref, _ in correct_pairs}
        matched_hyps = {hyp for _, hyp in correct_pairs}
        remaining_refs = ref_known - matched_refs
        remaining_hyps = hyp_known - matched_hyps
        current_pairs = correct_pairs | {(ref, hyp) for ref in remaining_refs for hyp in remaining_hyps}
        for pair in current_pairs - previous_pairs:
            hypothesis_runs[pair] += 1
        previous_ref_active = ref_known
        previous_pairs = current_pairs
    fragments = 0
    for ref in ref_labels:
        fragments += max(0, sum(hypothesis_runs[(ref, hyp)] for hyp in hyp_labels) - reference_runs[ref])
    identity_mapping = []
    for index, ref in enumerate(ref_labels, 1):
        hyp = mapping.get(ref)
        identity_mapping.append({"reference": f"ref_{index}", "hypothesis": f"hyp_{hyp_labels.index(hyp) + 1}" if hyp is not None else None})
    denominator = reference_track
    return {
        "schema": "resona.speaker-evaluation.v1",
        "reference_speakers": len(ref_labels),
        "hypothesis_speakers": len(hyp_labels),
        "mapping": identity_mapping,
        "der": (missed + false_alarm + confusion) / denominator if denominator else None,
        "missed_seconds": missed,
        "false_alarm_seconds": false_alarm,
        "confusion_seconds": confusion,
        "reference_track_seconds": reference_track,
        "coverage": covered_reference / reference_union if reference_union else None,
        "reference_speech_seconds": reference_union,
        "hypothesis_speech_seconds": hypothesis_union,
        "reference_overlap_seconds": reference_overlap,
        "hypothesis_overlap_seconds": hypothesis_overlap,
        "fragment_count": fragments,
        "reference_unknown_segments": sum(1 for item in reference if item["speaker"] is None and item["end"] > item["start"]),
        "hypothesis_unknown_segments": sum(1 for item in hypothesis if item["speaker"] is None and item["end"] > item["start"]),
    }


def main():
    parser = argparse.ArgumentParser(description="Offline speaker diarization evaluation")
    parser.add_argument("--segments", required=True, help="prediction segments.json or its directory")
    parser.add_argument("--truth", required=True, help="reference segments.json or RTTM")
    parser.add_argument("--pretty", action="store_true", help="indent JSON output")
    args = parser.parse_args()
    try:
        result = evaluate(load_segments(args.truth), load_segments(args.segments))
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, sort_keys=True, indent=2 if args.pretty else None, separators=None if args.pretty else (",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
