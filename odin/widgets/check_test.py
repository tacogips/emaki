"""Independent controls for the executable verification entry point."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

CHECK = Path(__file__).with_name("check.py").resolve()


class GateTest(unittest.TestCase):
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
            self.assertIn("lean-partial, deps-partial, debug, speed", result.stderr)
            for name in ("lean-partial", "deps-partial", "debug", "speed"):
                log = (evidence / (name + ".log")).read_text()
                count = 3 if name in ("debug", "speed") else 2
                self.assertEqual(log.count("intentional command failure"), count)
                self.assertEqual(log.count("exit status: 23"), count)
            self.assertIn("tests/gpu_boundary.py", (evidence / "deps-partial.log").read_text())
            for name in ("debug", "speed"):
                log = (evidence / (name + ".log")).read_text()
                self.assertIn("odin test odin/widgets", log)
                self.assertIn("odin test odin/widgets/paint", log)
                self.assertIn("odin run odin/widgets/example", log)
            self.assertFalse((evidence / "manifest.json").exists())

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
            self.assertIn("deps-partial: exit 17", result.stderr)
            self.assertIn("exit status: 17", (evidence / "deps-partial.log").read_text())
            self.assertEqual((evidence / "speed.log").read_text().count("exit status: 0"), 3)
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
            self.assertIn("deps-partial: exit 18", result.stderr)
            self.assertIn("exit status: 18", (evidence / "deps-partial.log").read_text())
            self.assertEqual((evidence / "speed.log").read_text().count("exit status: 0"), 3)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_one_failed_command_does_not_stop_later_commands(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            evidence = root / "evidence"
            evidence.mkdir()
            fake = root / "mise"
            fake.write_text("#!/bin/sh\ncase \"$*\" in *'test odin/widgets -debug'*) exit 19;; esac\nexit 0\n")
            fake.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(root) + os.pathsep + env.get("PATH", "")
            result = self.invoke(evidence, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("debug: exit 19", result.stderr)
            self.assertIn("exit status: 0", (evidence / "speed.log").read_text())
            self.assertFalse((evidence / "manifest.json").exists())
            before = {p.name: p.read_bytes() for p in evidence.iterdir()}
            again = self.invoke(evidence, env)
            self.assertNotEqual(again.returncode, 0)
            self.assertIn("empty", again.stderr)
            self.assertEqual(before, {p.name: p.read_bytes() for p in evidence.iterdir()})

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
            self.assertEqual(debug.count("exit status: 0"), 2)
            self.assertEqual((evidence / "speed.log").read_text().count("exit status: 0"), 3)
            self.assertFalse((evidence / "manifest.json").exists())

    def test_directive_check_rejects_missing_and_late_directives(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location("test_directives", CHECK.with_name("test_directives.py"))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertFalse(module.violation("#+test\npackage widgets\n"))
        for source in ("package widgets\n", "package widgets\n#+test\n", "#+test\n"):
            with self.subTest(source=source):
                self.assertTrue(module.violation(source))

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
            for name in ("lean", "vectors", "quint", "replay", "deps", "native", "mutations", "benchmark"):
                self.assertIn(name, result.stderr)
            self.assertFalse((evidence / "manifest.json").exists())


if __name__ == "__main__":
    unittest.main()
