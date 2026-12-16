#!/usr/bin/env python3
"""Negative controls for fresh evidence and subprocess validation."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from check import Gate

CHECK = Path(__file__).with_name("check.py")


class PreflightNegativeControls(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="video-preflight-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def run_check(self, value, check=CHECK):
        env = os.environ.copy()
        env.pop("RIELA_VIDEO_EVIDENCE", None)
        if value is not None:
            env["RIELA_VIDEO_EVIDENCE"] = str(value)
        return subprocess.run([sys.executable, "-B", str(check)], env=env,
                              cwd=self.root, capture_output=True, text=True,
                              timeout=15, check=False)

    def assert_rejected(self, value, diagnostic):
        result = self.run_check(value)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(diagnostic, result.stderr)
        if value is not None and Path(value).is_absolute() and Path(value).is_dir():
            self.assertFalse((Path(value) / "manifest.json").exists())
        return result

    def test_unset_and_relative_evidence_are_rejected(self):
        for value in (None, "relative"):
            with self.subTest(value=value):
                self.assert_rejected(value, "existing empty absolute directory")

    def test_missing_and_file_evidence_are_rejected(self):
        file_path = self.root / "file"
        file_path.write_text("existing", encoding="utf-8")
        for value in (self.root / "missing", file_path):
            with self.subTest(value=value):
                self.assert_rejected(value, "existing empty absolute directory")

    def test_nonempty_directory_is_not_modified(self):
        evidence = self.root / "nonempty"
        evidence.mkdir()
        marker = evidence / "marker"
        marker.write_text("preserve", encoding="utf-8")
        self.assert_rejected(evidence, "existing empty absolute directory")
        self.assertEqual(marker.read_text(encoding="utf-8"), "preserve")
        self.assertEqual([p.name for p in evidence.iterdir()], ["marker"])

    def test_symlink_directory_is_not_a_fresh_destination(self):
        target = self.root / "empty"
        target.mkdir()
        link = self.root / "alias"
        link.symlink_to(target)
        self.assert_rejected(link, "existing empty absolute directory")
        self.assertEqual(list(target.iterdir()), [])

    def test_exit_and_output_are_both_required(self):
        gate = Gate(self.root, os.environ.copy())
        for code, message, error in ((0, "partial", ValueError),
                                     (1, "matched", subprocess.CalledProcessError)):
            with self.subTest(code=code), self.assertRaises(error):
                gate.run("vectors", [sys.executable, "-B", "-c",
                         f"print({message!r}); raise SystemExit({code})"], "matched")
        self.assertFalse((self.root / "manifest.json").exists())

    def test_partial_stages_never_publish(self):
        gate = Gate(self.root, os.environ.copy())
        with patch.object(gate, "logic"), patch.object(gate, "run"), patch.object(gate, "runtime"):
            with self.assertRaisesRegex(ValueError, "incomplete stage coverage"):
                gate.verify()
        self.assertFalse((self.root / "manifest.json").exists())

    def test_launch_failure_and_timeout_are_logged_and_rejected(self):
        gate = Gate(self.root, os.environ.copy())
        with self.assertRaises(OSError):
            gate.run("launch", [str(self.root / "missing-executable")])
        self.assertIn("exit=launch-failed", (self.root / "launch.log").read_text())
        timeout = subprocess.TimeoutExpired(["fake"], 1, output=b"partial output", stderr=b"partial error")
        with patch("check.subprocess.run", side_effect=timeout):
            with self.assertRaises(subprocess.TimeoutExpired):
                gate.run("timeout", ["fake"], timeout=1)
        log = (self.root / "timeout.log").read_text()
        for expected in ("partial output", "partial error", "exit=timeout"):
            self.assertIn(expected, log)
        self.assertFalse((self.root / "manifest.json").exists())

    def test_existing_manifest_is_not_overwritten(self):
        evidence = self.root / "existing-manifest"
        evidence.mkdir()
        manifest = evidence / "manifest.json"
        content = '{"complete": false, "reason": "prior run"}\n'
        manifest.write_text(content, encoding="utf-8")
        result = self.run_check(evidence)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("existing empty absolute directory", result.stderr)
        self.assertEqual(manifest.read_text(encoding="utf-8"), content)
        self.assertEqual([p.name for p in evidence.iterdir()], ["manifest.json"])

    def test_isolated_checkout_reports_every_missing_stage(self):
        package = self.root / "checkout" / "odin" / "video_source"
        package.mkdir(parents=True)
        check = package / "check.py"
        check.write_bytes(CHECK.read_bytes())
        evidence = self.root / "evidence"
        evidence.mkdir()
        result = self.run_check(evidence, check)
        self.assertEqual(result.returncode, 1, result.stderr)
        for stage in ("lean", "vectors", "quint", "replay", "debug", "speed",
                      "deps", "native", "mutations", "benchmark"):
            with self.subTest(stage=stage):
                self.assertIn(f"FAIL {stage}:", result.stderr)
        self.assertIn("verification harness is incomplete", result.stderr)
        self.assertEqual(list(evidence.iterdir()), [])

    def test_placeholder_inputs_cannot_pass_as_evidence(self):
        # Run a copy rooted in an isolated tree so this control remains valid
        # as real implementation files are added to the checkout.
        package = self.root / "checkout" / "odin" / "video_source"
        package.mkdir(parents=True)
        check = package / "check.py"
        check.write_bytes(CHECK.read_bytes())
        for name in ("proofs/Verified.lean", "proofs/Oracle.lean",
                     "lifecycle.qnt", "deps.py"):
            path = package / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        for name in ("vectors", "replay", "decisions", "native", "mutations", "benchmark"):
            (package / name).mkdir()
        evidence = self.root / "evidence"
        evidence.mkdir()
        result = self.run_check(evidence, check)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("verification harness is incomplete", result.stderr)
        for stage in ("lean", "vectors", "quint", "replay", "debug", "speed",
                      "deps", "native", "mutations", "benchmark"):
            with self.subTest(stage=stage):
                self.assertNotIn(f"FAIL {stage}:", result.stderr)
        self.assertEqual(list(evidence.iterdir()), [])

    def test_wrong_input_types_are_reported(self):
        package = self.root / "checkout" / "odin" / "video_source"
        package.mkdir(parents=True)
        check = package / "check.py"
        check.write_bytes(CHECK.read_bytes())
        (package / "proofs" / "Verified.lean").mkdir(parents=True)
        (package / "proofs" / "Oracle.lean").mkdir()
        (package / "vectors").touch()
        evidence = self.root / "evidence"
        evidence.mkdir()
        result = self.run_check(evidence, check)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("FAIL lean:", result.stderr)
        self.assertIn("FAIL vectors:", result.stderr)
        self.assertEqual(list(evidence.iterdir()), [])

    def test_dangling_stage_links_and_evidence_are_rejected(self):
        package = self.root / "checkout" / "odin" / "video_source"
        package.mkdir(parents=True)
        check = package / "check.py"
        check.write_bytes(CHECK.read_bytes())
        (package / "proofs").mkdir()
        (package / "proofs" / "Oracle.lean").symlink_to(self.root / "absent-file")
        (package / "vectors").symlink_to(self.root / "absent-directory")
        evidence = self.root / "evidence"
        evidence.mkdir()
        result = self.run_check(evidence, check)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("FAIL lean:", result.stderr)
        self.assertIn("FAIL vectors:", result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        self.assertEqual(list(evidence.iterdir()), [])

        dangling = self.root / "dangling-evidence"
        dangling.symlink_to(self.root / "absent-evidence")
        result = self.run_check(dangling, check)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("existing empty absolute directory", result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        self.assertFalse((self.root / "absent-evidence").exists())


if __name__ == "__main__":
    unittest.main()
