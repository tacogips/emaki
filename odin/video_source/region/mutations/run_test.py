import subprocess
import unittest
from unittest.mock import patch

import run

import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "scripts"))
import raven_home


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
            with tempfile.TemporaryDirectory(dir=raven_home.output_dir()) as tmp:
                with patch("subprocess.run", side_effect=[failure]), patch.object(run, "verdict") as verdict:
                    with self.assertRaises((ValueError, subprocess.TimeoutExpired)):
                        run.exercise(Path(tmp), StringIO(), run.inputs(), "debug", "bind", run.FIXTURE)
                    verdict.assert_not_called()

    def test_mutant_failure_restores_and_rechecks_pristine_source(self):
        from io import StringIO
        import tempfile
        from pathlib import Path

        with tempfile.TemporaryDirectory(dir=raven_home.output_dir()) as tmp:
            root = Path(tmp)
            snapshots = []
            def execute(cwd, log, cmd):
                if cmd[0] == "odin":
                    Path(next(arg[5:] for arg in cmd if isinstance(arg, str) and arg.startswith("-out:"))).touch()
                return subprocess.CompletedProcess(cmd, 0, "", "")

            def verdict(result, binary, trace, case):
                source = (root / "debug/bind" / run.DECISIONS.relative_to(run.ROOT) /
                          "region.odin").read_bytes()
                snapshots.append(source)
                if case == "bind":
                    raise ValueError("mutant replay failed")

            original = (run.DECISIONS / "region.odin").read_bytes()
            with patch.object(run, "execute", side_effect=execute), patch.object(run, "verdict", side_effect=verdict):
                with self.assertRaisesRegex(ValueError, "mutant replay failed"):
                    run.exercise(root, StringIO(), run.inputs(), "debug", "bind", run.FIXTURE)
            self.assertEqual(len(snapshots), 3)
            self.assertEqual(snapshots[0], original)
            self.assertNotEqual(snapshots[1], original)
            self.assertEqual(snapshots[2], original)


if __name__ == "__main__":
    unittest.main()
