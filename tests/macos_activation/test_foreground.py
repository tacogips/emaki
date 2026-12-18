"""The LaunchServices process is never the source of the tested app's exit code."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import foreground

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from raven_workflow import scratch_run


class Supervision(unittest.TestCase):
    def setUp(self):
        root = scratch_run()
        self.addCleanup(root.cleanup)
        env = patch.dict(os.environ, ODIN_BUILD_ROOT=root.name, TMPDIR=root.name,
                         TMP=root.name, TEMP=root.name)
        env.start()
        self.addCleanup(env.stop)

    def test_contended_child_never_starts(self):
        with foreground.exclusive(["owner"], 5), patch.object(subprocess, "Popen") as spawn:
            with self.assertRaises(subprocess.TimeoutExpired):
                foreground.run(Path("Focus.app"), ["blocked"], timeout=0.05, cwd=".", env=os.environ)
            spawn.assert_not_called()

    def test_competing_process_and_exception_release(self):
        script = """import foreground,subprocess,sys
try:
    with foreground.exclusive(["other"], 0.1):
        sys.exit(0)
except subprocess.TimeoutExpired:
    sys.exit(7)
"""
        def other():
            return subprocess.run([sys.executable, "-B", "-c", script],
                                  cwd=Path(__file__).parent, timeout=5).returncode

        with self.assertRaisesRegex(RuntimeError, "forced"):
            with foreground.exclusive(["owner"], 5):
                self.assertEqual(other(), 7)
                raise RuntimeError("forced")
        self.assertEqual(other(), 0)

    def test_wait_then_acquire_uses_original_deadline(self):
        import fcntl
        with patch.object(fcntl, "flock", side_effect=[BlockingIOError(), None]) as lock, \
                patch.object(foreground.time, "sleep") as pause, \
                patch.object(foreground.time, "monotonic", side_effect=[10, 11, 12]):
            with foreground.exclusive(["queued"], 5) as deadline:
                self.assertEqual(deadline, 15)
        self.assertEqual(lock.call_count, 2)
        pause.assert_called_once()

    def test_expired_before_activation(self):
        with patch.object(subprocess, "Popen") as proc, patch.object(subprocess, "run") as launch:
            with self.assertRaises(subprocess.TimeoutExpired):
                foreground._run(Path(os.environ["ODIN_BUILD_ROOT"]) / "Focus.app",
                                ["app"], ".", os.environ, 0)
            launch.assert_not_called()
            proc.return_value.__enter__.return_value.kill.assert_called_once()

    def test_held_through_child_wait(self):
        def wait(timeout):
            with self.assertRaises(subprocess.TimeoutExpired):
                with foreground.exclusive(["other"], 0.05):
                    self.fail("child still owns focus")
            return 0
        with patch.object(subprocess, "Popen") as proc, patch.object(subprocess, "run"):
            proc.return_value.__enter__.return_value.wait.side_effect = wait
            result = foreground.run(Path(os.environ["ODIN_BUILD_ROOT"]) / "Focus.app",
                                    ["app"], timeout=5, cwd=".", env=os.environ)
            self.assertEqual(result.returncode, 0)

    def test_actual_status_and_streams(self):
        with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as folder, patch.object(subprocess, "run") as launcher:
            app = Path(folder) / "Focus.app"
            for code in (0, 1, 2, 37):
                child = [sys.executable, "-c", f"import sys; print('out'); print('err',file=sys.stderr); sys.exit({code})"]
                result = foreground.run(app, child, timeout=10, cwd=folder, env=os.environ)
                self.assertEqual((result.returncode, result.stdout, result.stderr), (code, b"out\n", b"err\n"))
                self.assertEqual(launcher.call_args.args[0][:-1], ["/usr/bin/open", "-W", "-n", app, "--args"])

    def test_launch_failure_and_watchdog_reap_child(self):
        for error in (subprocess.CalledProcessError(1, "open"), None):
            with self.subTest(error=error), tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as folder, \
                    patch.object(subprocess, "run", side_effect=error) as launcher:
                with self.assertRaises(type(error) if error else subprocess.TimeoutExpired):
                    foreground.run(Path(folder) / "Focus.app", [sys.executable, "-c", "import signal; signal.pause()"],
                                   timeout=0.5, cwd=folder, env=os.environ)
                with self.assertRaises(ChildProcessError):
                    os.waitpid(int(launcher.call_args.args[0][-1]), os.WNOHANG)
