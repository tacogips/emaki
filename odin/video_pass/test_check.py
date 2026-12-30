#!/usr/bin/env python3
"""Independent negative tests for the video-pass evidence boundary."""
import contextlib
import io
import os
import json
import sys
import gates
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import raven_home
RAVEN_HOME = raven_home.output_dir(ROOT)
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
        raven = RAVEN_HOME
        with tempfile.TemporaryDirectory(prefix="video-pass-fresh-", dir=raven) as tmp:
            destination = Path(tmp)
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("python3", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])

    def test_invalid_destinations_fail_without_manifest(self):
        raven = RAVEN_HOME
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
                (str(target) + "/", "strictly under the Raven output directory"),
                (str(target) + "//nested", "strictly under the Raven output directory"),
                (str(target) + "/../target", "traversal or aliases"),
                (str(target) + "/./", "traversal or aliases"),
                (raven, "strictly under the Raven output directory"),
                (base / "missing", "cannot inspect"),
                (ROOT, "strictly under the Raven output directory"),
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
        # Pin the fixture outside the Raven output directory explicitly: the default temp
        # location follows TMPDIR, and the checker itself points TMPDIR
        # at a private run directory that may sit under the Raven output directory, which
        # would silently turn this "outside" fixture into an inside one.
        with tempfile.TemporaryDirectory(prefix="video-pass-outside-", dir="/tmp") as tmp:
            destination = Path(tmp)
            self.assertNotIn(RAVEN_HOME, destination.parents)
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("strictly under the Raven output directory", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])

    def test_raven_name_prefix_does_not_grant_containment(self):
        with tempfile.TemporaryDirectory(prefix=".raven-sibling-", dir=ROOT) as tmp:
            destination = Path(tmp)
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("strictly under the Raven output directory", result.stderr)
            self.assertEqual(list(destination.iterdir()), [])

    def test_symlinked_ancestor_cannot_redirect_writes(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-ancestor-", dir=RAVEN_HOME) as tmp:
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
        with tempfile.TemporaryDirectory(prefix="video-pass-hidden-", dir=RAVEN_HOME) as tmp:
            destination = Path(tmp)
            marker = destination / ".existing"
            marker.write_text("preserve", encoding="utf-8")
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("must be empty", result.stderr)
            self.assertEqual(marker.read_text(encoding="utf-8"), "preserve")
            self.assertEqual(list(destination.iterdir()), [marker])

    def test_dangling_entry_makes_destination_nonempty(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-dangling-entry-", dir=RAVEN_HOME) as tmp:
            destination = Path(tmp)
            marker = destination / "dangling"
            marker.symlink_to(destination / "missing")
            result = self.run_check(destination)
            self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("must be empty", result.stderr)
            self.assertTrue(marker.is_symlink())
            self.assertEqual(list(destination.iterdir()), [marker])

    def test_fresh_destination_does_not_touch_sibling(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-sibling-", dir=RAVEN_HOME) as tmp:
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
        with tempfile.TemporaryDirectory(prefix="video-pass-missing-", dir=RAVEN_HOME) as tmp:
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
            module.evidence_directory(str(RAVEN_HOME) + "/bad\0name")

    def test_checker_is_independent_of_callers_working_directory(self):
        with tempfile.TemporaryDirectory(prefix="video-pass-cwd-", dir=RAVEN_HOME) as tmp:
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
    def test_synthetic_complete_report_preserves_each_stage(self):
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            for name in gates.GROUPS:
                filename = name + ".log"
                (folder / filename).write_text(name + " exit 0\n")
                suite.logs[name] = filename
            suite.publish({"inputs": {"fixture": "digest"}})
            report = json.loads((folder / "manifest.json").read_text())
            self.assertIs(report["complete"], True)
            self.assertEqual(report["failures"], [])
            self.assertEqual(report["skipped"], [])
            self.assertEqual(report["stages"], {name: name + ".log" for name in gates.GROUPS})
            self.assertEqual(report["inputs"], {"fixture": "digest"})
            self.assertFalse((folder / ".pending").exists())

    def test_changed_inputs_prevent_publication(self):
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            suite = gates.Suite(Path(tmp))
            with mock.patch.object(gates, "fingerprint", side_effect=[{"inputs": "before"}, {"inputs": "after"}]), \
                 mock.patch.object(suite, "proofs"), mock.patch.object(suite, "tests"), \
                 mock.patch.object(suite, "model"), mock.patch.object(suite, "dependencies"), \
                 mock.patch.object(suite, "run"), mock.patch.object(suite, "publish") as publish:
                with self.assertRaisesRegex(ValueError, "inputs changed"):
                    suite.verify()
                publish.assert_not_called()
            self.assertFalse((Path(tmp) / "manifest.json").exists())

    def test_stage_runner_records_and_rejects_native_diagnostics(self):
        diagnostic = "DVTFilePathFSEvents: Failed to start fs event stream."
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            command = [sys.executable, "-c", "print('ok'); print(%r)" % diagnostic]
            # suite.run echoes the stage command to stdout; without
            # suppression that echo leaks the diagnostic literal into this
            # test's own output, which the integrated checker's validator
            # (correctly) rejects in the deps stage. The rejection and the
            # stage-log assertions below are unchanged.
            with contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(ValueError, "native tool diagnostics"):
                    suite.run("native", command, "ok")
            log = (folder / "native.log").read_text()
            self.assertIn(diagnostic, log)
            self.assertIn("exit 0", log)
            self.assertNotIn("native", suite.logs)
            self.assertFalse((folder / "manifest.json").exists())

    def test_empty_stage_log_is_rejected(self):
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            for name in gates.GROUPS:
                (folder / name).write_text("exit 0")
                suite.logs[name] = name
            (folder / "native").write_text("")
            with self.assertRaisesRegex(ValueError, "invalid log"):
                suite.publish({})
            self.assertFalse((folder / "manifest.json").exists())

    def test_digest_without_file_digest(self):
        # Python <3.11 has no hashlib.file_digest (e.g. system python3);
        # the fallback must produce the identical SHA-256, not fail.
        import hashlib
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            target = Path(tmp) / "data"
            data = b"video-pass fingerprint\x00" * 4096
            target.write_bytes(data)
            expected = hashlib.sha256(data).hexdigest()
            self.assertEqual(gates.digest(target), expected)
            with mock.patch.object(gates.hashlib, "file_digest", None, create=True):
                self.assertEqual(gates.digest(target), expected)

    def test_named_test_run_adds_name_define(self):
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            suite = gates.Suite(Path(tmp))
            captured = {}
            def fake_run(stage, args, *expected, **env):
                captured["stage"] = stage
                captured["args"] = args
            suite.run = fake_run
            suite.tests("native", Path("odin/rich_paint"), 1, names="rich_paint.example")
            self.assertIn("-define:ODIN_TEST_NAMES=rich_paint.example",
                          [str(arg) for arg in captured["args"]])
            suite.tests("native", Path("odin/rich_paint"), 1)
            self.assertFalse(any("ODIN_TEST_NAMES" in str(arg) for arg in captured["args"]))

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

    def test_mutation_stage_still_rejects_native_diagnostics(self):
        # Expected mutant failures may appear in output, but cannot mask a
        # broken native environment or make the mutation gate conclusive.
        with self.assertRaisesRegex(ValueError, "native tool diagnostics"):
            gates.validate(0, "baseline ok\n[ERROR] mutant rejected\n"
                           "DVTDeveloperPaths: Failed to get cache directory\n",
                           ["baseline ok"], mutation=True)

    def test_old_log_fails_before_publication(self):
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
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
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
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
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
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
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            folder = Path(tmp)
            suite = gates.Suite(folder)
            with self.assertRaisesRegex(ValueError, "missing stages"):
                suite.publish({})
            (folder / "shared").write_text("ok")
            suite.logs = dict.fromkeys(gates.GROUPS, "shared")
            with self.assertRaisesRegex(ValueError, "invalid log"):
                suite.publish({})
            self.assertFalse((folder / "manifest.json").exists())

    def test_stage_log_must_be_a_relative_file_in_evidence_directory(self):
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            base = Path(tmp)
            folder = base / "evidence"
            folder.mkdir()
            suite = gates.Suite(folder)
            for name in gates.GROUPS:
                (folder / name).write_text("exit 0")
                suite.logs[name] = name
            outside = base / "outside"
            outside.write_text("exit 0")
            for name in (str(outside), "../outside"):
                with self.subTest(name=name):
                    suite.logs["native"] = name
                    with self.assertRaisesRegex(ValueError, "invalid log"):
                        suite.publish({})
                    self.assertFalse((folder / "manifest.json").exists())


    def test_linked_library_audit_allows_platform_frameworks(self):
        output = (
            "/tmp/debug-editor-true:\n"
            "\t/System/Library/Frameworks/Metal.framework/Versions/A/Metal (compatibility version 1.0.0)\n"
            "\t/System/Library/Frameworks/AVFoundation.framework/Versions/A/AVFoundation (compatibility version 1.0.0)\n"
            "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n"
            "\t/usr/lib/libobjc.A.dylib (compatibility version 1.0.0)\n"
        )
        self.assertEqual(gates.linked_bad(output), [])

    def test_dependencies_require_linked_fails_without_binaries(self):
        # Post-build pass: the kept editor binaries must exist, otherwise
        # the otool audit would silently skip every library. The first
        # (pre-build) pass tolerates their absence.
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            suite = gates.Suite(Path(tmp))
            suite.run = lambda *args, **kwargs: None
            with mock.patch.object(gates, "audit_raw_metal", return_value=[]):
                suite.dependencies()
                with self.assertRaisesRegex(ValueError, "missing linked binary"):
                    suite.dependencies(require_linked=True)
            self.assertFalse((Path(tmp) / "manifest.json").exists())

    def test_verify_runs_editor_stage_in_both_counter_modes(self):
        # The post-build linked audit requires both editor-editor-true and
        # editor-editor-false; verify() must produce both binaries.
        with tempfile.TemporaryDirectory(dir=RAVEN_HOME) as tmp:
            suite = gates.Suite(Path(tmp))
            calls = []
            def fake_tests(*args, **kwargs):
                calls.append((args[0], kwargs.get("counters", True)))
            with mock.patch.object(gates, "fingerprint", return_value={"inputs": {}}), \
                 mock.patch.object(suite, "proofs"), \
                 mock.patch.object(suite, "tests", side_effect=fake_tests), \
                 mock.patch.object(suite, "model"), \
                 mock.patch.object(suite, "dependencies"), \
                 mock.patch.object(suite, "run"), \
                 mock.patch.object(suite, "publish"):
                suite.verify()
            editor_modes = {counters for stage, counters in calls if stage == "editor"}
            self.assertEqual(editor_modes, {True, False})

    def test_linked_library_audit_rejects_unlisted_library(self):
        output = (
            "/tmp/debug-editor-true:\n"
            "\t/opt/evil/EvilKit.framework/Versions/A/EvilKit (compatibility version 1.0.0)\n"
            "\t/usr/local/lib/libforeign.dylib (compatibility version 1.0.0)\n"
        )
        bad = gates.linked_bad(output)
        self.assertEqual(len(bad), 2)
        self.assertIn("EvilKit", bad[0])
        self.assertIn("libforeign", bad[1])

if __name__ == "__main__":
    unittest.main()
