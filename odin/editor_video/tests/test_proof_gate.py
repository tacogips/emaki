"""Failures in proof setup must never count as an expected mutant."""
import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home

STAGE = Path(__file__).resolve().parents[1] / "verify_proofs.py"
spec = importlib.util.spec_from_file_location("proof_stage", STAGE)
stage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(stage)


class ProofGate(unittest.TestCase):
    def test_only_target_failure_counts(self):
        path = Path("Publication.lean")
        msg = ("Publication.lean:9:72: error: Tactic `decide` proved that the proposition\n"
               "  publication true true true false = true ↔ false\nis false\n")
        stage.check_mutation(subprocess.CompletedProcess([], 1, msg), path, 9)
        for code, output in [(0, msg), (-9, msg), (1, "error: failed to import Std"),
                             (1, msg.replace(":9:", ":8:")), (1, msg + "error: broken setup\n"),
                             (1, msg.replace("true false", "true true"))]:
            with self.subTest(code=code, output=output), self.assertRaises(RuntimeError):
                stage.check_mutation(subprocess.CompletedProcess([], code, output), path, 9)

    @patch.object(stage, "prove", side_effect=RuntimeError("baseline failed"))
    @patch.object(stage, "check_mutation")
    def test_failed_baseline_stops_before_mutation(self, mutation, prove):
        with stage.tempfile.TemporaryDirectory(dir=raven_home.output_dir()) as tmp:
            patcher = patch.object(stage.tempfile, "mkdtemp", return_value=tmp)
            patcher.start()
            self.addCleanup(patcher.stop)
            with self.assertRaisesRegex(RuntimeError, "baseline failed"):
                stage.run()
            mutation.assert_not_called()


if __name__ == "__main__":
    unittest.main()
