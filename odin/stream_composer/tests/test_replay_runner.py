"""Independent controls for the Quint/replay subprocess gate."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

TOOL = Path(__file__).resolve().parents[1] / 'tools/verify_replay.py'
spec = importlib.util.spec_from_file_location('verify_replay', TOOL)
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class SubprocessControls(unittest.TestCase):
    def test_status_diagnostics_and_specific_negative_result(self):
        cases = [(0, 'ok', None, True), (1, 'ok', None, False),
                 (0, 'warning: skipped', None, False),
                 (1, 'expected rejection', 'expected rejection', True),
                 (0, 'expected rejection', 'expected rejection', False),
                 (1, 'unrelated error', 'expected rejection', False),
                 (1, 'expected rejection\nexpected rejection', 'expected rejection', False),
                 (1, 'expected rejection\nwarning: bad', 'expected rejection', False)]
        with tempfile.TemporaryDirectory() as directory:
            for code, output, reject, accepted in cases:
                with self.subTest(code=code, output=output), patch.object(
                        runner.subprocess, 'run', return_value=subprocess.CompletedProcess([], code, output)):
                    if accepted:
                        runner.run(Path(directory), 'case', 'command', reject=reject)
                    else:
                        with self.assertRaises(RuntimeError):
                            runner.run(Path(directory), 'case', 'command', reject=reject)
                    self.assertIn('exit ' + str(code), (Path(directory) / 'case.log').read_text())

    def test_timeout_and_launch_failure_are_logged_and_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            for error in (subprocess.TimeoutExpired('command', 600, output=b'partial'), OSError('missing')):
                with self.subTest(error=error), patch.object(runner.subprocess, 'run', side_effect=error):
                    with self.assertRaises(RuntimeError):
                        runner.run(Path(directory), 'case', 'command')
                    self.assertIn('exit: unavailable', (Path(directory) / 'case.log').read_text())


if __name__ == '__main__':
    unittest.main()
