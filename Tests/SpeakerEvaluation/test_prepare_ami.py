import json
import pathlib
import subprocess
import sys
import tempfile
import unittest
import wave


ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "prepare_ami_evaluation.py"
DEV_IDS = ("ES2011a", "IS1008a", "TS3004a", "IB4001")
TEST_IDS = ("ES2004a", "IS1009a", "TS3003a", "EN2002a")


class PrepareAmiTests(unittest.TestCase):
    def make_inputs(self, root, seconds=2, cross_split_speaker=False):
        audio = root / "audio"
        rttm = root / "rttm"
        audio.mkdir()
        for split in ("dev", "test"):
            (rttm / split).mkdir(parents=True)
        for index, recording_id in enumerate(DEV_IDS + TEST_IDS):
            path = audio / f"{recording_id}.download" if index == 0 else audio / f"{recording_id}.Mix-Headset.wav"
            with wave.open(str(path), "wb") as output:
                output.setnchannels(1)
                output.setsampwidth(2)
                output.setframerate(16000)
                output.writeframes(b"\x01\x00" * (16000 * seconds))
            split = "dev" if recording_id in DEV_IDS else "test"
            speaker = "same-person" if cross_split_speaker else f"person-{split}"
            (rttm / split / f"{recording_id}.rttm").write_text(
                f"SPEAKER {recording_id} 1 0 0.5 <NA> <NA> ignored-{split} <NA> <NA>\n"
                f"SPEAKER {recording_id} 1 0.5 1.0 <NA> <NA> {speaker} <NA> <NA>\n"
                f"SPEAKER {recording_id} 1 1.5 1.0 <NA> <NA> outside-{split} <NA> <NA>\n",
                encoding="utf-8",
            )
        return audio, rttm

    def run_cli(self, audio, rttm, output, *extra):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--audio-dir", str(audio), "--rttm-root", str(rttm), "--output", str(output), *extra],
            capture_output=True, text=True,
        )

    def test_prepares_audio_truth_manifest_and_prediction_directories(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            audio, rttm = self.make_inputs(root)
            output = root / "prepared"
            completed = self.run_cli(audio, rttm, output, "--seconds", "1")
            self.assertEqual(completed.returncode, 0, completed.stderr)
            manifest = json.loads((output / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual([item["id"] for item in manifest], list(DEV_IDS + TEST_IDS))
            self.assertEqual(manifest[0], {
                "id": "ES2011a", "group": "ES2011", "split": "dev",
                "truth": "truth/ES2011a.rttm", "predictions": "predictions/ES2011a",
            })
            self.assertEqual(manifest[3]["group"], "IB4001")
            self.assertTrue((output / "predictions").is_dir())
            with wave.open(str(output / "wav" / "ES2011a.wav"), "rb") as prepared:
                self.assertEqual(prepared.getparams().nframes, 16000)
                self.assertEqual(prepared.getparams().framerate, 16000)
            truth = (output / "truth" / "ES2011a.rttm").read_text(encoding="utf-8")
            self.assertIn("0.500000 0.500000", truth)
            self.assertNotIn("person-dev", truth)
            self.assertNotIn("outside", truth)

    def test_rejects_cross_split_identity_and_does_not_create_output(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            audio, rttm = self.make_inputs(root, cross_split_speaker=True)
            output = root / "prepared"
            completed = self.run_cli(audio, rttm, output, "--seconds", "1")
            self.assertEqual(completed.returncode, 2)
            self.assertFalse(output.exists())
            self.assertIn("same speaker", completed.stderr)
            self.assertNotIn("same-person", completed.stderr)

    def test_missing_input_fails_without_touching_audio_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            audio, rttm = self.make_inputs(root)
            (audio / "IS1008a.Mix-Headset.wav").unlink()
            output = root / "prepared"
            completed = self.run_cli(audio, rttm, output, "--seconds", "1")
            self.assertEqual(completed.returncode, 2)
            self.assertFalse(output.exists())
            self.assertEqual(sorted(path.name for path in audio.iterdir()), sorted(
                [f"{recording_id}.Mix-Headset.wav" for recording_id in DEV_IDS + TEST_IDS if recording_id not in ("ES2011a", "IS1008a")]
                + ["ES2011a.download"]
            ))


if __name__ == "__main__":
    unittest.main()
