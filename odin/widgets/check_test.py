"""Negative controls for the incomplete evidence gate, without invoking verification."""
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


spec = importlib.util.spec_from_file_location("widget_check", Path(__file__).with_name("check.py"))
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class EvidenceGateTest(unittest.TestCase):
    def run_gate(self, value):
        env = {} if value is None else {"RIELA_WIDGET_EVIDENCE": str(value)}
        error = io.StringIO()
        with mock.patch.dict(os.environ, env, clear=True), contextlib.redirect_stderr(error):
            status = check.main()
        return status, error.getvalue()

    def test_rejects_missing_relative_non_directory_and_nonempty(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "existing").write_text("keep")
            for value in (None, "relative", root / "missing", root / "existing", root):
                with self.subTest(value=value):
                    status, diagnostic = self.run_gate(value)
                    self.assertNotEqual(status, 0)
                    self.assertIn("FAIL:", diagnostic)
            self.assertEqual((root / "existing").read_text(), "keep")
            self.assertFalse((root / "manifest.json").exists())

    def test_empty_and_symlink_do_not_issue_manifest(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            link = root / "link"
            link.symlink_to(evidence, target_is_directory=True)
            for value in (evidence, link):
                with self.subTest(value=value):
                    status, diagnostic = self.run_gate(value)
                    self.assertNotEqual(status, 0)
                    self.assertIn("FAIL:", diagnostic)
                    self.assertEqual(list(evidence.iterdir()), [])

    def test_incomplete_gate_explains_missing_stages(self):
        with tempfile.TemporaryDirectory() as tmp:
            status, diagnostic = self.run_gate(Path(tmp))
            self.assertNotEqual(status, 0)
            for stage in ("Lean", "vector", "Quint", "replay", "debug", "speed",
                          "dependencies", "native", "mutations", "benchmark"):
                with self.subTest(stage=stage):
                    self.assertIn(stage, diagnostic)
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_preexisting_manifest_is_not_overwritten_or_accepted(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest = root / "manifest.json"
            original = '{"complete": true, "failures": [], "skipped": []}'
            manifest.write_text(original)
            status, diagnostic = self.run_gate(root)
            self.assertNotEqual(status, 0)
            self.assertIn("empty", diagnostic)
            self.assertEqual(manifest.read_text(), original)
            self.assertEqual(list(root.iterdir()), [manifest])

    def test_hidden_content_and_dangling_symlink_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence with spaces"
            evidence.mkdir()
            hidden = evidence / ".partial"
            hidden.write_text("unfinished evidence")
            status, diagnostic = self.run_gate(evidence)
            self.assertNotEqual(status, 0)
            self.assertIn("empty", diagnostic)
            self.assertEqual(hidden.read_text(), "unfinished evidence")
            self.assertFalse((evidence / "manifest.json").exists())

            dangling = root / "dangling"
            dangling.symlink_to(root / "missing", target_is_directory=True)
            status, diagnostic = self.run_gate(dangling)
            self.assertNotEqual(status, 0)
            self.assertIn("FAIL:", diagnostic)
            self.assertFalse((root / "missing").exists())

    def test_repeated_incomplete_check_does_not_create_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp)
            for _ in range(2):
                status, diagnostic = self.run_gate(evidence)
                self.assertNotEqual(status, 0)
                self.assertIn("incomplete", diagnostic)
                self.assertEqual(list(evidence.iterdir()), [])

    def test_directory_read_failure_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp)
            with mock.patch.object(Path, "iterdir", side_effect=PermissionError("denied")):
                status, diagnostic = self.run_gate(evidence)
            self.assertNotEqual(status, 0)
            self.assertIn("cannot inspect evidence directory", diagnostic)
            self.assertEqual(list(evidence.iterdir()), [])

    def test_command_line_fails_closed_and_preserves_evidence(self):
        # Exercise the real entry point and process status independently of main().
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp) / "evidence with spaces"
            evidence.mkdir()
            env = os.environ.copy()
            env["RIELA_WIDGET_EVIDENCE"] = str(evidence)
            result = subprocess.run(
                [sys.executable, "-B", str(Path(__file__).with_name("check.py"))],
                env=env, capture_output=True, text=True, timeout=10, check=False,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("incomplete", result.stderr)
            self.assertEqual(list(evidence.iterdir()), [])

            marker = evidence / "manifest.json"
            marker.write_text("existing evidence")
            result = subprocess.run(
                [sys.executable, "-B", str(Path(__file__).with_name("check.py"))],
                env=env, capture_output=True, text=True, timeout=10, check=False,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("empty", result.stderr)
            self.assertEqual(marker.read_text(), "existing evidence")


if __name__ == "__main__":
    unittest.main()
