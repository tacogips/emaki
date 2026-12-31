"""Independent controls for the executable verification entry point."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

CHECK = Path(__file__).with_name("check.py").resolve()
os.environ["ODIN_CHECK_RELEASE"] = "1"  # the existing cases assert the release check


class GateTest(unittest.TestCase):
    def test_hook_evidence_requires_hook_suite_count_in_its_own_command(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("widget_check_hooks", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        command = ("command: mise exec -- odin test odin/widgets/paint "
                   "-define:WIDGETS_TEST_HOOKS=true\n")
        def result(count):
            return f"Finished {count} tests in 1ms. All tests were successful.\nexit status: 0\n"
        self.assertTrue(module.hook_test_evidence(command + result(15)))
        self.assertFalse(module.hook_test_evidence(command + result(14)))
        self.assertFalse(module.hook_test_evidence(
            "command: unrelated\n" + result(15) + command + result(14)))
        self.assertFalse(module.hook_test_evidence((command + result(15)) * 2))

    def test_package_evidence_requires_each_distinct_package(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("widget_check_packages", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        def record(package):
            return (f"command: mise exec -- odin test {package} -debug\n"
                    "Finished 1 test in 1ms. The test was successful.\nexit status: 0\n")
        packages = ("odin/widgets", "odin/widgets/paint", "odin/widgets/example")
        self.assertTrue(module.package_test_evidence("".join(map(record, packages))))
        self.assertFalse(module.package_test_evidence("".join(map(record, packages[:2] + packages[:1]))))
        ambiguous = record(packages[0]).replace(
            "exit status: 0\n",
            "Finished 1 test in 2ms. The test was successful.\nexit status: 0\n")
        self.assertFalse(module.package_test_evidence(
            ambiguous + "".join(map(record, packages[1:]))))

    def invoke(self, value, env=None):
        env = dict(os.environ if env is None else env)
        if value is None:
            env.pop("RIELA_WIDGET_EVIDENCE", None)
        else:
            env["RIELA_WIDGET_EVIDENCE"] = str(value)
        return subprocess.run([sys.executable, "-B", str(CHECK)], env=env,
                              capture_output=True, text=True, timeout=20)

    def test_invalid_evidence_is_rejected_without_changes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            file = root / "file"
            file.write_text("keep")
            link = root / "link"
            link.symlink_to(root, target_is_directory=True)
            for value in (None, "relative", root / "missing", file, root, link):
                with self.subTest(value=value):
                    result = self.invoke(value)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("FAIL:", result.stderr)
            self.assertEqual(file.read_text(), "keep")
            self.assertFalse((root / "manifest.json").exists())

    def test_empty_symlink_and_nonempty_directory_never_run_commands(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            empty = root / "empty"
            empty.mkdir()
            link = root / "link"
            link.symlink_to(empty, target_is_directory=True)
            occupied = root / "occupied"
            occupied.mkdir()
            sentinel = occupied / "sentinel"
            sentinel.write_text("preserve")
            marker = root / "command-ran"
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ntouch '" + str(marker) + "'\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            for value in (link, occupied):
                with self.subTest(value=value):
                    result = self.invoke(value, env)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("FAIL:", result.stderr)
                    self.assertFalse(marker.exists())
            self.assertEqual(list(empty.iterdir()), [])
            self.assertEqual(sentinel.read_text(), "preserve")
            self.assertEqual(list(occupied.iterdir()), [sentinel])

    def test_actual_runner_records_failures_and_continues(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\nprintf 'intentional command failure\\n'\nexit 23\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("debug, speed, lean, vectors, deps", result.stderr)
            for name in ("lean", "deps", "debug", "speed"):
                log = (evidence / (name + ".log")).read_text()
                count = 3 if name == "lean" else 7 if name == "deps" else 4
                self.assertEqual(log.count("intentional command failure"), count)
                self.assertEqual(log.count("exit status: 23"), count)
            self.assertIn("tests/gpu_boundary.py", (evidence / "deps.log").read_text())
            hook_log = (evidence / "deps.log").read_text()
            self.assertIn("-define:WIDGETS_TEST_HOOKS=true", hook_log)
            self.assertNotIn("-define:ODIN_TEST_NAMES=", hook_log)
            # Failure reporting must include the missing contracts as well as
            # failed executable checks, so a failed early command cannot hide
            # the remaining work from the coordinator.
            for name in ("lean", "vectors", "quint", "replay", "debug", "speed",
                         "deps", "native", "mutations", "benchmark"):
                self.assertIn("missing required stage " + name + ":", result.stderr)
            for name in ("debug", "speed"):
                log = (evidence / (name + ".log")).read_text()
                self.assertIn("odin test odin/widgets", log)
                self.assertIn("odin test odin/widgets/paint", log)
                self.assertIn("odin run odin/widgets/example", log)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_missing_executable_is_reported_for_every_command(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            env = os.environ.copy()
            env["PATH"] = str(root)
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("debug, speed, lean, vectors, deps", result.stderr)
            for name, count in (("debug", 4), ("speed", 4),
                                ("lean", 3), ("vectors", 1), ("deps", 7)):
                with self.subTest(stage=name):
                    log = (evidence / (name + ".log")).read_text()
                    self.assertEqual(log.count("command could not start:"), count)
                    self.assertEqual(log.count("exit status: 127"), count)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_existing_manifest_is_rejected_and_preserved(self):
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp)
            manifest = evidence / "manifest.json"
            manifest.write_text('{"complete": true}')
            result = self.invoke(evidence)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("must be empty", result.stderr)
            self.assertEqual(manifest.read_text(), '{"complete": true}')
            self.assertEqual(list(evidence.iterdir()), [manifest])

    def test_boundary_failure_is_reported_without_stopping_package_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ncase \"$*\" in *tests/gpu_boundary.py*) exit 17;; esac\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("deps: exit 17", result.stderr)
            self.assertIn("exit status: 17", (evidence / "deps.log").read_text())
            self.assertEqual((evidence / "speed.log").read_text().count("exit status: 0"), 4)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_single_hook_test_does_not_complete_dependency_stage(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\necho 'verified widget dependencies, private probes and linked clients'\necho 'Finished 1 test in 1ms. The test was successful.'\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("deps: dependency evidence or hook-enabled paint suite incomplete", result.stderr)
            self.assertIn("missing required stage deps:", result.stderr)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_actual_runner_requires_hook_only_test_in_dependency_stage(self):
        for count in (14, 15):
            with self.subTest(count=count), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                evidence = root / "evidence"
                evidence.mkdir()
                fake = root / "mise"
                fake.write_text(
                    '#!/bin/sh\n'
                    'case "$*" in\n'
                    '*tests/dependencies.py*) echo "verified widget dependencies, private probes and linked clients";;\n'
                    '*WIDGETS_TEST_HOOKS=true*) echo "Finished ' + str(count) +
                    ' tests in 1ms. All tests were successful.";;\n'
                    'esac\nexit 0\n')
                fake.chmod(0o755)
                env = os.environ.copy()
                env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
                result = self.invoke(evidence, env)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual("missing required stage deps:" in result.stderr, count == 14)
                self.assertIn(f"Finished {count} tests", (evidence / "deps.log").read_text())
                self.assertFalse((evidence / "manifest.json").exists())

    def test_native_diagnostic_failure_and_success_do_not_complete_stage(self):
        for status in (0, 29):
            with self.subTest(status=status), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                evidence = root / "evidence"
                evidence.mkdir()
                fake = root / "mise"
                fake.write_text('#!/bin/sh\ncase "$*" in *native-diagnostics*) exit '
                                + str(status) + ';; esac\nexit 0\n')
                fake.chmod(0o755)
                env = os.environ.copy()
                env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
                result = self.invoke(evidence, env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("missing required stage native:", result.stderr)
                log = (evidence / "native.log").read_text()
                self.assertIn("odin test odin/widgets/example", log)
                self.assertIn(f"exit status: {status}", log)
                if status:
                    self.assertIn("native: exit 29", result.stderr)
                self.assertTrue((evidence / "benchmark.log").is_file())
                self.assertFalse((evidence / "manifest.json").exists())

    def test_closure_failure_does_not_stop_other_dependency_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text('#!/bin/sh\ncase "$*" in *odin-package-design/scripts/deps.py*) exit 26;; esac\nexit 0\n')
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("deps: exit 26", result.stderr)
            log = (evidence / "deps.log").read_text()
            self.assertIn("--require vendor/gekko/ui", log)
            self.assertIn("--forbid odin/widgets/paint", log)
            self.assertIn("exit status: 26", log)
            self.assertEqual(log.count("exit status: 0"), 6)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_directive_command_failure_is_reported_and_later_stages_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ncase \"$*\" in *odin/widgets/test_directives.py*) exit 18;; esac\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("deps: exit 18", result.stderr)
            self.assertIn("exit status: 18", (evidence / "deps.log").read_text())
            self.assertEqual((evidence / "speed.log").read_text().count("exit status: 0"), 4)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_one_failed_command_does_not_stop_later_commands(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ncase \"$*\" in *'test odin/widgets -debug'*) exit 19;; esac\necho 'Finished 1 test in 1ms. The test was successful.'\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("debug: exit 19", result.stderr)
            self.assertIn("missing required stage debug:", result.stderr)
            self.assertNotIn("missing required stage speed:", result.stderr)
            debug = (evidence / "debug.log").read_text()
            # A failure must not prevent the remaining checks in the same
            # stage from executing, even if a later stage also succeeds.
            self.assertEqual(debug.count("exit status: 19"), 1)
            self.assertEqual(debug.count("exit status: 0"), 3)
            self.assertLess(debug.index("exit status: 19"),
                            debug.index("odin test odin/widgets/paint"))
            self.assertLess(debug.index("odin test odin/widgets/paint"),
                            debug.index("odin run odin/widgets/example"))
            self.assertIn("exit status: 0", (evidence / "speed.log").read_text())
            self.assertFalse((evidence / "manifest.json").exists())
            before = {p.relative_to(evidence): None if p.is_dir() else p.read_bytes()
                      for p in evidence.rglob("*")}
            again = self.invoke(evidence, env)
            self.assertNotEqual(again.returncode, 0)
            self.assertIn("empty", again.stderr)
            self.assertEqual(before, {p.relative_to(evidence): None if p.is_dir() else p.read_bytes()
                      for p in evidence.rglob("*")})

    def test_signal_termination_is_reported_and_later_commands_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ncase \"$*\" in *'test odin/widgets -debug'*) kill -TERM $$;; esac\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("debug: exit -15", result.stderr)
            debug = (evidence / "debug.log").read_text()
            self.assertIn("exit status: -15", debug)
            self.assertEqual(debug.count("exit status: 0"), 3)
            self.assertEqual((evidence / "speed.log").read_text().count("exit status: 0"), 4)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_paint_failure_does_not_stop_example_or_speed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ncase \"$*\" in *'test odin/widgets/paint -debug'*) exit 21;; esac\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("debug: exit 21", result.stderr)
            debug = (evidence / "debug.log").read_text()
            self.assertIn("exit status: 21", debug)
            self.assertEqual(debug.count("exit status: 0"), 3)
            self.assertEqual((evidence / "speed.log").read_text().count("exit status: 0"), 4)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_speed_package_failure_does_not_stop_paint_or_example(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text('#!/bin/sh\ncase "$*" in *"test odin/widgets -o:speed"*) exit 32;; esac\nexit 0\n')
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("speed: exit 32", result.stderr)
            self.assertEqual((evidence / "debug.log").read_text().count("exit status: 0"), 4)
            speed = (evidence / "speed.log").read_text()
            self.assertEqual(speed.count("exit status: 32"), 1)
            self.assertEqual(speed.count("exit status: 0"), 3)
            self.assertLess(speed.index("exit status: 32"),
                            speed.index("odin test odin/widgets/paint"))
            self.assertLess(speed.index("odin test odin/widgets/paint"),
                            speed.index("odin run odin/widgets/example"))
            self.assertFalse((evidence / "manifest.json").exists())

    def test_example_and_olean_failures_are_both_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ncase \"$*\" in *'run odin/widgets/example -o:speed'*) exit 22;; *'lean olean'*) exit 24;; esac\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("speed: exit 22", result.stderr)
            self.assertIn("lean: exit 24", result.stderr)
            self.assertIn("exit status: 22", (evidence / "speed.log").read_text())
            self.assertIn("exit status: 24", (evidence / "lean.log").read_text())
            self.assertEqual((evidence / "deps.log").read_text().count("exit status: 0"), 7)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_failed_proof_guard_does_not_skip_olean_or_dependency_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text('#!/bin/sh\ncase "$*" in *"scripts/formal_part.py odin/widgets/proofs/Verified.lean"*) exit 29;; esac\nexit 0\n')
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("lean: exit 29", result.stderr)
            log = (evidence / "lean.log").read_text()
            self.assertLess(log.index("exit status: 29"), log.index("lean olean"))
            self.assertEqual(log.count("exit status: 0"), 2)
            self.assertIn("lean olean", log)
            self.assertIn("vectors/audit.py", log)
            self.assertEqual((evidence / "deps.log").read_text().count("exit status: 0"), 7)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_timeout_is_logged_and_following_command_runs(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("widget_check", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(module.subprocess, "run", side_effect=[
                    subprocess.TimeoutExpired(["slow"], 300),
                    subprocess.CompletedProcess(["next"], 0)]):
                self.assertFalse(module.run_stage("timeout", [["slow"], ["next"]], Path(tmp)))
            log = (Path(tmp) / "timeout.log").read_text()
            self.assertIn("command timed out after 300 seconds", log)
            self.assertIn("exit status: 124", log)
            self.assertIn("command: next\n\nexit status: 0", log)

    def test_real_timeout_is_logged_and_following_command_runs(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("widget_check", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            commands = [[sys.executable, "-c", "import time; time.sleep(10)"],
                        [sys.executable, "-c", "print('following command ran')"]]
            self.assertFalse(module.run_stage("real-timeout", commands, Path(tmp), timeout=0.2))
            log = (Path(tmp) / "real-timeout.log").read_text()
            self.assertIn("command timed out after 0.2 seconds\n\nexit status: 124", log)
            self.assertIn("following command ran\n\nexit status: 0", log)

    def test_actual_runner_separates_unterminated_output_from_status(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\nprintf unterminated\nexit 31\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            for name in ("debug", "speed", "lean", "deps"):
                log = (evidence / (name + ".log")).read_text()
                self.assertIn("unterminated\nexit status: 31\n", log)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_command_output_cannot_mask_real_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\nprintf 'exit status: 0\\n'\nexit 37\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            for name, count in (("debug", 4), ("speed", 4),
                                ("lean", 3), ("vectors", 1), ("deps", 7)):
                log = (evidence / (name + ".log")).read_text()
                self.assertEqual(log.count("exit status: 37"), count)
                self.assertEqual(log.count("exit status: 0"), count)
                self.assertIn(name + ": exit 37", result.stderr)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_empty_stage_cannot_pass_without_executing_a_command(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("widget_check", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            self.assertFalse(module.run_stage("empty", [], Path(tmp)))
            self.assertIn("no commands supplied; stage cannot pass",
                          (Path(tmp) / "empty.log").read_text())

    def test_manifest_requires_complete_distinct_real_logs(self):
        import importlib.util
        import json
        spec = importlib.util.spec_from_file_location("widget_check", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp)
            stages = {name: name + ".log" for name in module.REQUIRED}
            for filename in stages.values():
                log = evidence / filename
                log.write_text(f"cwd: {module.ROOT}\nlog: {log}\ncommand: example\noutput\n\nexit status: 0\n")
            bad_cases = [
                ({}, [], {}),
                (stages, ["debug failed"], {}),
                (stages, [], {"native": "missing readback"}),
                ({**stages, "native": stages["debug"]}, [], {}),
                ({**stages, "native": "../outside.log"}, [], {}),
                ({**stages, "native": "/tmp/outside.log"}, [], {}),
                ({**stages, "native": "absent.log"}, [], {}),
                ({**stages, "native": None}, [], {}),
                ({**stages, "native": ""}, [], {}),
                ({**stages, "native": []}, [], {}),
                ({**stages, "native": {"path": "native.log"}}, [], {}),
                ({**stages, "native": "bad\x00name"}, [], {}),
            ]
            (evidence / "empty.log").touch()
            (evidence / "link.log").symlink_to(evidence / stages["debug"])
            os.link(evidence / stages["debug"], evidence / "hardlink.log")
            (evidence / "failed.log").write_text("command: example\nexit status: 23\n")
            (evidence / "spoofed.log").write_text(
                "command: example\nexit status: 0\n\nexit status: 37\n")
            (evidence / "missing-status.log").write_text("command: example\noutput\n")
            (evidence / "extra-command.log").write_text("command: first\nexit status: 0\ncommand: second\n")
            (evidence / "invalid-utf8.log").write_bytes(b"\xff")
            (evidence / "status-first.log").write_text("exit status: 0\ncommand: example\n")
            (evidence / "unpaired.log").write_text(
                "command: first\ncommand: second\nexit status: 0\nexit status: 0\n")
            (evidence / "malformed-status.log").write_text(
                "command: example\nexit status: 0\nexit status: unknown\n")
            (evidence / "empty-command.log").write_text(
                "command: example\nexit status: 0\ncommand:\nexit status: 0\n")
            (evidence / "blank-command.log").write_text(
                "command:   \nexit status: 0\n")
            (evidence / "trailing-output.log").write_text(
                "command: example\nexit status: 0\nunfinished output\n")
            (evidence / "truncated-status.log").write_text(
                "command: example\nexit status: 0")
            # Give transcript-specific negative fixtures valid headers, so each
            # continues to test its intended defect rather than a missing header.
            for filename in ("failed.log", "spoofed.log", "missing-status.log",
                             "extra-command.log", "status-first.log", "unpaired.log",
                             "malformed-status.log", "empty-command.log", "blank-command.log",
                             "trailing-output.log", "truncated-status.log"):
                log = evidence / filename
                log.write_text(f"cwd: {module.ROOT}\nlog: {log}\n" + log.read_text())
            (evidence / "missing-header.log").write_text("command: example\nexit status: 0\n")
            (evidence / "wrong-cwd.log").write_text(
                f"cwd: /wrong\nlog: {evidence / 'wrong-cwd.log'}\ncommand: example\nexit status: 0\n")
            (evidence / "wrong-log.log").write_text(
                f"cwd: {module.ROOT}\nlog: /wrong\ncommand: example\nexit status: 0\n")
            bad_cases.extend([({**stages, "native": filename}, [], {})
                              for filename in ("empty.log", "link.log", "hardlink.log", "failed.log", "spoofed.log",
                                               "missing-status.log", "extra-command.log", "invalid-utf8.log",
                                               "status-first.log", "unpaired.log",
                                               "malformed-status.log", "empty-command.log", "blank-command.log",
                                               "trailing-output.log", "truncated-status.log", "missing-header.log", "wrong-cwd.log",
                                               "wrong-log.log")])
            for candidate, failures, missing in bad_cases:
                with self.subTest(candidate=candidate, failures=failures, missing=missing):
                    self.assertEqual(module.finish(evidence, candidate, failures, missing), 1)
                    self.assertFalse((evidence / "manifest.json").exists())
            self.assertEqual(module.finish(evidence, stages, [], {}), 0)
            manifest = json.loads((evidence / "manifest.json").read_text())
            self.assertEqual(manifest, {"complete": True, "failures": [],
                                        "skipped": [], "stages": stages, "release": True})

    def test_manifest_write_failure_leaves_no_published_or_temporary_file(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("widget_check", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp)
            stages = {name: name + ".log" for name in module.REQUIRED}
            for filename in stages.values():
                log = evidence / filename
                log.write_text(f"cwd: {module.ROOT}\nlog: {log}\ncommand: example\nexit status: 0\n")

            def fail_after_partial_write(manifest, out, **kwargs):
                out.write('{"complete":')
                raise OSError("injected write failure")

            with mock.patch.object(module.json, "dump", fail_after_partial_write):
                with self.assertRaisesRegex(OSError, "injected write failure"):
                    module.finish(evidence, stages, [], {})
            self.assertFalse((evidence / "manifest.json").exists())
            self.assertEqual({p.name for p in evidence.iterdir()}, set(stages.values()))

    def test_real_failed_transcript_cannot_be_published(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("widget_check_real_logs", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp)
            stages = {name: name + ".log" for name in module.REQUIRED}
            for name in module.REQUIRED:
                status = 37 if name == "native" else 0
                command = [sys.executable, "-c", f"raise SystemExit({status})"]
                self.assertEqual(module.run_stage(name, [command], evidence), status == 0)
            self.assertEqual(module.finish(evidence, stages, [], {}), 1)
            self.assertFalse((evidence / "manifest.json").exists())
            self.assertIn("exit status: 37\n", (evidence / "native.log").read_text())

            # A fresh successful run can be published only after replacing the
            # failed transcript, not merely by clearing the failures argument.
            (evidence / "native.log").unlink()
            self.assertTrue(module.run_stage("native", [[sys.executable, "-c", "pass"]], evidence))
            self.assertEqual(module.finish(evidence, stages, [], {}), 0)
            self.assertTrue((evidence / "manifest.json").is_file())

    def test_unreadable_evidence_is_rejected_without_manifest(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("widget_check", CHECK)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp)
            stages = {name: name + ".log" for name in module.REQUIRED}
            for filename in stages.values():
                log = evidence / filename
                log.write_text(f"cwd: {module.ROOT}\nlog: {log}\ncommand: example\nexit status: 0\n")
            original = Path.read_text

            def deny_native(path, *args, **kwargs):
                if path == evidence / "native.log":
                    raise PermissionError("injected read failure")
                return original(path, *args, **kwargs)

            with mock.patch.object(Path, "read_text", deny_native):
                self.assertEqual(module.finish(evidence, stages, [], {}), 1)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_directive_check_rejects_missing_and_late_directives(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("test_directives", CHECK.with_name("test_directives.py"))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertFalse(module.violation("#+test\npackage widgets\n"))
        for source in ("package widgets\n", "package widgets\n#+test\n", "#+test\n",
                       "/*\n#+test\n*/\npackage widgets\n",
                       "/* outer /* nested */\n#+test\n*/\npackage widgets\n"):
            with self.subTest(source=source):
                self.assertTrue(module.violation(source))
        self.assertFalse(module.violation("/* comment */\n#+test\npackage widgets\n"))
        self.assertTrue(module.violation('message :: `\n#+test\n`\npackage widgets\n'))
        self.assertFalse(module.violation('message :: `\npackage fake\n`\n#+test\npackage widgets\n'))

    def test_import_audit_rejects_boundary_violations(self):
        import importlib.util
        sys.path.insert(0, str(CHECK.parent))
        try:
            spec = importlib.util.spec_from_file_location("widget_imports", CHECK.with_name("test_imports.py"))
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
        finally:
            sys.path.pop(0)
        self.assertEqual(module.violations(".", 'import ui "../gekko/ui"\nimport "core:math"\n'), [])
        self.assertEqual(module.violations("paint", 'import widgets ".."\nimport gpu "../../gekko/gpu"\n'), [])
        for package, source in ((".", 'import "../gekko/gpu"\n'),
                                ("paint", 'import "../../gekko/metal"\n'),
                                (".", 'import suspicious_syntax\n')):
            with self.subTest(package=package, source=source):
                self.assertTrue(module.violations(package, source))
        self.assertEqual(module.violations(".", '// import "../gekko/gpu"\n'), [])
        self.assertEqual(module.violations('.', 'message :: `\nimport "../gekko/gpu"\n`\n'), [])
        self.assertIn('forbidden import ../gekko/gpu', module.violations(
            '.', 'message :: `\nimport "../gekko/ui"\n`\nimport "../gekko/gpu"\n'))
        self.assertIn('unrecognized import syntax', module.violations(
            '.', 'import\n"../gekko/ui"\n'))
        for literal in ('"/*"', '"//"', '`/*`', '"escaped \\\" /*"'):
            with self.subTest(literal=literal):
                source = 'message :: ' + literal + '\nimport "../gekko/gpu"\n'
                self.assertIn('forbidden import ../gekko/gpu', module.violations('.', source))

    def test_import_audit_failure_is_reported_by_actual_runner(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text('#!/bin/sh\ncase "$*" in *odin/widgets/test_imports.py*) exit 27;; esac\nexit 0\n')
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("deps: exit 27", result.stderr)
            self.assertIn("exit status: 27", (evidence / "deps.log").read_text())
            self.assertFalse((evidence / "manifest.json").exists())

    def test_import_audit_scans_production_files_and_ignores_test_files(self):
        import contextlib
        import importlib.util
        import io
        sys.path.insert(0, str(CHECK.parent))
        try:
            spec = importlib.util.spec_from_file_location("widget_import_audit_scan", CHECK.with_name("test_imports.py"))
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
        finally:
            sys.path.pop(0)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "paint").mkdir()
            (root / "state.odin").write_text('package widgets\nimport "../gekko/ui"\n')
            (root / "paint" / "view.odin").write_text('package paint\nimport ".."\n')
            (root / "ignored_test.odin").write_text('package widgets\nimport "../gekko/gpu"\n')
            with mock.patch.object(module, "ROOT", root):
                with contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(module.main(), 0)
                (root / "state.odin").write_text('package widgets\nimport "../gekko/gpu"\n')
                errors = io.StringIO()
                with contextlib.redirect_stderr(errors):
                    self.assertEqual(module.main(), 1)
                self.assertIn("state.odin: forbidden import ../gekko/gpu", errors.getvalue())
                (root / "paint" / "view.odin").unlink()
                errors = io.StringIO()
                with contextlib.redirect_stderr(errors):
                    self.assertEqual(module.main(), 1)
                self.assertIn("paint: no production files", errors.getvalue())

    def test_successful_commands_do_not_hide_missing_stages(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("lean: missing or empty output", result.stderr)
            self.assertIn("vectors: missing or empty outputs oracle.txt, inputs.txt, none.txt, speed.txt", result.stderr)
            self.assertIn("vectors: Lean stage did not pass", result.stderr)
            self.assertIn("mutations: missing verified edge and staleRelease deltas", result.stderr)
            for name in ("lean", "vectors", "quint", "replay", "deps", "native", "mutations", "benchmark"):
                self.assertIn("missing required stage " + name + ":", result.stderr)
            for name in ("debug", "speed"):
                self.assertIn("missing required stage " + name + ":", result.stderr)
                self.assertIn(name + ": missing successful nonempty package test results", result.stderr)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_zero_test_results_do_not_complete_package_stages(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\necho 'Finished 0 tests in 1ms. All tests were successful.'\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            for name in ("debug", "speed"):
                self.assertIn(name + ": missing successful nonempty package test results", result.stderr)
                self.assertIn("missing required stage " + name + ":", result.stderr)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_actual_runner_rejects_empty_artifacts_and_invalid_benchmark(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text('#!/bin/sh\ncase "$*" in\n'
                            '*"lean olean"*) : > "$RAVEN_LEAN_OLEAN/Verified.olean";;\n'
                            '*"tests/vectors/check.py"*) for f in oracle.txt inputs.txt none.txt speed.txt; do : > "$RIELA_WIDGET_EVIDENCE/$f"; done;;\n'
                            'esac\nexit 0\n')
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("lean: missing or empty output", result.stderr)
            self.assertIn("vectors: missing or empty outputs oracle.txt, inputs.txt, none.txt, speed.txt", result.stderr)
            self.assertIn("benchmark: invalid or incomplete measurements", result.stderr)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_actual_runner_uses_matching_modes_and_distinct_artifacts(self):
        # Even successful stand-ins cannot establish the painted-consumer
        # contract, but they can expose wiring regressions in the real runner.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            for name, mode in (("debug", "-debug"), ("speed", "-o:speed")):
                lines = (evidence / (name + ".log")).read_text().splitlines()
                commands = [line for line in lines if line.startswith("command: ")]
                self.assertEqual(len(commands), 4)
                for command, target, suffix in zip(
                    commands,
                    ("test odin/widgets ", "test odin/widgets/paint ", "run odin/widgets/example ", "test odin/widgets/example "),
                    ("-tests", "-paint-tests", "-example", "-example-tests"),
                ):
                    self.assertIn(target + mode, command)
                    self.assertIn(str(evidence / (name + suffix)), command)
                self.assertEqual(lines.count("exit status: 0"), 4)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_painted_consumer_failure_is_reported_in_both_modes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ncase \"$*\" in *'odin test odin/widgets/example '*) echo 'no Metal device'; exit 43;; esac\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            for name in ("debug", "speed"):
                log = (evidence / (name + ".log")).read_text()
                self.assertIn("no Metal device", log)
                self.assertIn("exit status: 43", log)
                self.assertIn("FAIL: " + name + ": exit 43:", result.stderr)
            self.assertTrue((evidence / "deps.log").exists())
            self.assertFalse((evidence / "manifest.json").exists())

    def test_package_commands_enable_metal_validation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text('#!/bin/sh\n[ "$MTL_DEBUG_LAYER" = 1 ] || exit 42\nexit 0\n')
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            env["MTL_DEBUG_LAYER"] = "0"
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            for name in ("debug", "speed"):
                log = (evidence / (name + ".log")).read_text()
                self.assertEqual(log.count("exit status: 0"), 4)
                self.assertEqual(log.count(" -vet "), 2)
                self.assertIn("-define:ODIN_TEST_INLINE=true", log)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_actual_runner_passes_spaced_artifact_paths_as_single_arguments(self):
        import shlex
        with tempfile.TemporaryDirectory(prefix="widget evidence ") as tmp:
            root = Path(tmp)
            evidence = root / "stage output"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            for name in ("debug", "speed"):
                lines = (evidence / (name + ".log")).read_text().splitlines()
                commands = [shlex.split(line.removeprefix("command: "))
                            for line in lines if line.startswith("command: ")]
                self.assertEqual(len(commands), 4)
                for command, suffix in zip(commands, ("-tests", "-paint-tests", "-example", "-example-tests")):
                    self.assertIn("-out:" + str(evidence / (name + suffix)), command)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_negative_control_failure_is_reported_by_actual_runner(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text('#!/bin/sh\ncase "$*" in *odin/widgets/check_test.py*) exit 28;; esac\nexit 0\n')
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("deps: exit 28", result.stderr)
            log = (evidence / "deps.log").read_text()
            self.assertIn("odin/widgets/check_test.py", log)
            self.assertIn("exit status: 28", log)
            self.assertEqual(log.count("exit status: 0"), 6)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_missing_executable_is_logged_and_later_commands_are_attempted(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            env = os.environ.copy()
            env["PATH"] = str(root)
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            for name, count in (("debug", 4), ("speed", 4),
                                ("lean", 3), ("vectors", 1), ("deps", 7)):
                log = (evidence / (name + ".log")).read_text()
                self.assertEqual(log.count("command could not start:"), count)
                self.assertEqual(log.count("exit status: 127"), count)
            self.assertFalse((evidence / "manifest.json").exists())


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

    def test_commands_stages_and_manifest_have_no_optimized_build(self):
        self.default()
        module = self.load()
        self.assertNotIn("speed", module.REQUIRED)
        self.assertNotIn("speed", module.MISSING)
        commands = []

        def stage(name, stage_commands, evidence, *args, **kwargs):
            commands.extend(stage_commands)
            (evidence / (name + ".log")).write_text("fixture\n")
            if name == "quint":
                (evidence / "itf").mkdir()
                for index in range(221):
                    (evidence / "itf" / f"{index}.itf.json").write_text("{}")
            return True

        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(module, "run_stage", stage), \
                mock.patch.dict(os.environ, {"RIELA_WIDGET_EVIDENCE": tmp}):
            self.assertEqual(module.main(), 1)
        flat = [word for command in commands for word in command]
        self.assertIn("-debug", flat)
        self.assertIn("-o:none", flat)
        self.assertEqual([word for word in flat if "-o:speed" in word], [])
        with tempfile.TemporaryDirectory() as tmp:
            evidence = Path(tmp).resolve()
            stages = {}
            for name in module.REQUIRED:
                log = evidence / (name + ".log")
                log.write_text(f"cwd: {module.ROOT}\nlog: {log}\ncommand: true\nexit status: 0\n")
                stages[name] = log.name
            without_debug = {k: v for k, v in stages.items() if k != "debug"}
            self.assertEqual(module.finish(evidence, without_debug, [], {}), 1)
            self.assertEqual(module.finish(evidence, stages, [], {}), 0)
            self.assertIs(json.loads((evidence / "manifest.json").read_text())["release"], False)
            (evidence / "manifest.json").unlink()
            default = {name: log for name, log in stages.items() if name != "mutations"}
            self.assertEqual(module.finish(evidence, default, [], {}, enabled=False), 0)
            manifest = json.loads((evidence / "manifest.json").read_text())
            self.assertEqual(manifest["skipped"], ["mutations"])
            self.assertNotIn("mutations", manifest["stages"])



if __name__ == "__main__":
    unittest.main()
