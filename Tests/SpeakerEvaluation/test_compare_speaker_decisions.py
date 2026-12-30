import json
import pathlib
import subprocess
import sys
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "compare_speaker_decisions.py"
CONFIGURATION = "s46_t46_f70.json"


class CompareSpeakerDecisionsTests(unittest.TestCase):
    def write_prediction(self, root, directory, meeting, segments):
        path = root / directory / meeting / CONFIGURATION
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(segments), encoding="utf-8")

    def run_cli(self, baseline, candidate, truth):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--baseline", str(baseline), "--candidate", str(candidate), "--truth", str(truth)],
            capture_output=True, text=True,
        )

    def test_missing_prediction_and_truth_are_errors(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            truth = root / "truth"
            truth.mkdir()
            baseline = root / "baseline"
            candidate = root / "candidate"
            truth.joinpath("meeting.rttm").write_text("SPEAKER meeting 1 0 1 <NA> <NA> ref <NA> <NA>\n", encoding="utf-8")
            completed = self.run_cli(baseline, candidate, truth)
            self.assertEqual(completed.returncode, 2)
            self.assertIn("prediction is missing", completed.stderr)
            truth.joinpath("meeting.rttm").unlink()
            completed = self.run_cli(baseline, candidate, truth)
            self.assertEqual(completed.returncode, 2)
            self.assertIn("no RTTM files", completed.stderr)

    def test_truth_without_known_positive_track_is_an_error(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            truth = root / "truth"
            truth.mkdir()
            truth.joinpath("meeting.rttm").write_text(
                "SPEAKER meeting 1 0 1 <NA> <NA> unknown <NA> <NA>\n", encoding="utf-8"
            )
            self.write_prediction(root, "baseline", "meeting", [])
            self.write_prediction(root, "candidate", "meeting", [])
            completed = self.run_cli(root / "baseline", root / "candidate", truth)
            self.assertEqual(completed.returncode, 2)
            self.assertIn("no valid known speaker track", completed.stderr)

    def test_overall_der_is_micro_average_and_counts_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            truth = root / "truth"
            truth.mkdir()
            for meeting, duration in (("short", 1), ("long", 3)):
                truth.joinpath(f"{meeting}.rttm").write_text(
                    f"SPEAKER {meeting} 1 0 {duration} <NA> <NA> ref <NA> <NA>\n", encoding="utf-8"
                )
            baseline = root / "baseline"
            candidate = root / "candidate"
            for meeting, duration in (("short", 1), ("long", 3)):
                self.write_prediction(root, "baseline", meeting, [{"start": 0, "end": duration, "speakerID": "a"}])
            self.write_prediction(root, "candidate", "short", [])
            self.write_prediction(root, "candidate", "long", [{"start": 0, "end": 3, "speakerID": "a"}])
            completed = self.run_cli(baseline, candidate, truth)
            self.assertEqual(completed.returncode, 0, completed.stderr)
            result = json.loads(completed.stdout)
            self.assertAlmostEqual(result["overall"]["candidate"]["der"], 1 / 4)
            self.assertAlmostEqual(result["overall"]["candidate"]["missed_seconds"], 1)
            self.assertEqual(result["overall"]["candidate"]["fragment_count"], 0)
            self.assertEqual(result["overall"]["improved_count"], 0)
            self.assertEqual(result["overall"]["regressed_count"], 1)

    def test_fallback_segments_json_shape_is_supported(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            truth = root / "truth"
            truth.mkdir()
            truth.joinpath("meeting.rttm").write_text("SPEAKER meeting 1 0 2 <NA> <NA> ref <NA> <NA>\n", encoding="utf-8")
            baseline = root / "baseline"
            candidate = root / "candidate"
            self.write_prediction(root, "baseline", "meeting", [{"start": 0, "end": 2, "speakerID": "a"}])
            fallback = candidate / "meeting"
            fallback.mkdir(parents=True)
            fallback.joinpath(CONFIGURATION).write_text(json.dumps({"segments": [{"start": 0, "end": 2, "speakerID": "b"}]}), encoding="utf-8")
            completed = self.run_cli(baseline, candidate, truth)
            self.assertEqual(completed.returncode, 0, completed.stderr)
            self.assertEqual(json.loads(completed.stdout)["overall"]["candidate"]["der"], 0.0)

    def test_der_changes_within_tolerance_are_neither_improvement_nor_regression(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            truth = root / "truth"
            truth.mkdir()
            truth.joinpath("meeting.rttm").write_text(
                "SPEAKER meeting 1 0 10000000000 <NA> <NA> ref <NA> <NA>\n", encoding="utf-8"
            )
            baseline = root / "baseline"
            candidate = root / "candidate"
            self.write_prediction(root, "baseline", "meeting", [{"start": 0, "end": 9999999999, "speakerID": "a"}])
            self.write_prediction(root, "candidate", "meeting", [{"start": 0, "end": 9999999999.5, "speakerID": "a"}])
            completed = self.run_cli(baseline, candidate, truth)
            self.assertEqual(completed.returncode, 0, completed.stderr)
            result = json.loads(completed.stdout)
            self.assertEqual(result["overall"]["improved_count"], 0)
            self.assertEqual(result["overall"]["regressed_count"], 0)


if __name__ == "__main__":
    unittest.main()
