"""Contract tests for the headless and missing-native checker stages."""
import contextlib
import importlib.util
import io
from pathlib import Path
import types
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location('editor_video_check', Path(__file__).resolve().parents[1] / 'check.py')
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class CheckerStages(unittest.TestCase):
    def test_capacity_controls_require_complete_unskipped_summary(self):
        good = 'Ran 2 tests in 1s\n\nOK\n'
        for output, code, expected in ((good, 0, True), (good, 1, False),
                                       ('', 0, False), (good + good, 0, False),
                                       (good.replace('2 tests', '1 test'), 0, False),
                                       (good.replace('OK', 'OK (skipped=1)'), 0, False)):
            with self.subTest(output=output, code=code), mock.patch.object(
                    check.subprocess, 'run', return_value=types.SimpleNamespace(stdout=output, returncode=code)) as run:
                with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(check.capacity_controls(), expected)
                self.assertIn('test_capacity_runner.py', run.call_args.args[0])
        with mock.patch.object(check.subprocess, 'run', side_effect=OSError('missing')):
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                self.assertFalse(check.capacity_controls())

    def test_checker_contracts_require_complete_unskipped_summary(self):
        good = 'mock output\nOK\nRan 13 tests in 1s\n\nOK\n'
        for output, code, expected in ((good, 0, True), (good, 1, False),
                                       (good.replace('13 tests', '12 tests'), 0, False),
                                       (good + 'Ran 13 tests in 1s\nOK\n', 0, False),
                                       (good.replace('\n\nOK\n', '\n\nOK (skipped=1)\n'), 0, False)):
            with self.subTest(output=output, code=code), mock.patch.object(
                    check.subprocess, 'run', return_value=types.SimpleNamespace(stdout=output, returncode=code)):
                with contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(check.checker_contracts(), expected)

    def invoke_host(self, output, code=0):
        result = types.SimpleNamespace(stdout=output, returncode=code)
        with mock.patch.object(check.subprocess, 'run', return_value=result) as run:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                passed = check.host_regressions()
        return passed, run.call_args.args[0]

    def test_host_requires_placement_regression_and_complete_output(self):
        output = 'Memory tracking is enabled.\nFinished 12 tests in 1s\nAll tests were successful.\n'
        passed, command = self.invoke_host(output)
        self.assertTrue(passed)
        self.assertIn('editor_video.replacement_capture_revokes_prior_placement', command[-1])
        self.assertIn('editor_video.uncertain_region_requires_terminal_evidence', command[-1])
        for incomplete in (output.replace('12 tests', '11 tests'), output.replace('All tests were successful.', ''), output.replace('Memory tracking is enabled.', '')):
            self.assertFalse(self.invoke_host(incomplete)[0])
        self.assertFalse(self.invoke_host(output, 1)[0])

    def test_missing_native_stage_is_red(self):
        good = 'Memory tracking is enabled.\nFinished 2 tests in 1s\nAll tests were successful.\n'
        for output, code in ((good, 0), ('', 0), (good, 1),
                             (good.replace('2 tests', '1 test'), 0)):
            with mock.patch.object(check.subprocess, 'run', return_value=types.SimpleNamespace(stdout=output, returncode=code)) as run:
                with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    self.assertFalse(check.native_acceptance())
                command = run.call_args.args[0]
                self.assertIn('editor_video.undo_revokes_pending_clip_before_redo_and_playback', command[-1])
                self.assertIn('editor_video.software_movie_uses_copy_region', command[-1])
                self.assertIn('-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', command)

    def test_shutdown_requires_tracked_single_test_success(self):
        good = 'Memory tracking is enabled.\nFinished 1 test in 1ms\nThe test was successful.\n'
        for output, code in ((good, 0), (good, 1), ('', 0), (good + good, 0),
                             (good.replace('1 test', '0 tests'), 0),
                             (good.replace('Memory tracking is enabled.', ''), 0),
                             (good.replace('The test was successful.', ''), 0)):
            with self.subTest(output=output, code=code), mock.patch.object(
                    check.subprocess, 'run', return_value=types.SimpleNamespace(stdout=output, returncode=code)) as run:
                with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    self.assertEqual(check.shutdown_regression(), output == good and code == 0)
                self.assertIn('editor_video.window_close_revokes_authority_before_drain', run.call_args.args[0][-1])
        with mock.patch.object(check.subprocess, 'run', side_effect=OSError('missing')):
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                self.assertFalse(check.shutdown_regression())


if __name__ == '__main__':
    unittest.main()
