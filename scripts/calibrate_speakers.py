#!/usr/bin/env python3
import argparse
import json
import math
import pathlib
import re
import sys


SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
from evaluate_speakers import evaluate, load_segments


BASELINE = "s54_t50_f70.json"
REQUIRED_FIELDS = {"id", "group", "split", "truth", "predictions"}
CONFIGURATION_NAME = re.compile(r"s(\d{1,3})_t(\d{1,3})_f(\d{1,3})\.json\Z")
GATE_TOLERANCE = 1e-12


def fail(message):
    raise ValueError(message)


def relative_path(value, field):
    if not isinstance(value, str) or not value or pathlib.Path(value).is_absolute():
        fail(f"invalid {field}")
    return pathlib.Path(value)


def read_manifest(path):
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        raise ValueError("manifest is not valid JSON") from error
    if not isinstance(raw, list) or not raw:
        fail("manifest must be a non-empty array")

    root = path.parent
    meetings = []
    ids = set()
    groups = {}
    used_truth = set()
    used_predictions = set()
    for item in raw:
        if not isinstance(item, dict) or set(item) != REQUIRED_FIELDS:
            fail("manifest entry has invalid fields")
        meeting_id = item["id"]
        group = item["group"]
        split = item["split"]
        if not all(isinstance(value, str) and value for value in (meeting_id, group)):
            fail("manifest entry has invalid identity")
        if split not in {"dev", "test"}:
            fail("split must be dev or test")
        if meeting_id in ids:
            fail("duplicate meeting id")
        if group in groups and groups[group] != split:
            fail("group appears in both splits")
        ids.add(meeting_id)
        groups[group] = split

        truth_rel = relative_path(item["truth"], "truth")
        predictions_rel = relative_path(item["predictions"], "predictions")
        truth = (root / truth_rel).resolve()
        predictions = (root / predictions_rel).resolve()
        if truth in used_truth or predictions in used_predictions:
            fail("manifest reuses an input path")
        used_truth.add(truth)
        used_predictions.add(predictions)
        if not truth.is_file() or not predictions.is_dir():
            fail("manifest input does not exist")
        meetings.append({
            "id": meeting_id,
            "group": group,
            "split": split,
            "truth": truth,
            "predictions": predictions,
        })
    return meetings


def candidate_files(meetings):
    configurations = []
    files_by_meeting = {}
    for meeting in meetings:
        entries = list(meeting["predictions"].iterdir())
        if any(not path.is_file() for path in entries):
            fail("predictions directory contains a non-file entry")
        for path in entries:
            match = CONFIGURATION_NAME.fullmatch(path.name)
            if match is None:
                fail("predictions directory contains an invalid configuration filename")
            speaker_count, threshold, frame_count = (int(value) for value in match.groups())
            if not (0 < threshold <= speaker_count <= 100 and 0 < frame_count <= 100):
                fail("predictions directory contains an invalid configuration filename")
        files = sorted(entries)
        if not files:
            fail("predictions directory has no JSON candidates")
        names = {path.name for path in files}
        if BASELINE not in names:
            fail("baseline candidate is missing")
        configurations.append(names)
        files_by_meeting[meeting["id"]] = {path.name: path for path in files}
    first = configurations[0]
    if any(names != first for names in configurations[1:]):
        fail("meetings do not have the same candidate configuration")
    return sorted(first), files_by_meeting


def metric(result, reference_count, hypothesis_count):
    return {
        "der": result["der"],
        "missed_seconds": result["missed_seconds"],
        "false_alarm_seconds": result["false_alarm_seconds"],
        "confusion_seconds": result["confusion_seconds"],
        "reference_track_seconds": result["reference_track_seconds"],
        "coverage": result["coverage"],
        "fragment_count": result["fragment_count"],
        "reference_segment_count": reference_count,
        "hypothesis_segment_count": hypothesis_count,
    }


def evaluate_candidate(meetings, candidate, files_by_meeting):
    meeting_metrics = []
    totals = {
        "missed_seconds": 0.0,
        "false_alarm_seconds": 0.0,
        "confusion_seconds": 0.0,
        "reference_track_seconds": 0.0,
        "reference_speech_seconds": 0.0,
        "covered_reference_seconds": 0.0,
        "fragment_count": 0,
    }
    for meeting in meetings:
        reference = load_segments(meeting["truth"])
        hypothesis = load_segments(files_by_meeting[meeting["id"]][candidate])
        result = evaluate(reference, hypothesis)
        current = metric(result, len(reference), len(hypothesis))
        current["id"] = meeting["id"]
        meeting_metrics.append(current)
        for key in ("missed_seconds", "false_alarm_seconds", "confusion_seconds", "reference_track_seconds", "fragment_count"):
            totals[key] += result[key]
        totals["reference_speech_seconds"] += result["reference_speech_seconds"]
        if result["coverage"] is not None:
            totals["covered_reference_seconds"] += result["coverage"] * result["reference_speech_seconds"]

    denominator = totals["reference_track_seconds"]
    error_seconds = totals["missed_seconds"] + totals["false_alarm_seconds"] + totals["confusion_seconds"]
    speech_seconds = totals["reference_speech_seconds"]
    aggregate = {
        "der": error_seconds / denominator if denominator else None,
        "missed_seconds": totals["missed_seconds"],
        "false_alarm_seconds": totals["false_alarm_seconds"],
        "confusion_seconds": totals["confusion_seconds"],
        "reference_track_seconds": denominator,
        "coverage": totals["covered_reference_seconds"] / speech_seconds if speech_seconds else None,
        "fragment_count": totals["fragment_count"],
        "reference_segment_count": sum(item["reference_segment_count"] for item in meeting_metrics),
        "hypothesis_segment_count": sum(item["hypothesis_segment_count"] for item in meeting_metrics),
        "meetings": meeting_metrics,
    }
    return aggregate


