import json
import pathlib
import subprocess
import sys
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "calibrate_speakers.py"
BASELINE = "s54_t50_f70.json"
sys.path.insert(0, str(ROOT / "scripts"))
import calibrate_speakers


class SpeakerCalibrationTests(unittest.TestCase):
    def make_workspace(self, entries, candidates=(BASELINE, "s55_t50_f70.json")):
        directory = tempfile.TemporaryDirectory()
        root = pathlib.Path(directory.name)
        for entry in entries:
            truth = root / entry["truth"]
            predictions = root / entry["predictions"]
            truth.parent.mkdir(parents=True, exist_ok=True)
            predictions.mkdir(parents=True, exist_ok=True)
            truth.write_text(json.dumps(entry.get("truth_data", [{"start": 0, "end": 10, "speakerID": "private-name"}])), encoding="utf-8")
            for candidate in candidates:
                data = entry.get("candidate_data", {}).get(candidate, [{"start": 0, "end": 10, "speakerID": "anonymous"}])
                (predictions / candidate).write_text(json.dumps(data), encoding="utf-8")
        manifest = root / "manifest.json"
        manifest.write_text(json.dumps([{key: value for key, value in entry.items() if key in {"id", "group", "split", "truth", "predictions"}} for entry in entries]), encoding="utf-8")
        return directory, manifest

    def run_cli(self, entries, candidates=(BASELINE, "s55_t50_f70.json")):
        directory, manifest = self.make_workspace(entries, candidates)
        self.addCleanup(directory.cleanup)
        return subprocess.run([sys.executable, str(SCRIPT), "--manifest", str(manifest)], capture_output=True, text=True)

    def test_rejects_group_leakage(self):
        completed = self.run_cli([
            {"id": "dev-a", "group": "meeting", "split": "dev", "truth": "truth/a.json", "predictions": "pred/a"},
            {"id": "test-a", "group": "meeting", "split": "test", "truth": "truth/b.json", "predictions": "pred/b"},
        ])
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("both splits", completed.stderr)

    def test_test_only_evaluates_selected_and_baseline(self):
        entries = [
            {"id": "dev-a", "group": "dev-group", "split": "dev", "truth": "truth/a.json", "predictions": "pred/a",
             "candidate_data": {BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 10, "speakerID": "best"}]}},
            {"id": "test-a", "group": "test-group", "split": "test", "truth": "truth/b.json", "predictions": "pred/b"},
        ]
        completed = self.run_cli(entries, (BASELINE, "s55_t50_f70.json", "s56_t50_f70.json"))
        self.assertEqual(completed.returncode, 0, completed.stderr)
        result = json.loads(completed.stdout)
        self.assertEqual(result["selected"], "s55_t50_f70.json")
        self.assertEqual(set(result["test"]["candidates"]), {BASELINE, "s55_t50_f70.json"})

    def test_aggregates_der_by_speaker_seconds_and_reports_counts(self):
        entries = [
            {"id": "dev-a", "group": "dev-a", "split": "dev", "truth": "truth/a.json", "predictions": "pred/a",
             "truth_data": [{"start": 0, "end": 1, "speakerID": "a"}],
             "candidate_data": {BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 1, "speakerID": "x"}]}},
            {"id": "dev-b", "group": "dev-b", "split": "dev", "truth": "truth/b.json", "predictions": "pred/b",
             "truth_data": [{"start": 0, "end": 9, "speakerID": "b"}],
             "candidate_data": {BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 9, "speakerID": "x"}]}},
            {"id": "test-a", "group": "test-a", "split": "test", "truth": "truth/c.json", "predictions": "pred/c"},
        ]
        completed = self.run_cli(entries)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        result = json.loads(completed.stdout)
        baseline = result["dev"]["baseline"]
        self.assertAlmostEqual(baseline["der"], 1.0)
        self.assertEqual(baseline["reference_segment_count"], 2)
        self.assertEqual(len(baseline["meetings"]), 2)
        self.assertEqual(baseline["meetings"][0]["coverage"], 0.0)

    def test_rejects_missing_baseline_and_inconsistent_candidates(self):
        entries = [
            {"id": "dev-a", "group": "dev-a", "split": "dev", "truth": "truth/a.json", "predictions": "pred/a"},
            {"id": "test-a", "group": "test-a", "split": "test", "truth": "truth/b.json", "predictions": "pred/b"},
        ]
        completed = self.run_cli(entries, ("s55_t50_f70.json",))
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("baseline", completed.stderr)

        directory, manifest = self.make_workspace(entries)
        self.addCleanup(directory.cleanup)
        extra = pathlib.Path(directory.name) / "pred" / "b" / "s56_t50_f70.json"
        extra.write_text("[]", encoding="utf-8")
        completed = subprocess.run([sys.executable, str(SCRIPT), "--manifest", str(manifest)], capture_output=True, text=True)
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("same candidate configuration", completed.stderr)

    def test_rollout_gate_reports_eligibility_and_reasons(self):
        entries = []
        for index in range(4):
            entries.append({
                "id": f"dev-{index}", "group": f"dev-{index}", "split": "dev",
                "truth": f"truth/dev-{index}.json", "predictions": f"pred/dev-{index}",
                "candidate_data": {BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 10, "speakerID": "best"}]},
            })
        for index in range(4):
            entries.append({
                "id": f"test-{index}", "group": f"test-{index}", "split": "test",
                "truth": f"truth/test-{index}.json", "predictions": f"pred/test-{index}",
                "candidate_data": {BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 10, "speakerID": "best"}]},
            })
        completed = self.run_cli(entries)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        gate = json.loads(completed.stdout)["rollout_gate"]
        self.assertTrue(gate["eligible"])
        self.assertEqual(gate["reasons"], [])
        self.assertEqual(gate["strictly_improved_test_meetings"], 4)

        entries[4]["candidate_data"] = {
            BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 10, "speakerID": "best"}],
        }
        entries[5]["candidate_data"] = {
            BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 10, "speakerID": "best"}],
        }
        completed = self.run_cli(entries[:3] + entries[4:7])
        self.assertEqual(completed.returncode, 0, completed.stderr)
        gate = json.loads(completed.stdout)["rollout_gate"]
        self.assertFalse(gate["eligible"])
        self.assertIn("fewer_than_4_test_meetings", gate["reasons"])

        entries[7]["candidate_data"] = {
            BASELINE: [{"start": 0, "end": 10, "speakerID": "baseline"}],
            "s55_t50_f70.json": [{"start": 20, "end": 21, "speakerID": "worse"}],
        }
        completed = self.run_cli(entries)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        gate = json.loads(completed.stdout)["rollout_gate"]
        self.assertFalse(gate["eligible"])
        self.assertIn("test_meeting_worsened_over_0.02", gate["reasons"])

    def test_rejects_invalid_configuration_filename_and_duplicate_truth(self):
        entries = [
            {"id": "dev-a", "group": "dev-a", "split": "dev", "truth": "truth/a.json", "predictions": "pred/a"},
            {"id": "test-a", "group": "test-a", "split": "test", "truth": "truth/b.json", "predictions": "pred/b"},
        ]
        directory, manifest = self.make_workspace(entries)
        self.addCleanup(directory.cleanup)
        (pathlib.Path(directory.name) / "pred" / "a" / "bad.json").write_text("[]", encoding="utf-8")
        completed = subprocess.run([sys.executable, str(SCRIPT), "--manifest", str(manifest)], capture_output=True, text=True)
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("invalid configuration filename", completed.stderr)

        entries[1]["truth"] = entries[0]["truth"]
        directory, manifest = self.make_workspace(entries)
        self.addCleanup(directory.cleanup)
        completed = subprocess.run([sys.executable, str(SCRIPT), "--manifest", str(manifest)], capture_output=True, text=True)
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("reuses an input path", completed.stderr)

    def test_rejects_invalid_configuration_values_and_missing_dev_speaker_seconds(self):
        entries = [
            {"id": "dev-a", "group": "dev-a", "split": "dev", "truth": "truth/a.json", "predictions": "pred/a"},
            {"id": "test-a", "group": "test-a", "split": "test", "truth": "truth/b.json", "predictions": "pred/b"},
        ]
        directory, manifest = self.make_workspace(entries)
        self.addCleanup(directory.cleanup)
        invalid = pathlib.Path(directory.name) / "pred" / "a" / "s10_t11_f70.json"
        invalid.write_text("[]", encoding="utf-8")
        completed = subprocess.run([sys.executable, str(SCRIPT), "--manifest", str(manifest)], capture_output=True, text=True)
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("invalid configuration filename", completed.stderr)

        entries[0]["truth_data"] = []
        directory, manifest = self.make_workspace(entries)
        self.addCleanup(directory.cleanup)
        completed = subprocess.run([sys.executable, str(SCRIPT), "--manifest", str(manifest)], capture_output=True, text=True)
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("dev meeting has no valid speaker seconds", completed.stderr)

    def test_gate_rejects_a_test_meeting_without_valid_speaker_seconds(self):
        entries = []
        for index in range(4):
            entries.append({
                "id": f"dev-{index}", "group": f"dev-{index}", "split": "dev",
                "truth": f"truth/dev-{index}.json", "predictions": f"pred/dev-{index}",
                "candidate_data": {BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 10, "speakerID": "best"}]},
            })
        for index in range(4):
            entry = {
                "id": f"test-{index}", "group": f"test-{index}", "split": "test",
                "truth": f"truth/test-{index}.json", "predictions": f"pred/test-{index}",
                "candidate_data": {BASELINE: [], "s55_t50_f70.json": [{"start": 0, "end": 10, "speakerID": "best"}]},
            }
            if index == 3:
                entry["truth_data"] = []
            entries.append(entry)
        completed = self.run_cli(entries)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        gate = json.loads(completed.stdout)["rollout_gate"]
        self.assertFalse(gate["eligible"])
        self.assertIn("test_meeting_missing_valid_speaker_seconds", gate["reasons"])

    def test_gate_uses_tolerance_at_the_001_threshold(self):
        baseline_meetings = [{"der": 0.02, "reference_track_seconds": 1} for _ in range(4)]
        selected_meetings = [{"der": 0.0100000000005, "reference_track_seconds": 1} for _ in range(4)]
        dev = {
            BASELINE: {"der": 0.02, "meetings": baseline_meetings},
            "s55_t50_f70.json": {"der": 0.0100000000005, "meetings": selected_meetings},
        }
        test = {
            BASELINE: {"der": 0.02, "meetings": baseline_meetings},
            "s55_t50_f70.json": {"der": 0.0100000000005, "meetings": selected_meetings},
        }
        gate = calibrate_speakers.rollout_gate(dev, test, "s55_t50_f70.json")
        self.assertTrue(gate["eligible"])
        self.assertNotIn("dev_der_improvement_below_0.01", gate["reasons"])
        self.assertNotIn("test_der_improvement_below_0.01", gate["reasons"])


if __name__ == "__main__":
    unittest.main()
