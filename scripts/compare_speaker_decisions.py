#!/usr/bin/env python3
import argparse
import json
import pathlib
import sys


CONFIGURATION = "s46_t46_f70.json"
DER_TOLERANCE = 1e-10
METRIC_KEYS = (
    "der",
    "missed_seconds",
    "false_alarm_seconds",
    "confusion_seconds",
    "fragment_count",
    "reference_track_seconds",
)


def load_evaluator():
    scripts_directory = pathlib.Path(__file__).resolve().parent
    scripts_path = str(scripts_directory)
    if scripts_path not in sys.path:
        sys.path.insert(0, scripts_path)
    import evaluate_speakers

    return evaluate_speakers


def metric(result):
    return {key: result[key] for key in METRIC_KEYS}


def evaluate_directory(directory, truth_directory, evaluator):
    truth_directory = pathlib.Path(truth_directory)
    directory = pathlib.Path(directory)
    truth_files = sorted(truth_directory.glob("*.rttm"))
    if not truth_files:
        raise ValueError(f"truth directory has no RTTM files: {truth_directory}")

    totals = {
        "missed_seconds": 0.0,
        "false_alarm_seconds": 0.0,
        "confusion_seconds": 0.0,
        "fragment_count": 0,
        "reference_track_seconds": 0.0,
    }
    meetings = []
    for truth_path in truth_files:
        meeting = truth_path.stem
        prediction_path = directory / meeting / CONFIGURATION
        if not prediction_path.is_file():
            raise ValueError(f"prediction is missing: {prediction_path}")
        reference = evaluator.load_segments(truth_path)
        if not any(item["speaker"] is not None and item["end"] > item["start"] for item in reference):
            raise ValueError(f"truth has no valid known speaker track: {truth_path}")
        result = evaluator.evaluate(reference, evaluator.load_segments(prediction_path))
        current = metric(result)
        meetings.append((meeting, current))
        for key in totals:
            totals[key] += current[key]

    error_seconds = sum(totals[key] for key in ("missed_seconds", "false_alarm_seconds", "confusion_seconds"))
    totals["der"] = error_seconds / totals["reference_track_seconds"] if totals["reference_track_seconds"] else None
    return meetings, totals


def compare(baseline, candidate, truth):
    evaluator = load_evaluator()
    baseline_meetings, baseline_total = evaluate_directory(baseline, truth, evaluator)
    candidate_meetings, candidate_total = evaluate_directory(candidate, truth, evaluator)
    candidate_by_meeting = dict(candidate_meetings)
    meetings = []
    improved = regressed = 0
    for meeting, baseline_metrics in baseline_meetings:
        candidate_metrics = candidate_by_meeting[meeting]
        baseline_der = baseline_metrics["der"]
        candidate_der = candidate_metrics["der"]
        if baseline_der is not None and candidate_der is not None:
            if candidate_der < baseline_der - DER_TOLERANCE:
                improved += 1
            elif candidate_der > baseline_der + DER_TOLERANCE:
                regressed += 1
        meetings.append({
            "meeting": meeting,
            "baseline": baseline_metrics,
            "candidate": candidate_metrics,
            "der_delta": candidate_der - baseline_der if baseline_der is not None and candidate_der is not None else None,
        })
    return {
        "schema": "resona.speaker-decision-comparison.v1",
        "configuration": CONFIGURATION[:-5],
        "meetings": meetings,
        "overall": {
            "baseline": baseline_total,
            "candidate": candidate_total,
            "improved_count": improved,
            "regressed_count": regressed,
        },
    }


def main():
    parser = argparse.ArgumentParser(description="Compare anonymous speaker decisions across meetings")
    parser.add_argument("--baseline", required=True, help="baseline predictions directory")
    parser.add_argument("--candidate", required=True, help="candidate predictions directory")
    parser.add_argument("--truth", required=True, help="directory containing meeting RTTM files")
    parser.add_argument("--pretty", action="store_true", help="indent JSON output")
    args = parser.parse_args()
    try:
        result = compare(args.baseline, args.candidate, args.truth)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, sort_keys=True, indent=2 if args.pretty else None, separators=None if args.pretty else (",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
