"""Controls for mutation runner evidence, independent of native hardware."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import verify_mutations
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402


class MutationEvidenceTests(unittest.TestCase):
    def test_success_records_both_command_statuses_and_output(self):
        results = [subprocess.CompletedProcess([], 0, b"", b""),
                   subprocess.CompletedProcess([], 0, b"observed\n", b"")]
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                verify_mutations.subprocess, "run", side_effect=results) as run:
            work = Path(tmp)
            self.assertEqual(verify_mutations.observe(work, "refs", "baseline"), "observed\n")
            for step in ("build", "observe"):
                self.assertEqual((work / f"baseline-{step}.status").read_text(), "exit 0\n")
            self.assertEqual((work / "baseline-observe.out").read_bytes(), b"observed\n")
            self.assertTrue(all(call.kwargs["timeout"] == check_jobs.TIMEOUT for call in run.call_args_list))

    def test_nonzero_cannot_be_a_successful_observation(self):
        result = subprocess.CompletedProcess([], 7, b"partial", b"error")
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                verify_mutations.subprocess, "run", return_value=result):
            work = Path(tmp)
            with self.assertRaises(subprocess.CalledProcessError):
                verify_mutations.observe(work, "refs", "changed")
            self.assertEqual((work / "changed-build.status").read_text(), "exit 7\n")
            self.assertEqual((work / "changed-build.out").read_bytes(), b"partial")
            self.assertEqual((work / "changed-build.err").read_bytes(), b"error")
            self.assertFalse((work / "changed-observe.status").exists())

    def test_timeout_preserves_partial_output_and_is_not_a_pass(self):
        timeout = subprocess.TimeoutExpired(["odin"], 300, output=b"partial", stderr=b"error")
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                verify_mutations.subprocess, "run", side_effect=timeout):
            work = Path(tmp)
            with self.assertRaises(subprocess.TimeoutExpired):
                verify_mutations.observe(work, "refs", "changed")
            self.assertEqual((work / "changed-build.status").read_text(), f"timeout after {check_jobs.TIMEOUT} seconds\n")
            self.assertEqual((work / "changed-build.out").read_bytes(), b"partial")
            self.assertEqual((work / "changed-build.err").read_bytes(), b"error")

    def test_missing_executable_records_launch_failure_and_stops(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                verify_mutations.subprocess, "run", side_effect=FileNotFoundError("missing tool")):
            work = Path(tmp)
            with self.assertRaises(FileNotFoundError):
                verify_mutations.observe(work, "refs", "changed")
            self.assertEqual((work / "changed-build.status").read_text(), "launch failed\n")
            self.assertEqual((work / "changed-build.out").read_bytes(), b"")
            self.assertEqual((work / "changed-build.err").read_text(), "launch failed: missing tool\n")
            self.assertFalse((work / "changed-observe.status").exists())

class MutationIsolationTests(unittest.TestCase):
    def run_case(self, outputs):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "source"
            target = root / "odin" / "example.odin"
            target.parent.mkdir(parents=True)
            target.write_text("before\n")
            work = Path(tmp) / "work"
            work.mkdir()
            case = {"example": ("example.odin", "before", "after", "case 1 value", "old", "new")}
            observations = []

            def observe(copy, key, stage):
                observations.append((stage, (copy / "odin" / "example.odin").read_text()))
                result = next(outputs)
                if isinstance(result, Exception):
                    raise result
                return result

            with patch.object(verify_mutations, "ROOT", root), patch.object(
                    verify_mutations, "CASES", case), patch.object(
                    verify_mutations, "observe", side_effect=observe):
                try:
                    verify_mutations.verify(work)
                finally:
                    self.assertEqual(target.read_text(), "before\n")
                    self.assertEqual((work / "example" / "odin" / "example.odin").read_text(), "before\n")
            return observations

    def test_exact_discrepancy_and_restored_baseline_are_required(self):
        observations = self.run_case(iter(["case 1 value old\n", "case 1 value new\n", "case 1 value old\n"]))
        self.assertEqual(observations, [("baseline", "before\n"), ("changed", "after\n"),
                                        ("restored", "before\n")])
        with self.assertRaises(ValueError):
            self.run_case(iter(["case 1 value old\n", "case 1 value unrelated\n", "case 1 value old\n"]))
        with self.assertRaises(ValueError):
            self.run_case(iter(["case 1 value old\n", "case 1 value new\n", "case 1 value wrong\n"]))

    def test_failed_changed_observation_restores_source(self):
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_case(iter(["case 1 value old\n", subprocess.CalledProcessError(1, "observe")]))


if __name__ == "__main__":
    unittest.main()
