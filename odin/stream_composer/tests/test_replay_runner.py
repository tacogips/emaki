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
check_spec = importlib.util.spec_from_file_location('composer_replay_gate', TOOL.parents[1] / 'check.py')
checker = importlib.util.module_from_spec(check_spec)
check_spec.loader.exec_module(checker)


class SubprocessControls(unittest.TestCase):
    def test_replay_source_changes_and_subprocess_failure_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ('odin/base.odin', 'vendor/gekko/base.odin', 'vendor/raven/base.odin',
                         'odin/stream_composer/stream_composer.qnt',
                         'odin/stream_composer/tools/verify_replay.py',
                         'odin/stream_composer/check.py',
                         'scripts/odin_paths.py', '.raven/raven'):
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('original')
            stage = root / 'stage'
            stage.mkdir()
            with patch.object(checker, 'ROOT', root):
                for change in ('none', 'add', 'remove', 'modify', 'failure'):
                    target = root / 'vendor/gekko/base.odin'
                    extra = root / 'vendor/gekko/extra.odin'
                    target.write_text('original')
                    extra.unlink(missing_ok=True)
                    def run(command, timeout):
                        if change == 'add': extra.write_text('new')
                        if change == 'remove': target.unlink()
                        if change == 'modify': target.write_text('changed')
                        return 'result', 9 if change == 'failure' else 0
                    with self.subTest(change=change), patch.object(checker, 'run_stage', side_effect=run), \
                         patch.object(checker, 'replay_evidence', return_value=True):
                        self.assertEqual(checker.replay_stage(stage), change == 'none')
                        log = (root / 'replay.log').read_text()
                        self.assertIn('exit ' + ('9' if change == 'failure' else '0'), log)
                        self.assertIn('inputs unchanged: ' + str(change in ('none', 'failure')), log)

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

    def test_isolated_scratch_uses_build_root_then_falls_back(self):
        real = tempfile.TemporaryDirectory
        with tempfile.TemporaryDirectory() as directory:
            primary = Path(directory) / 'build-root'
            primary.mkdir()
            calls = []
            def flaky(prefix=None, dir=None):
                calls.append(dir)
                if len(calls) == 1:
                    raise PermissionError('denied')
                return real(prefix=prefix, dir=dir)
            with patch.object(runner.subprocess, 'check_output', return_value=str(primary)), \
                 patch.object(runner.tempfile, 'TemporaryDirectory', side_effect=flaky):
                with runner.isolated_scratch() as scratch:
                    self.assertTrue(Path(scratch).is_dir())
                    self.assertEqual(Path(scratch).parent, runner.ROOT / '.raven')
                    self.assertEqual(runner.os.environ['TMPDIR'], scratch)
                self.assertFalse(Path(scratch).exists())
            self.assertEqual(calls, [str(primary), str(runner.ROOT / '.raven')])
            calls.clear()
            with patch.object(runner.subprocess, 'check_output', return_value=str(primary)), \
                 patch.object(runner.tempfile, 'TemporaryDirectory', side_effect=lambda prefix=None, dir=None: real(prefix=prefix, dir=dir)):
                with runner.isolated_scratch() as scratch:
                    self.assertEqual(Path(scratch).parent, primary)
            with patch.object(runner.subprocess, 'check_output', return_value=str(primary)), \
                 patch.object(runner.tempfile, 'TemporaryDirectory', side_effect=OSError('denied')):
                with self.assertRaises(OSError):
                    with runner.isolated_scratch():
                        pass

    def test_timeout_and_launch_failure_are_logged_and_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            for error in (subprocess.TimeoutExpired('command', 600, output=b'partial'), OSError('missing')):
                with self.subTest(error=error), patch.object(runner.subprocess, 'run', side_effect=error):
                    with self.assertRaises(RuntimeError):
                        runner.run(Path(directory), 'case', 'command')
                    self.assertIn('exit: unavailable', (Path(directory) / 'case.log').read_text())


if __name__ == '__main__':
    unittest.main()
