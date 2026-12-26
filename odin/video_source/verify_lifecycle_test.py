"""Evidence controls for the lifecycle command runner, not lifecycle proof."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import verify_lifecycle
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402


class LifecycleRunnerControls(unittest.TestCase):
    def test_success_and_unexpected_exit_are_recorded(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            for status in (0, 7):
                result = subprocess.CompletedProcess(["tool"], status, b"output\n", b"error\n")
                with self.subTest(status=status), patch.object(verify_lifecycle.subprocess, "run", return_value=result):
                    if status:
                        with self.assertRaises(ValueError):
                            verify_lifecycle.run(work, "run", ["tool"])
                    else:
                        self.assertEqual(verify_lifecycle.run(work, "run", ["tool"]), "output\nerror\n")
                    self.assertEqual((work / "run.log").read_text(),
                                     f"tool\noutput\nerror\n\nexit={status}\n")

    def test_timeout_preserves_partial_output_and_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            timeout = subprocess.TimeoutExpired(["tool"], 900, output=b"partial\n", stderr=b"diagnostic\n")
            with patch.object(verify_lifecycle.subprocess, "run", side_effect=timeout):
                with self.assertRaises(subprocess.TimeoutExpired):
                    verify_lifecycle.run(work, "timeout", ["tool"])
            self.assertEqual((work / "timeout.log").read_text(),
                             "tool\npartial\ndiagnostic\n\ntimeout after " + str(check_jobs.TIMEOUT) + " seconds\n")

    def test_missing_executable_is_recorded_and_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            with patch.object(verify_lifecycle.subprocess, "run", side_effect=FileNotFoundError("missing tool")):
                with self.assertRaises(FileNotFoundError):
                    verify_lifecycle.run(work, "launch", ["tool"])
            self.assertEqual((work / "launch.log").read_text(),
                             "tool\nlaunch failed: missing tool\n")

class LifecycleTraceControls(unittest.TestCase):
    def test_missing_directed_trace_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaisesRegex(ValueError, "missing directed traces"):
                verify_lifecycle.validate(Path(tmp))

    def test_truncated_directed_trace_is_rejected(self):
        import json
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            (work / "directed_case_0.itf.json").write_text(json.dumps({"states": [{"op": "init"}]}))
            with patch.object(verify_lifecycle, "LENGTHS", {"case": 2}), \
                 patch.object(verify_lifecycle, "SEEDS", ()):
                with self.assertRaisesRegex(ValueError, "truncated or malformed"):
                    verify_lifecycle.validate(work)

    def test_duplicate_directed_trace_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            for index in (0, 1):
                (work / f"directed_case_{index}.itf.json").write_text("{}")
            with patch.object(verify_lifecycle, "LENGTHS", {"case": 2}):
                with self.assertRaises(ValueError):
                    verify_lifecycle.validate(work)


if __name__ == "__main__":
    unittest.main()
