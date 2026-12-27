"""Evidence controls for the lifecycle command runner, not lifecycle proof."""
import json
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

class LifecycleEvidenceControls(unittest.TestCase):
    """Synthetic evidence for audit(). Trace content is irrelevant here; identity and length are not."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.work = self.root / "work"
        self.work.mkdir()
        (self.root / verify_lifecycle.PAUSED).parent.mkdir(parents=True)
        patcher = patch.object(verify_lifecycle, "ROOT", self.root)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.entries = [self.trace(self.work / f"directed_{name}_0.itf.json", size)
                        for name, size in verify_lifecycle.LENGTHS.items()]
        for seed in verify_lifecycle.SEEDS:
            self.entries += [self.trace(self.work / f"random_{seed}_{i}.itf.json", verify_lifecycle.RANDOM_LENGTH)
                             for i in range(verify_lifecycle.RANDOM_TRACES)]
        self.entries.append(self.trace(self.root / verify_lifecycle.PAUSED, verify_lifecycle.PAUSED_LENGTH))

    def trace(self, path, size):
        path.write_text(json.dumps({"states": [{}] * size}))
        return {"path": str(path), "states": size}

    def record(self, entries=None, argv=None, exit=0, output=None):
        entries = self.entries if entries is None else entries
        paths = [entry["path"] for entry in entries]
        (self.work / "manifest.json").write_text(json.dumps(entries))
        (self.work / "replay-none.json").write_text(json.dumps({
            "argv": [str(self.work / "runner-none"), *(paths if argv is None else argv)], "exit": exit,
            "output": output if output is not None else
            f"Replayed {len(paths)} traces (video_source) leaks=0 bad_frees=0\n"}))

    def rejected(self, message):
        with self.assertRaisesRegex(ValueError, message):
            verify_lifecycle.audit(self.work, ["none"])

    def test_accepts_the_declared_inputs_and_a_longer_declared_witness(self):
        self.record()
        traces, states = verify_lifecycle.audit(self.work, ["none"])
        self.assertEqual(traces, len(self.entries))
        longer = dict(verify_lifecycle.LENGTHS, discardTest=verify_lifecycle.LENGTHS["discardTest"] + 3)
        with patch.object(verify_lifecycle, "LENGTHS", longer):
            self.entries[0] = self.trace(Path(self.entries[0]["path"]), longer["discardTest"])
            self.record()
            self.assertEqual(verify_lifecycle.audit(self.work, ["none"]), (traces, states + 3))

    def test_duplicate_in_place_of_another_is_rejected(self):
        first = len(verify_lifecycle.LENGTHS)
        substituted = self.entries[:]
        substituted[first + 1] = substituted[first]  # same seed, length and count
        self.record(argv=[entry["path"] for entry in substituted])
        self.rejected("arguments differ")
        self.record(substituted)
        self.rejected("duplicate trace")

    def test_omission_and_truncation_are_rejected(self):
        self.record(self.entries[1:])
        self.rejected("declared inputs")
        self.record(argv=[entry["path"] for entry in self.entries[:-1]])
        self.rejected("arguments differ")
        self.record()
        self.trace(Path(self.entries[1]["path"]), self.entries[1]["states"] - 1)
        self.rejected("truncated or malformed")

    def test_status_and_complete_output_are_compared(self):
        self.record(exit=1)
        self.rejected("status or output")
        self.record(output=f"Replayed {len(self.entries)} traces (video_source) leaks=1 bad_frees=0")
        self.rejected("status or output")


if __name__ == "__main__":
    unittest.main()
