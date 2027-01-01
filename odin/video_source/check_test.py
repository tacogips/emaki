#!/usr/bin/env python3
"""Negative controls for fresh evidence and subprocess validation."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from unittest.mock import patch

os.environ["ODIN_CHECK_RELEASE"] = "1"  # the existing cases assert the release check
from check import Gate, under_raven  # noqa: E402
from deps import audit_editor_imports
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402

CHECK = Path(__file__).with_name("check.py")


def copy_helper(checkout):
    helper = checkout / "odin/video_source/verify_lifecycle.py"
    helper.parent.mkdir(parents=True, exist_ok=True)
    helper.write_bytes(CHECK.with_name("verify_lifecycle.py").read_bytes())
    (helper.parent / "verify_mutations.py").write_bytes(CHECK.with_name("verify_mutations.py").read_bytes())
    for name in ("check_jobs.py", "check_modes.py", "fault_controls.py", "odin_paths.py", "quint_evaluator.py", "lean_tools.py", "mise_versions.py", "raven_home.py"):
        target = checkout / "scripts" / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes((CHECK.parents[2] / "scripts" / name).read_bytes())


class PreflightNegativeControls(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="video-preflight-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_platform_selection_stays_at_host(self):
        host = self.root / "odin/editor_video/host.odin"
        host.parent.mkdir(parents=True)
        host.write_text('import "../media_playback/platform"')
        audit_editor_imports(self.root)
        for binding in ('import av "../media_playback/avfoundation"',
                        'foreign import m "system:Metal.framework"',
                        'foreign import web "system:WebKit.framework"'):
            host.write_text(binding)
            with self.assertRaises(ValueError):
                audit_editor_imports(self.root)
        host.unlink()
        editor = self.root / "odin/rich_editor/panel.odin"
        editor.parent.mkdir()
        editor.write_text('import "../media_playback/platform"')
        with self.assertRaises(ValueError):
            audit_editor_imports(self.root)

    def test_external_evidence_root_and_escape(self):
        storage = self.root / "external volume"
        storage.mkdir()
        link = self.root / ".raven"
        link.symlink_to(storage, target_is_directory=True)
        child = link / "run"
        child.mkdir()
        nested = child / "commands"
        nested.mkdir()
        escape = child / "escape"
        escape.symlink_to(self.root, target_is_directory=True)
        with patch("check.ROOT", self.root):
            self.assertTrue(under_raven(child, direct=True))
            self.assertTrue(under_raven(child.resolve(), direct=True))
            self.assertTrue(under_raven(nested))
            self.assertFalse(under_raven(nested, direct=True))
            self.assertFalse(under_raven(escape))
            self.assertFalse(under_raven(link))
            gate = Gate(child, {})
            with patch.object(gate, "run", return_value=(str(child) + "\n", "")):
                helper, _ = gate.helper("vectors", "vectors")
                self.assertEqual(helper, storage.resolve() / "run")

    def run_check(self, value, check=CHECK):
        env = os.environ.copy()
        env.pop("RIELA_VIDEO_EVIDENCE", None)
        if value is not None:
            env["RIELA_VIDEO_EVIDENCE"] = str(value)
        return subprocess.run([sys.executable, "-B", str(check)], env=env,
                              cwd=self.root, capture_output=True, text=True,
                              timeout=check_jobs.TIMEOUT, check=False)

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

    def test_complete_stage_names_do_not_override_open_review_findings(self):
        from check import REQUIRED
        gate = Gate(self.root, os.environ.copy())
        gate.logs = {stage: stage + ".log" for stage in REQUIRED}
        with patch.object(gate, "logic"), patch.object(gate, "run"), patch.object(gate, "runtime"):
            with self.assertRaisesRegex(ValueError, "missing evidence"):
                gate.verify()
        self.assertFalse((self.root / "manifest.json").exists())

    def test_composition_requires_all_routes_and_overlaps(self):
        from check import require_region_evidence
        lines = ["PASS regions direct=" + case + " orientations=8 pairs=4 rejected=1" for case in (
            "true alpha=false decoded=true", "false alpha=false decoded=true",
            "true alpha=false decoded=false", "false alpha=false decoded=false",
            "false alpha=true decoded=false")]
        lines.extend(f"PASS motion {route} slots=8 samples=4 readbacks=24"
                     for route in ("direct", "software", "resize", "rotate"))
        clean = "\n".join(lines)
        require_region_evidence(clean)
        for bad in (clean + "\n" + lines[0], clean.replace("pairs=4", "pairs=3"),
                    clean + "\n" + lines[-1], clean.replace("slots=8", "slots=7"),
                    clean.replace("samples=4", "samples=3"), clean.replace("readbacks=24", "readbacks=23"),
                    clean.replace("rejected=1", "rejected=0"), clean.replace("orientations=8", "orientations=7"),
                    *(clean.replace(line, "") for line in lines)):
            with self.assertRaisesRegex(ValueError, "composition evidence"):
                require_region_evidence(bad)

    def test_lifecycle_evidence_requires_each_exact_marker_once(self):
        from check import require_lifecycle_evidence
        pause = "PASS active pause, worker closed, reacquired"
        held = "PASS disposed veto, held pixels, input/full/target/unbound device"
        require_lifecycle_evidence(f"{pause}\n{held}\n")
        for output in ("PASS threaded lifetime=false\n", pause, held,
                       f"{pause}\n{held}\n{held}\n", f"prefix {pause}\n{held}\n"):
            with self.subTest(output=output), self.assertRaisesRegex(ValueError, "lifecycle evidence"):
                require_lifecycle_evidence(output)

    def test_runtime_serializes_shared_avfoundation_counters(self):
        from check import PKG, ROOT
        import re

        gate = Gate(self.root, os.environ.copy())
        calls = []

        def fake_run(stage, args, *markers, **kwargs):
            calls.append(args)
            if args[:2] == ["odin", "build"]:
                raise StopIteration
            package = Path(args[2])
            count = sum(len(re.findall(r"^@\(test\)", f.read_text(), re.M))
                        for f in package.glob("*.odin"))
            success = "The test was successful" if count == 1 else "All tests were successful"
            return f"Finished {count} tests\n{success}", ""

        with patch.object(gate, "run", side_effect=fake_run):
            with self.assertRaises(StopIteration):
                gate.runtime("debug", "none")
        self.assertEqual(len(calls), 6)
        bridge, disabled, consumer, decisions, avfoundation = calls[:5]
        self.assertEqual(Path(consumer[2]), PKG / "consumer")
        self.assertIn("-define:VIDEO_SOURCE_COUNTERS=false", disabled)
        self.assertEqual(Path(bridge[2]), PKG)
        self.assertIn("-define:PIXEL_BUFFER_COUNTERS=true", bridge)
        self.assertEqual(Path(decisions[2]), PKG / "decisions")
        self.assertFalse(any(str(arg).startswith("-define:VIDEO_SOURCE_COUNTERS=") or
                             str(arg).startswith("-define:PIXEL_BUFFER_COUNTERS=")
                             for arg in decisions))
        self.assertEqual(Path(avfoundation[2]), ROOT / "odin/media_playback/avfoundation")
        self.assertIn("-define:VIDEO_SOURCE_COUNTERS=true", avfoundation)
        self.assertIn("-define:ODIN_TEST_THREADS=1", avfoundation)
        self.assertNotIn("-define:PIXEL_BUFFER_COUNTERS=true", avfoundation)
        self.assertIn("-define:ODIN_TEST_THREADS=1", bridge)
        self.assertIn("-define:ODIN_TEST_THREADS=1", decisions)

    def test_runtime_builds_disabled_counter_smoke_separately(self):
        from check import PKG
        import re

        gate = Gate(self.root, os.environ.copy())
        calls = []

        def fake_run(stage, args, *markers, **kwargs):
            calls.append(args)
            if args[:2] == ["odin", "test"]:
                package = Path(args[2])
                count = sum(len(re.findall(r"^@\(test\)", f.read_text(), re.M))
                            for f in package.glob("*.odin"))
                success = "The test was successful" if count == 1 else "All tests were successful"
                return f"Finished {count} tests\n{success}", ""
            if args[:2] == ["odin", "build"]:
                raise StopIteration
            self.fail(f"unexpected command before disabled build: {args}")

        for mode in ("none", "speed"):
            calls.clear()
            with self.subTest(mode=mode), patch.object(gate, "run", side_effect=fake_run):
                with self.assertRaises(StopIteration):
                    gate.runtime("debug", mode)
            build = calls[-1]
            self.assertEqual(Path(build[2]), PKG / "bridge_smoke")
            self.assertIn("-define:VIDEO_SOURCE_COUNTERS=false", build)
            self.assertNotIn("-define:VIDEO_SOURCE_COUNTERS=true", build)
            self.assertIn("-define:PIXEL_BUFFER_COUNTERS=false", build)
            self.assertIn("-o:" + mode, build)
            self.assertIn(f"-out:{self.root}/bridge-smoke-disabled-debug", build)

    def test_lean_record_must_match_actual_command_and_exit(self):
        import json
        from check import lean_evidence, ROOT
        command = ["lean", "--version"]
        record = dict(argv=command, cwd=str(ROOT), exit=0, duration_ns=12)
        (self.root / "version").write_text("Lean")
        status = self.root / "version.status"
        status.write_text("exit 0")
        path = self.root / "version.json"
        path.write_text(json.dumps(record))
        lean_evidence(self.root, "version", command)
        for change in (dict(argv=["true"]), dict(cwd="/"), dict(exit=1), dict(duration_ns=0), {}):
            path.write_text(json.dumps(record | change))
            if not change:
                status.write_text("exit 1")
            with self.assertRaises(ValueError):
                lean_evidence(self.root, "version", command)
        status.write_text("exit 0")
        for invalid in ([], {}, record | {"exit": False},
                        record | {"duration_ns": True}, record | {"duration_ns": "12"}):
            with self.subTest(record=invalid):
                path.write_text(json.dumps(invalid))
                with self.assertRaisesRegex(ValueError, "invalid Lean execution record"):
                    lean_evidence(self.root, "version", command)

    def test_runtime_rejects_incomplete_and_memory_failing_test_output(self):
        from check import PKG
        import re

        for mode in ("none", "speed"):
            for disabled in (False, True):
                for defect in ("missing_count", "missing_success", "leak", "bad_free"):
                    with self.subTest(mode=mode, disabled=disabled, defect=defect):
                        gate = Gate(self.root, os.environ.copy())

                        def fake_run(stage, args, *markers, **kwargs):
                            self.assertEqual(args[:2], ["odin", "test"])
                            package = Path(args[2])
                            count = sum(len(re.findall(r"^@\(test\)", f.read_text(), re.M))
                                        for f in package.glob("*.odin"))
                            success = "The test was successful" if count == 1 else "All tests were successful"
                            output = f"Finished {count} tests\n{success}"
                            is_disabled = "-define:VIDEO_SOURCE_COUNTERS=false" in args
                            if package == PKG and is_disabled == disabled:
                                if defect == "missing_count":
                                    output = success
                                elif defect == "missing_success":
                                    output = f"Finished {count} tests"
                                elif defect == "leak":
                                    output += "\nleaked allocation"
                                else:
                                    output += "\nbad free"
                            return output, ""

                        with patch.object(gate, "run", side_effect=fake_run):
                            with self.assertRaisesRegex(ValueError, "expected|disabled counter tests failed"):
                                gate.runtime("debug", mode)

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

    def test_metal_validation_requires_enablement_and_rejects_errors(self):
        gate = Gate(self.root, os.environ.copy())
        cases = (
            ("normal output", "Metal validation disabled"),
            ("Metal API Validation Enabled\nGPU fault", "Metal validation failure"),
            ("Metal API Validation Enabled\nvalidation error", "Metal validation failure"),
            ("Metal API Validation Enabled\nfailed assertion", "Metal validation failure"),
            ("Metal API Validation Enabled\ncommand buffer error", "Metal validation failure"),
        )
        for output, diagnostic in cases:
            with self.subTest(output=output), self.assertRaisesRegex(ValueError, diagnostic):
                gate.run("native", [sys.executable, "-B", "-c", f"print({output!r})"], metal=True)
        self.assertFalse((self.root / "manifest.json").exists())

    def test_metal_validation_enabled_clean_output_passes(self):
        gate = Gate(self.root, os.environ.copy())
        out, _ = gate.run("native", [sys.executable, "-B", "-c",
                                      "print('Metal API Validation Enabled')"], metal=True)
        self.assertIn("Metal API Validation Enabled", out)
        self.assertIn("exit=0", (self.root / "native.log").read_text())

    def test_metal_flag_is_scoped_to_requested_command(self):
        env = os.environ.copy()
        env.pop("MTL_DEBUG_LAYER", None)
        gate = Gate(self.root, env)
        script = "import os; print('Metal API Validation Enabled'); print('layer=' + os.getenv('MTL_DEBUG_LAYER', 'absent'))"
        metal, _ = gate.run("native", [sys.executable, "-B", "-c", script], metal=True)
        ordinary, _ = gate.run("debug", [sys.executable, "-B", "-c", script])
        self.assertIn("layer=1", metal)
        self.assertIn("layer=absent", ordinary)
        self.assertNotIn("MTL_DEBUG_LAYER", gate.env)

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
        copy_helper(self.root / "checkout")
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
        copy_helper(self.root / "checkout")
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
        copy_helper(self.root / "checkout")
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
        copy_helper(self.root / "checkout")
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


class DefaultModes(unittest.TestCase):
    """The default run: no optimized compile, no speed stage, and a bad value is an error."""

    def load(self, value=None):
        import importlib.util
        with mock.patch.dict(os.environ):
            os.environ.pop("ODIN_CHECK_RELEASE", None)
            if value is not None:
                os.environ["ODIN_CHECK_RELEASE"] = value
            spec = importlib.util.spec_from_file_location("check_default", CHECK)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
        return module

    def default(self):
        """Keep the variable unset while the module under test runs."""
        patch = mock.patch.dict(os.environ)
        patch.start()
        self.addCleanup(patch.stop)
        os.environ.pop("ODIN_CHECK_RELEASE", None)

    def test_bad_value_is_an_error(self):
        with self.assertRaises(SystemExit) as raised:
            self.load("0")
        self.assertEqual(raised.exception.code, 2)

    def test_runtime_and_manifest_have_no_optimized_build(self):
        self.default()
        module = self.load()
        self.assertNotIn("speed", module.REQUIRED)
        self.assertNotIn("benchmark", module.REQUIRED)
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            gate = module.Gate(base, dict(os.environ))
            commands, modes = [], []

            def run(stage, args, *markers, **kwargs):
                commands.append([str(a) for a in args])
                gate.log(stage, "ran")
                return "", ""

            with mock.patch.object(gate, "run", run), mock.patch.object(module, "require"), \
                    mock.patch.object(module, "require_lifecycle_evidence"), \
                    mock.patch.object(module, "require_region_evidence"):
                gate.runtime("debug", "none")
            flat = [word for command in commands for word in command]
            self.assertIn("-o:none", flat)
            self.assertEqual([word for word in flat if "-o:speed" in word], [])

            def logic():
                for stage in ("lean", "vectors", "quint", "replay", "mutations"):
                    gate.log(stage, "ran")

            def runtime(stage, mode):
                modes.append((stage, mode))
                gate.log(stage, "ran")
                gate.log("native", "ran")

            def verify(runtime_stub):
                for name in gate.logs.values():
                    (base / name).unlink(missing_ok=True)
                gate.logs.clear()
                with mock.patch.object(gate, "logic", logic), mock.patch.object(gate, "run", run), \
                        mock.patch.object(gate, "runtime", runtime_stub):
                    gate.verify()

            def without_debug(stage, args, *markers, **kwargs):
                if stage != "debug":
                    gate.log(stage, "ran")
                return "", ""

            for name in gate.logs.values():
                (base / name).unlink(missing_ok=True)
            gate.logs.clear()
            with self.assertRaisesRegex(ValueError, "incomplete stage coverage"), \
                    mock.patch.object(gate, "logic", logic), mock.patch.object(gate, "run", without_debug), \
                    mock.patch.object(gate, "runtime", lambda stage, mode: gate.log("native", "ran")):
                gate.verify()
            self.assertFalse((base / "manifest.json").exists())
            verify(runtime)
            self.assertEqual(modes, [("debug", "none")])
            manifest = json.loads((base / "manifest.json").read_text())
            self.assertIs(manifest["release"], False)
            self.assertNotIn("speed", manifest["stages"])


if __name__ == "__main__":
    unittest.main()
