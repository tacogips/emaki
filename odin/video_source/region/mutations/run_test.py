import subprocess
import unittest
from unittest.mock import patch

import run


class Controls(unittest.TestCase):
    def test_exact_comparator_only(self):
        failure = ('skip.json step 3 action encode kind STATE_MISMATCH\n'
                   '  trace: source=skip.qnt state_index=3\n'
                   '  action: Action{op = "encode", allowed = true}\n'
                   '  detail: implementation state differs from the model\n'
                   '  field bound: expected false actual true\n'
                   '  replay: runner skip.json\n')
        def verdict(code=1, out="", err=failure, case="bind"):
            run.verdict(subprocess.CompletedProcess([], code, out, err), "runner", "skip.json", case)

        verdict()
        verdict(0, run.PASS, "", None)
        for status in (0, 2, -9, 124):
            with self.assertRaises(ValueError):
                verdict(status)
        for bad in ("", "compile failed", failure*2, failure+"warning\n",
                    failure.replace("bound", "cancel"), failure.replace("step 3", "step 2"),
                    failure.replace("skip.json", "other.json"), failure.replace("true", "false"),
                    failure.replace("STATE_MISMATCH", "DECODE")):
            with self.assertRaises(ValueError):
                verdict(err=bad)
        with self.assertRaises(ValueError):
            verdict(out="unrelated")
        with self.assertRaises(ValueError):
            verdict(case=None)
        with self.assertRaises(ValueError):
            verdict(0, run.PASS.replace("leaks=0", "leaks=1"), "", None)

    def test_failed_build_and_timeout_never_reach_verdict(self):
        from io import StringIO
        import tempfile
        from pathlib import Path
        for failure in (subprocess.CompletedProcess([], 1, "", "compiler error"),
                        subprocess.TimeoutExpired("odin", 120)):
            with tempfile.TemporaryDirectory(dir=run.ROOT / ".raven") as tmp:
                with patch("subprocess.run", side_effect=[failure]), patch.object(run, "verdict") as verdict:
                    with self.assertRaises((ValueError, subprocess.TimeoutExpired)):
                        run.exercise(Path(tmp), StringIO(), run.inputs(), "debug", "bind", run.FIXTURE)
                    verdict.assert_not_called()


if __name__ == "__main__":
    unittest.main()
