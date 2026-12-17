#!/usr/bin/env python3
"""Independent negative tests for the video-pass evidence boundary."""
import os
import sys
import gates
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / "odin/video_pass/check.py"


class EvidenceBoundaryTests(unittest.TestCase):
    def run_check(self, value):
        env = os.environ.copy()
        env.pop("EMAKI_VIDEO_PASS_EVIDENCE", None)
        if value is not None:
            env["EMAKI_VIDEO_PASS_EVIDENCE"] = str(value)
        return subprocess.run(
            [sys.executable, "-B", str(CHECK)], cwd=ROOT, env=dict(env, PATH=""),
            capture_output=True, text=True, check=False,
        )

    def test_fresh_destination_reports_missing_tool_without_publishing(self):
        raven = ROOT / ".raven"
        with tempfile.TemporaryDirectory(prefix="video-pass-fresh-", dir=raven) as tmp:
            destination = Path(tmp)
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("python3", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])

    def test_invalid_destinations_fail_without_manifest(self):
        raven = ROOT / ".raven"
        with tempfile.TemporaryDirectory(prefix="video-pass-boundary-", dir=raven) as tmp:
            base = Path(tmp)
            nonempty = base / "nonempty"
            nonempty.mkdir()
            (nonempty / "existing").write_text("preserve", encoding="utf-8")
            target = base / "target"
            target.mkdir()
            link = base / "link"
            link.symlink_to(target, target_is_directory=True)
            dangling = base / "dangling"
            dangling.symlink_to(base / "absent", target_is_directory=True)
            nested = target / "nested"
            nested.mkdir()
            regular = base / "regular"
            regular.write_text("preserve", encoding="utf-8")
            file_link = base / "file-link"
            file_link.symlink_to(regular)
            cases = (
                (None, "absolute path"),
                ("", "absolute path"),
                (os.path.relpath(target, ROOT), "absolute path"),
                (nonempty, "must be empty"),
                (link, "real directories"),
                (dangling, "real directories"),
                (link / "nested", "real directories"),
                (regular, "real directories"),
                (file_link, "real directories"),
                (str(target) + "/", "strictly under .raven"),
                (str(target) + "//nested", "strictly under .raven"),
                (str(target) + "/../target", "traversal or aliases"),
                (str(target) + "/./", "traversal or aliases"),
                (raven, "strictly under .raven"),
                (base / "missing", "cannot inspect"),
                (ROOT, "strictly under .raven"),
            )
            for value, reason in cases:
                with self.subTest(value=value):
                    result = self.run_check(value)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn(reason, result.stderr)
                    self.assertFalse((nonempty / "manifest.json").exists())
                    self.assertFalse((target / "manifest.json").exists())
            self.assertEqual((nonempty / "existing").read_text(encoding="utf-8"), "preserve")
            self.assertEqual(regular.read_text(encoding="utf-8"), "preserve")

    def test_fresh_absolute_directory_outside_raven_is_rejected(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-outside-") as tmp:
            destination = Path(tmp)
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("strictly under .raven", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])

    def test_raven_name_prefix_does_not_grant_containment(self):
        with tempfile.TemporaryDirectory(prefix=".raven-sibling-", dir=ROOT) as tmp:
            destination = Path(tmp)
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("strictly under .raven", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])

    def test_symlinked_ancestor_cannot_redirect_writes(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-ancestor-", dir=ROOT / ".raven") as tmp:
            base = Path(tmp)
            real = base / "real"
            real.mkdir()
            destination = real / "empty"
            destination.mkdir()
            alias = base / "alias"
            alias.symlink_to(real, target_is_directory=True)
            result = self.run_check(alias / "empty")
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("real directories", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])

    def test_hidden_existing_entry_prevents_publication(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-hidden-", dir=ROOT / ".raven") as tmp:
            destination = Path(tmp)
            marker = destination / ".existing"
            marker.write_text("preserve", encoding="utf-8")
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("must be empty", result.stderr)
            self.assertEqual(marker.read_text(encoding="utf-8"), "preserve")
            self.assertEqual(list(destination.iterdir()), [marker])

    def test_dangling_entry_makes_destination_nonempty(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-dangling-entry-", dir=ROOT / ".raven") as tmp:
            destination = Path(tmp)
            marker = destination / "dangling"
            marker.symlink_to(destination / "missing")
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("must be empty", result.stderr)
            self.assertTrue(marker.is_symlink())
            self.assertEqual(list(destination.iterdir()), [marker])

    def test_fresh_destination_does_not_touch_sibling(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-sibling-", dir=ROOT / ".raven") as tmp:
            base = Path(tmp)
            destination = base / "evidence"
            destination.mkdir()
            sibling = base / "manifest.json"
            sibling.write_text("sentinel", encoding="utf-8")
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("python3", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])
            self.assertEqual(sibling.read_text(encoding="utf-8"), "sentinel")

    def test_missing_destination_is_not_created(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-missing-", dir=ROOT / ".raven") as tmp:
            destination = Path(tmp) / "missing" / "evidence"
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("cannot inspect", result.stderr)
            self.assertNotIn("python3", result.stderr)
            self.assertFalse(destination.parent.exists())

    def test_embedded_nul_is_rejected_cleanly(self):
        # Exercise the validator directly: OS environment variables cannot carry NUL.
        import importlib.util
        spec = importlib.util.spec_from_file_location("video_pass_check", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with self.assertRaisesRegex(ValueError, "must not contain NUL"):
            module.evidence_directory(str(ROOT / ".raven") + "/bad\0name")

    def test_checker_is_independent_of_callers_working_directory(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-cwd-", dir=ROOT / ".raven") as tmp:
            destination = Path(tmp)
            env = os.environ.copy()
            env["EMAKI_VIDEO_PASS_EVIDENCE"] = str(destination)
            result = subprocess.run(
                [sys.executable, "-B", str(CHECK)], cwd=destination, env=dict(env, PATH=""),
                capture_output=True, text=True, check=False,
            )
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("python3", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])



class StageTests(unittest.TestCase):
    def test_stage_runner_records_and_rejects_native_diagnostics(self):
        diagnostic = "DVTFilePathFSEvents: Failed to start fs event stream."
        with tempfile.TemporaryDirectory(dir=ROOT / ".raven") as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            command = [sys.executable, "-c", "print('ok'); print(%r)" % diagnostic]
            with self.assertRaisesRegex(ValueError, "native tool diagnostics"):
                suite.run("native", command, "ok")
            log = (folder / "native.log").read_text()
            self.assertIn(diagnostic, log)
            self.assertIn("exit 0", log)
            self.assertNotIn("native", suite.logs)
            self.assertFalse((folder / "manifest.json").exists())

    def test_empty_stage_log_is_rejected(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".raven") as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            for name in gates.GROUPS:
                (folder / name).write_text("exit 0")
                suite.logs[name] = name
            (folder / "native").write_text("")
            with self.assertRaisesRegex(ValueError, "invalid log"):
                suite.publish({})
            self.assertFalse((folder / "manifest.json").exists())

    def test_diagnostics_and_missing_output(self):
        for status, output in [(1, "ok"), (0, ""), (0, "ok skipped"), (0, "ok leaks=1"),
                               (0, "ok [ERROR]"), (0, "ok warning: drift"), (0, "unrelated")]:
            with self.assertRaises(ValueError):
                gates.validate(status, output, ["ok"])

    def test_native_tool_diagnostics_are_not_success(self):
        for diagnostic in (
            "xcodebuild[123:456] DVTFilePathFSEvents: Failed to start fs event stream.",
            "xcodebuild[123:456] DVTDeveloperPaths: Failed to get length of DARWIN_USER_CACHE_DIR",
        ):
            with self.subTest(diagnostic=diagnostic), self.assertRaises(ValueError):
                gates.validate(0, "ok\n" + diagnostic, ["ok"])

    def test_old_log_fails_before_publication(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".raven") as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            for name in gates.GROUPS:
                (folder / name).write_text("exit 0")
                suite.logs[name] = name
            os.utime(folder / "editor", (1, 1))
            with self.assertRaisesRegex(ValueError, "invalid log"):
                suite.publish({})
            self.assertFalse((folder / "manifest.json").exists())

    def test_symlinked_stage_log_is_rejected(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".raven") as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            for name in gates.GROUPS:
                (folder / name).write_text("exit 0")
                suite.logs[name] = name
            target = folder / "outside-log"
            target.write_text("exit 0")
            (folder / "editor").unlink()
            (folder / "editor").symlink_to(target)
            with self.assertRaisesRegex(ValueError, "invalid log"):
                suite.publish({})
            self.assertFalse((folder / "manifest.json").exists())

    def test_hardlinked_stage_log_is_rejected(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".raven") as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            for name in gates.GROUPS:
                (folder / name).write_text("exit 0")
                suite.logs[name] = name
            os.link(folder / "editor", folder / "extra-link")
            with self.assertRaisesRegex(ValueError, "invalid log"):
                suite.publish({})
            self.assertFalse((folder / "manifest.json").exists())

    def test_missing_or_aliased_log(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".raven") as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            with self.assertRaisesRegex(ValueError, "missing stages"):
                suite.publish({})
            (folder / "shared").write_text("ok")
            suite.logs = dict.fromkeys(gates.GROUPS, "shared")
            with self.assertRaisesRegex(ValueError, "invalid log"):
                suite.publish({})
            self.assertFalse((folder / "manifest.json").exists())


if __name__ == "__main__":
    unittest.main()
