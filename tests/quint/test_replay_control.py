"""A failing replay is evidence only for one isolated, deliberate mismatch."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import replay_control

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home


class ReplayControl(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=raven_home.output_dir())
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.source = self.root / "submitOnceTest.itf.json"
        self.source.write_text(json.dumps({"states": [{}] * 7 + [{"issued": {"#bigint": "2"}}]}))
        self.clean = subprocess.CompletedProcess([], 0, "Replayed 1 traces (terminal) leaks=0 bad_frees=0\n")
        probe = self.root / "counter-control.json"
        self.diagnostic = f"""{probe} step 7 action submit kind STATE_MISMATCH
  trace: source=odin/terminal/terminal.qnt state_index=7
  action: Action{{op = "submit", input = [3]}}
  detail: implementation state differs from the model
  field issued: expected 3 actual 2
  replay: {self.root / 'replay'} {probe}
"""
        self.mismatch = subprocess.CompletedProcess([], 1, self.diagnostic)

    def test_round_trip(self):
        original = self.source.read_bytes()
        with patch("replay_control.subprocess.run", side_effect=[self.clean, self.mismatch, self.clean]):
            replay_control.verify(self.root, "terminal")
        self.assertEqual(self.source.read_bytes(), original)
        self.assertEqual((self.root / "counter-control.json").read_bytes(), original)

    def test_broken_original_or_restored(self):
        for i in (0, 2):
            results = [self.clean, self.mismatch, self.clean]
            results[i] = self.mismatch
            with self.subTest(stage=i), patch("replay_control.subprocess.run", side_effect=results) as run:
                with self.assertRaises(ValueError):
                    replay_control.verify(self.root, "terminal")
                self.assertEqual(run.call_count, i + 1)

    def test_unrelated_failure(self):
        for status, output in [
            (0, self.diagnostic), (-9, self.diagnostic), (1, "timeout"),
            (1, self.diagnostic.replace("actual 2", "actual 1")),
            (1, self.diagnostic.replace("state_index=7", "state_index=6")),
            (1, self.diagnostic + "unexpected allocator failure\n"),
            (1, self.diagnostic + "field extra: expected 0 actual 1\n"),
        ]:
            result = subprocess.CompletedProcess([], status, output)
            with self.subTest(result=result), patch("replay_control.subprocess.run", side_effect=[self.clean, result, self.clean]):
                with self.assertRaises(ValueError):
                    replay_control.verify(self.root, "terminal")


if __name__ == "__main__":
    unittest.main()
