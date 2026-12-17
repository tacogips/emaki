"""Independent black-box checks of fail-closed editor-video evidence handling."""
import os
from pathlib import Path
import subprocess
import runpy
import sys
import tempfile
import unittest
import importlib.util
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
CHECK = ROOT / "odin/editor_video/check.py"


class EvidenceTest(unittest.TestCase):
    def run_check(self, value):
        env = os.environ.copy()
        env.pop("EMAKI_EDITOR_VIDEO_EVIDENCE", None)
        if value is not None:
            env["EMAKI_EDITOR_VIDEO_EVIDENCE"] = str(value)
        return subprocess.run([sys.executable, "-B", str(CHECK)], cwd=ROOT, env=env,
                              capture_output=True, text=True, timeout=600)

    def test_regression_entry_dispatches_once_and_checks_native_diagnostics(self):
        for code, output, expected in ((0, "clean", 0), (1, "failed", 1),
                                       (0, "", 1), (0, "gputest.init: Unavailable", 1)):
            result = subprocess.CompletedProcess([], code, output)
            with self.subTest(code=code, output=output), \
                 patch.object(sys, "argv", [str(CHECK), "--unchanged-regressions"]), \
                 patch.object(subprocess, "run", return_value=result) as command, \
                 self.assertRaises(SystemExit) as stop:
                runpy.run_path(str(CHECK), run_name="__main__")
            self.assertEqual(stop.exception.code, expected)
            command.assert_called_once()
            self.assertEqual(command.call_args.args[0],
                             ["mise", "run", "verify:video-region", ":::", "test:rich-editor"])

    def test_empty_environment_value_is_rejected(self):
        result = self.run_check("")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("EMAKI_EDITOR_VIDEO_EVIDENCE is required", result.stderr)

    def test_rejects_invalid_inputs_and_incomplete_host(self):
        (ROOT / ".raven").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="editor-video-test-", dir=ROOT / ".raven") as name:
            base = Path(name).resolve()
            empty = base / "empty"
            empty.mkdir()
            nonempty = base / "nonempty"
            nonempty.mkdir()
            (nonempty / "existing").write_text("keep")
            prior = base / "prior"
            prior.mkdir()
            (prior / "manifest.json").write_text('{"complete":true}')
            link = base / "link"
            link.symlink_to(empty, target_is_directory=True)
            parent_link = base / "parent-link"
            parent_link.symlink_to(base, target_is_directory=True)
            regular_file = base / "regular-file"
            regular_file.write_text("keep")
            for value in (None, "relative", ROOT / ".raven", base.parent.parent,
                          str(ROOT / ".raven") + "-outside",
                          str(base / ".." / base.name / "empty"), nonempty, prior, link,
                          base / "missing", regular_file, parent_link / "empty",
                          str(empty) + "/", str(base) + "//empty",
                          str(base) + "/./empty"):
                with self.subTest(value=value):
                    result = self.run_check(value)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("rejected", result.stderr)
                    self.assertEqual(list(empty.iterdir()), [])
                    self.assertFalse((nonempty / "manifest.json").exists())
            spec = importlib.util.spec_from_file_location("check_for_evidence", CHECK)
            check = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(check)
            names = ("checker_contracts", "deterministic_decisions", "decision_regressions", "proof_audit",
                     "proof_vectors", "directed_quint_replay", "partial_quint_replay", "capacity_controls", "capacity_model", "partial_replay_controls",
                     "consumer_build_modes", "dependency_closure", "host_regressions", "editor_regressions",
                     "shutdown_regression", "native_acceptance")
            from contextlib import ExitStack
            with ExitStack() as stack:
                stack.enter_context(patch.dict(os.environ, {"EMAKI_EDITOR_VIDEO_EVIDENCE": str(empty)}))
                mocks = [stack.enter_context(patch.object(check, n, return_value=n != "proof_vectors")) for n in names]
                with patch.object(check.subprocess, "run") as command:
                    self.assertEqual(check.main(), 1)
                    # Parent regressions belong to verify.py after a complete manifest.
                    command.assert_not_called()
                self.assertTrue(all(m.called for m in mocks))
            self.assertIn("stage vectors: FAIL", (empty / "vectors.log").read_text())
            self.assertIn("stage editor: PASS", (empty / "editor.log").read_text())
            self.assertTrue((empty / "inputs.sha256").stat().st_size)
            self.assertFalse((empty / "manifest.json").exists())
            # Reusing a directory with failed evidence is rejected.
            result = self.run_check(empty)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("rejected", result.stderr)
            self.assertEqual((nonempty / "existing").read_text(), "keep")
            self.assertEqual((prior / "manifest.json").read_text(), '{"complete":true}')
            self.assertEqual(regular_file.read_text(), "keep")


if __name__ == "__main__":
    unittest.main()