def choose_candidate(dev_metrics, candidates):
    baseline_der = dev_metrics[BASELINE]["der"]
    if baseline_der is None:
        fail("dev reference speech is empty")
    best = BASELINE
    best_der = baseline_der
    for candidate in candidates:
        current_der = dev_metrics[candidate]["der"]
        if current_der is None:
            continue
        if current_der < best_der and not math.isclose(current_der, best_der, rel_tol=1e-12, abs_tol=1e-12):
            best = candidate
            best_der = current_der
    return best


def rollout_gate(dev_metrics, test_metrics, selected):
    baseline_dev = dev_metrics[BASELINE]["der"]
    selected_dev = dev_metrics[selected]["der"]
    baseline_test = test_metrics[BASELINE]["der"]
    selected_test = test_metrics[selected]["der"]
    reasons = []

    dev_improvement = None if baseline_dev is None or selected_dev is None else baseline_dev - selected_dev
    test_improvement = None if baseline_test is None or selected_test is None else baseline_test - selected_test
    if dev_improvement is None or dev_improvement < 0.01 - GATE_TOLERANCE:
        reasons.append("dev_der_improvement_below_0.01")
    if test_improvement is None or test_improvement < 0.01 - GATE_TOLERANCE:
        reasons.append("test_der_improvement_below_0.01")

    test_meetings = test_metrics[selected]["meetings"]
    required_improvements = math.ceil(len(test_meetings) * 3 / 4)
    strictly_improved = 0
    worsened_over_limit = 0
    missing_reference_seconds = 0
    for selected_meeting, baseline_meeting in zip(test_meetings, test_metrics[BASELINE]["meetings"]):
        selected_der = selected_meeting["der"]
        baseline_der = baseline_meeting["der"]
        if baseline_meeting["reference_track_seconds"] <= 0:
            missing_reference_seconds += 1
        if selected_der is not None and baseline_der is not None:
            difference = selected_der - baseline_der
            if difference < 0:
                strictly_improved += 1
            if difference > 0.02 + GATE_TOLERANCE:
                worsened_over_limit += 1
    if missing_reference_seconds:
        reasons.append("test_meeting_missing_valid_speaker_seconds")
    if len(test_meetings) < 4:
        reasons.append("fewer_than_4_test_meetings")
    if strictly_improved < required_improvements:
        reasons.append("fewer_than_3_of_4_test_meetings_strictly_improved")
    if worsened_over_limit:
        reasons.append("test_meeting_worsened_over_0.02")

    return {
        "eligible": not reasons,
        "reasons": reasons,
        "dev_der_improvement": dev_improvement,
        "test_der_improvement": test_improvement,
        "test_meeting_count": len(test_meetings),
        "strictly_improved_test_meetings": strictly_improved,
        "required_strictly_improved_test_meetings": required_improvements,
        "test_meetings_worsened_over_0.02": worsened_over_limit,
    }


def calibrate(manifest_path):
    meetings = read_manifest(manifest_path)
    candidates, files_by_meeting = candidate_files(meetings)
    dev_meetings = [meeting for meeting in meetings if meeting["split"] == "dev"]
    test_meetings = [meeting for meeting in meetings if meeting["split"] == "test"]
    if not dev_meetings or not test_meetings:
        fail("manifest must contain both dev and test meetings")

    dev = {
        candidate: evaluate_candidate(dev_meetings, candidate, files_by_meeting)
        for candidate in candidates
    }
    if any(meeting["reference_track_seconds"] <= 0 for meeting in dev[BASELINE]["meetings"]):
        fail("dev meeting has no valid speaker seconds")
    selected = choose_candidate(dev, candidates)
    test = {
        candidate: evaluate_candidate(test_meetings, candidate, files_by_meeting)
        for candidate in {BASELINE, selected}
    }
    gate = rollout_gate(dev, test, selected)
    return {
        "schema": "resona.speaker-calibration.v1",
        "selected": selected,
        "baseline": BASELINE,
        "dev": {
            "candidates": dev,
            "selected": dev[selected],
            "baseline": dev[BASELINE],
        },
        "test": {
            "candidates": test,
            "selected": test[selected],
            "baseline": test[BASELINE],
        },
        "rollout_gate": gate,
    }


def main():
    parser = argparse.ArgumentParser(description="Calibrate anonymous speaker candidates by meeting-group split")
    parser.add_argument("--manifest", required=True, help="calibration manifest JSON")
    args = parser.parse_args()
    try:
        manifest_path = pathlib.Path(args.manifest)
        if not manifest_path.is_file():
            fail("manifest does not exist")
        result = calibrate(manifest_path.resolve())
    except (OSError, ValueError, json.JSONDecodeError, KeyError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
