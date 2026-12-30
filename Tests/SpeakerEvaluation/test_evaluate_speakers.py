import json
import pathlib
import subprocess
import sys
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "evaluate_speakers.py"


class SpeakerEvaluationTests(unittest.TestCase):
    def run_cli(self, prediction, truth, truth_suffix=".json"):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            prediction_path = root / "prediction" / "segments.json"
            prediction_path.parent.mkdir()
            prediction_path.write_text(json.dumps(prediction), encoding="utf-8")
            truth_path = root / ("truth" + truth_suffix)
            truth_path.write_text(json.dumps(truth) if truth_suffix == ".json" else truth, encoding="utf-8")
            completed = subprocess.run(
                [sys.executable, str(SCRIPT), "--segments", str(prediction_path.parent), "--truth", str(truth_path)],
                capture_output=True, text=True, check=True,
            )
            return json.loads(completed.stdout)

    def test_synthetic_track_metrics_are_reproducible(self):
        truth = [
            {"start": 0, "end": 4, "speakerID": "truth-A"},
            {"start": 4, "end": 8, "speakerID": "truth-B"},
            {"start": 8, "end": 10, "speakerID": "truth-A"},
            {"start": 8, "end": 10, "speakerID": "truth-B"},
            {"start": 20, "end": 20, "speakerID": "empty"},
        ]
        prediction = [
            {"start": 0, "end": 1, "speakerID": "pred-Y"},
            {"start": 1.5, "end": 2, "speakerID": "pred-Y"},
            {"start": 2, "end": 4, "speakerID": "pred-X"},
            {"start": 4, "end": 8, "speakerID": "pred-X"},
            {"start": 8, "end": 10, "speakerID": "pred-Y"},
            {"start": 8, "end": 10, "speakerID": "pred-X"},
            {"start": 10, "end": 11, "speakerID": "pred-Z"},
            {"start": 30, "end": 30, "speakerID": "empty"},
        ]
        result = self.run_cli(prediction, truth)
        self.assertEqual(result["mapping"], [{"reference": "ref_1", "hypothesis": "hyp_2"}, {"reference": "ref_2", "hypothesis": "hyp_1"}])
        self.assertAlmostEqual(result["der"], 3.5 / 12)
        self.assertAlmostEqual(result["missed_seconds"], 0.5)
        self.assertAlmostEqual(result["false_alarm_seconds"], 1.0)
        self.assertAlmostEqual(result["confusion_seconds"], 2.0)
        self.assertAlmostEqual(result["coverage"], 0.95)
        self.assertEqual(result["fragment_count"], 2)
        self.assertAlmostEqual(result["reference_overlap_seconds"], 2.0)

    def test_fragment_count_detects_two_prediction_ids_for_one_truth_run(self):
        truth = [{"start": 0, "end": 2, "speakerID": "truth-A"}]
        prediction = [
            {"start": 0, "end": 1, "speakerID": "prediction-X"},
            {"start": 1, "end": 2, "speakerID": "prediction-Y"},
        ]
        result = self.run_cli(prediction, truth)
        self.assertEqual(result["fragment_count"], 1)

    def test_perfect_two_speaker_overlap_has_no_fragments(self):
        truth = [
            {"start": 0, "end": 2, "speakerID": "truth-A"},
            {"start": 0, "end": 2, "speakerID": "truth-B"},
        ]
        prediction = [
            {"start": 0, "end": 2, "speakerID": "prediction-X"},
            {"start": 0, "end": 2, "speakerID": "prediction-Y"},
        ]
        result = self.run_cli(prediction, truth)
        self.assertEqual(result["der"], 0.0)
        self.assertEqual(result["fragment_count"], 0)

    def test_hungarian_handles_thirty_two_speaker_permutation(self):
        truth = [{"start": index, "end": index + 1, "speakerID": f"truth-{index:02d}"} for index in range(32)]
        prediction = [{"start": index, "end": index + 1, "speakerID": f"prediction-{(index + 11) % 32:02d}"} for index in range(32)]
        result = self.run_cli(prediction, truth)
        self.assertEqual(result["reference_speakers"], 32)
        self.assertEqual(result["hypothesis_speakers"], 32)
        self.assertEqual(result["der"], 0.0)
        self.assertEqual(result["missed_seconds"], 0.0)
        self.assertEqual(result["false_alarm_seconds"], 0.0)
        self.assertEqual(result["confusion_seconds"], 0.0)

    def test_partial_and_local_unknown_are_excluded_from_identity(self):
        truth = [
            {"start": 0, "end": 1, "speakerID": "local-unknown-123"},
            {"start": 1, "end": 2, "speakerID": "truth-A", "isPartial": True},
            {"start": 2, "end": 3, "speakerID": "truth-B"},
        ]
        prediction = [
            {"start": 0, "end": 1, "speakerID": "local-unknown-456"},
            {"start": 2, "end": 3, "speakerID": "prediction-B"},
        ]
        result = self.run_cli(prediction, truth)
        self.assertEqual(result["reference_speakers"], 1)
        self.assertEqual(result["reference_unknown_segments"], 1)
        self.assertEqual(result["der"], 0.0)

    def test_unknown_labels_are_not_collapsed_and_rttm_is_supported(self):
        prediction = [{"start": 0, "end": 1, "speakerID": "unknown"}, {"start": 1, "end": 2, "speakerID": "unknown"}]
        truth = "SPEAKER recording 1 0.0 1.0 <NA> <NA> reference-A <NA> <NA>\nSPEAKER recording 1 1.0 1.0 <NA> <NA> reference-B <NA> <NA>\n"
        result = self.run_cli(prediction, truth, ".rttm")
        self.assertEqual(result["reference_speakers"], 2)
        self.assertEqual(result["hypothesis_speakers"], 0)
        self.assertEqual(result["hypothesis_unknown_segments"], 2)
        self.assertAlmostEqual(result["missed_seconds"], 2.0)
        self.assertEqual(result["mapping"], [{"reference": "ref_1", "hypothesis": None}, {"reference": "ref_2", "hypothesis": None}])


if __name__ == "__main__":
    unittest.main()
