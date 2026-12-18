import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import verify_space as suite


class SpaceSuite(unittest.TestCase):
    def setUp(self):
        scratch = suite.scratch_run()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.base = self.root / ".raven"
        self.base.mkdir()
        self.proof = self.base / "space-core-prove.log"
        self.verify = self.base / "space-core-verify.log"
        root = patch.object(suite, "ROOT", self.root)
        root.start()
        self.addCleanup(root.stop)

    @patch.object(suite, "command")
    def test_rejects_failed_or_malformed_reports(self, run):
        for stdout in ('', '{}', 'null', '{"passed":false}', '{"passed":"true"}',
                       '{"passed":1}', '{"passed":true}', '{"passed":true,"log":null}'):
            run.return_value.stdout = stdout
            with self.subTest(stdout=stdout), self.assertRaises(ValueError):
                suite.run_gate("space-core", "prove", {})

    @patch.object(suite, "command")
    def test_evidence_must_be_fresh_nonempty_and_specific(self, run):
        self.proof.write_text("old proof")
        run.return_value.stdout = json.dumps(dict(passed=True, log=str(self.proof)))
        for phase in ("prove", "verify"):
            with self.assertRaises(ValueError):
                suite.run_gate("space-core", phase, {})
        def emit(log, body):
            log.write_text(body)
            return subprocess.CompletedProcess([], 0, json.dumps(dict(passed=True, log=str(log))))
        run.side_effect = lambda *args: emit(self.verify, "")
        with self.assertRaises(ValueError):
            suite.run_gate("space-core", "verify", {})
        def wrong(*args):
            self.verify.write_text("verification")
            return emit(self.proof, "not verification")
        run.side_effect = wrong
        with self.assertRaisesRegex(ValueError, "wrong evidence"):
            suite.run_gate("space-core", "verify", {})
        for phase, log in (("prove", self.proof), ("verify", self.verify)):
            log.unlink()
            run.side_effect = lambda *args: emit(log, "new evidence")
            suite.run_gate("space-core", phase, {})
            self.assertEqual("--prove" in run.call_args.args[0], phase == "prove")

    @patch("builtins.print")
    @patch.object(suite.subprocess, "run")
    @patch.object(suite, "run_gate")
    def test_order_and_failure_propagation(self, gate, run, output):
        events = []
        def launch(cmd, **kwargs):
            self.assertEqual(kwargs["cwd"], self.root)
            self.assertTrue(kwargs["check"])
            env = kwargs["env"]
            self.assertEqual(env["MISE_JOBS"], "1")
            self.assertEqual(env["TMPDIR"], env["TEMP"])
            self.assertEqual(env["TMPDIR"], env["TMP"])
            self.assertTrue(Path(env["TMP"]).is_dir())
            events.append(cmd[-1])
            return subprocess.CompletedProcess(cmd, 0, "", "Ran 3 tests in 0.1s\nOK\n")
        run.side_effect = launch
        gate.side_effect = lambda w, p, env: events.append((w, p))
        suite.main()
        self.assertEqual(events, [item for w in ("space-core", "space-editor", "space-paint")
                                 for item in (f".riela/workflows/{w}/test_verify.py",
                                              (w, "prove"), (w, "verify"))])
        gate.reset_mock()
        run.side_effect = subprocess.CalledProcessError(1, "test")
        with self.assertRaises(subprocess.CalledProcessError):
            suite.main()
        gate.assert_not_called()
        run.side_effect = None
        run.return_value = subprocess.CompletedProcess([], 0, "", "Ran 0 tests in 0s\nOK\n")
        with self.assertRaises(ValueError):
            suite.main()
        gate.assert_not_called()
        run.side_effect = launch
        gate.side_effect = ValueError("proof failed")
        with self.assertRaises(ValueError):
            suite.main()
        gate.assert_called_once()


if __name__ == "__main__":
    unittest.main()
