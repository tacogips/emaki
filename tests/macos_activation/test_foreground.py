"""The LaunchServices process is never the source of the tested app's exit code."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import foreground


class Supervision(unittest.TestCase):
    def test_actual_status_and_streams(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(subprocess, "run") as launcher:
            app = Path(folder) / "Focus.app"
            for code in (0, 1, 2, 37):
                child = [sys.executable, "-c", f"import sys; print('out'); print('err',file=sys.stderr); sys.exit({code})"]
                result = foreground.run(app, child, timeout=10, cwd=folder, env=os.environ)
                self.assertEqual((result.returncode, result.stdout, result.stderr), (code, b"out\n", b"err\n"))
                self.assertEqual(launcher.call_args.args[0][:-1], ["/usr/bin/open", "-W", "-n", app, "--args"])

    def test_launch_failure_and_watchdog_reap_child(self):
        for error in (subprocess.CalledProcessError(1, "open"), None):
            with self.subTest(error=error), tempfile.TemporaryDirectory() as folder, \
                    patch.object(subprocess, "run", side_effect=error) as launcher:
                with self.assertRaises(type(error) if error else subprocess.TimeoutExpired):
                    foreground.run(Path(folder) / "Focus.app", [sys.executable, "-c", "import signal; signal.pause()"],
                                   timeout=0.5, cwd=folder, env=os.environ)
                with self.assertRaises(ChildProcessError):
                    os.waitpid(int(launcher.call_args.args[0][-1]), os.WNOHANG)
