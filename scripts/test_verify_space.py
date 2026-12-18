import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import verify_space as suite


class SpaceSuite(unittest.TestCase):
    @patch.object(suite.subprocess, "run")
    def test_rejects_failed_or_malformed_reports(self, run):
        for stdout in ('', '{}', 'null', '{"passed":false}', '{"passed":"true"}',
                       '{"passed":1}', '{"passed":true,"log":"missing"}'):
            run.return_value.stdout = stdout
            with self.subTest(stdout=stdout), self.assertRaises(ValueError):
                suite.run_gate("space-core", "prove", {})
        run.side_effect = subprocess.CalledProcessError(1, "verify")
        with self.assertRaises(subprocess.CalledProcessError):
            suite.run_gate("space-core", "verify", {})
        self.assertTrue(run.call_args.kwargs["check"])

    @patch.object(suite.subprocess, "run")
    def test_proof_and_verification_use_distinct_logs(self, run):
        with suite.scratch_run() as scratch:
            base = Path(scratch) / ".raven"
            base.mkdir()
            log = base / "space-core-prove.log"
            log.write_text("proof")
            run.return_value.stdout = json.dumps(dict(passed=True, log=str(log)))
            with patch.object(suite, "Path", side_effect=lambda p: Path(scratch) / p):
                suite.run_gate("space-core", "prove", {})
                self.assertIn("--prove", run.call_args.args[0])
                (base / "space-core-verify.log").write_text("verify")
                with self.assertRaises(ValueError):
                    suite.run_gate("space-core", "verify", {})
                self.assertNotIn("--prove", run.call_args.args[0])

    @patch.object(suite.subprocess, "run")
    @patch.object(suite, "run_gate")
    def test_order_and_failure_propagation(self, gate, run):
        suite.main()
        self.assertEqual([call.args[:2] for call in gate.call_args_list],
                         [(w, p) for w in ("space-core", "space-editor", "space-paint")
                          for p in ("prove", "verify")])
        gate.reset_mock()
        gate.side_effect = ValueError("proof failed")
        with self.assertRaises(ValueError):
            suite.main()
        gate.assert_called_once()


if __name__ == "__main__":
    unittest.main()
