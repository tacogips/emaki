"""Regression checks for evidence bookkeeping; no compiler or cache claims."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("cache_check", ROOT / "odin/markup_cache/check.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class EvidenceTest(unittest.TestCase):
    def test_expected_failure_requires_nonzero_normal_exit(self):
        with tempfile.TemporaryDirectory(prefix="command-test-", dir=ROOT / ".raven") as tmp:
            log = Path(tmp) / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate.subprocess, "run") as runner:
                runner.return_value = subprocess.CompletedProcess(["mutant"], 0, "")
                with self.assertRaises(gate.Gate):
                    gate.run("mutant", expect=None)
                runner.return_value = subprocess.CompletedProcess(["mutant"], -9, "")
                with self.assertRaises(gate.Gate):
                    gate.run("mutant", expect=None)
                runner.return_value = subprocess.CompletedProcess(["mutant"], 1, "detected")
                self.assertEqual(gate.run("mutant", expect=None).returncode, 1)
                self.assertEqual([c["status"] for c in gate.COMMANDS], [1])

    def test_sections_and_stale_completion(self):
        with tempfile.TemporaryDirectory(prefix="evidence-test-", dir=ROOT / ".raven") as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            log.write_text("=== stage first ===\n$ true\nexit 0\n=== stage first: PASSED ===\n")
            groups = {"one": ("first",), "two": ("second",)}
            with patch.object(gate, "LOG", log), patch.object(gate, "EVIDENCE_GROUPS", groups), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                (dest / "complete.json").write_text("stale")
                gate.write_evidence()
                self.assertTrue((dest / "one.log").read_text().endswith("PASS one\n"))
                self.assertTrue((dest / "two.log").read_text().endswith("INCOMPLETE two\n"))
                self.assertFalse((dest / "complete.json").exists())
                gate.RESULTS["second"] = "PASSED"
                gate.write_evidence()
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "two.log").read_text().endswith("INCOMPLETE two\n"))
                with log.open("a") as f:
                    f.write("=== stage second ===\n$ true\nexit 0\n=== stage second: PASSED ===\n")
                gate.write_evidence()
                self.assertEqual(json.loads((dest / "complete.json").read_text()), {"passed": True, "skipped": []})
                self.assertTrue((dest / "two.log").read_text().endswith("PASS two\n"))
                log.write_text("=== stage first ===\n$ false\nexit 1\n=== stage first: FAILED ===\n"
                               "=== stage second ===\n$ true\nexit 0\n=== stage second: PASSED ===\n")
                gate.write_evidence()
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"))

    def test_pass_marker_without_successful_command_is_incomplete(self):
        with tempfile.TemporaryDirectory(prefix="evidence-empty-", dir=ROOT / ".raven") as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                for body in ("", "$ mutant\nexit 1\n", "exit 0\n", "$ command\n"):
                    log.write_text("=== stage first ===\n" + body + "=== stage first: PASSED ===\n")
                    (dest / "complete.json").write_text("stale")
                    gate.write_evidence()
                    self.assertFalse((dest / "complete.json").exists(), body)
                    self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"), body)

    def test_interrupted_and_unstarted_commands_are_recorded(self):
        with tempfile.TemporaryDirectory(prefix="command-errors-", dir=ROOT / ".raven") as tmp:
            log = Path(tmp) / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate.subprocess, "run") as runner:
                runner.side_effect = subprocess.TimeoutExpired(["slow"], 3, output=b"partial output")
                with self.assertRaises(gate.Gate):
                    gate.run("slow", timeout=3)
                runner.side_effect = OSError("cannot start")
                with self.assertRaises(gate.Gate):
                    gate.run("missing")
                text = log.read_text()
                self.assertIn("partial output\nexit timeout after 3s\n", text)
                self.assertIn("exit not started: cannot start\n", text)
                self.assertEqual(gate.COMMANDS, [])


if __name__ == "__main__":
    unittest.main()
