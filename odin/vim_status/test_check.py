#!/usr/bin/env python3
"""Exercise the production evidence path gate with real filesystem objects."""
import os
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check


class EvidencePathTests(unittest.TestCase):
    def test_stage_log_inventory(self):
        with tempfile.TemporaryDirectory(dir=check.RAVEN) as directory:
            out = Path(directory)
            stages = {stage: stage + '.log' for stage in check.STAGES}
            for name in stages.values():
                (out / name).write_text('completed\n')
            check.validate_stage_logs(out, stages)
            for invalid in (dict(list(stages.items())[1:]),
                            dict(stages, lean=stages['vectors']),
                            dict(stages, lean='../outside'),
                            dict(stages, lean='/tmp/outside')):
                with self.assertRaises(ValueError):
                    check.validate_stage_logs(out, invalid)
            log = out / stages['lean']
            log.write_text('')
            with self.assertRaises(ValueError):
                check.validate_stage_logs(out, stages)
            log.unlink()
            with self.assertRaises(ValueError):
                check.validate_stage_logs(out, stages)
            log.symlink_to(out / stages['vectors'])
            with self.assertRaises(ValueError):
                check.validate_stage_logs(out, stages)
            log.unlink()
            os.link(out / stages['vectors'], log)
            with self.assertRaises(ValueError):
                check.validate_stage_logs(out, stages)

    def test_bounded_command(self):
        with tempfile.TemporaryFile(mode='w+') as log:
            self.assertEqual(check.run_bounded([sys.executable, '-c', 'print("done")'], log, dict(os.environ), 5), 0)
            self.assertEqual(check.run_bounded([sys.executable, '-c', 'import time; time.sleep(10)'], log, dict(os.environ), 0.1), 124)
            log.seek(0)
            self.assertIn('command exceeded', log.read())

    def test_gate(self):
        check.RAVEN.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='vim-status-path-test-', dir=check.RAVEN) as name:
            base = Path(name)
            empty = base / 'empty'
            empty.mkdir()
            filled = base / 'filled'
            filled.mkdir()
            (filled / 'old').write_text('old')
            alias = base / 'alias'
            alias.symlink_to(empty, target_is_directory=True)
            nested = base / 'nested'
            nested.mkdir()
            (nested / 'child').mkdir()
            parent_alias = base / 'parent-alias'
            parent_alias.symlink_to(nested, target_is_directory=True)
            regular = base / 'regular'
            regular.write_text('not a directory')
            for raw in ('', 'relative', str(check.RAVEN), str(filled), str(alias),
                        str(parent_alias / 'child'), str(regular),
                        str(base / '..' / 'outside'), str(base / 'missing'), '/private/tmp'):
                with self.subTest(path=raw), patch.dict(os.environ, {'EMAKI_VIM_STATUS_EVIDENCE': raw}):
                    with self.assertRaises(ValueError):
                        check.evidence_path()
            with patch.dict(os.environ, {'EMAKI_VIM_STATUS_EVIDENCE': str(empty)}):
                self.assertEqual(check.evidence_path(), empty)

    def test_diagnostics(self):
        for text in ('gputest.init: Unavailable', 'gt.init(foo) Unavailable', 'no Metal device available',
                     'Memory leak detected', '3 tests skipped', 'check skipped',
                     '1 allocation leaked', '10 leaked allocations', '2 resources leaked', '1 leaked resource',
                     '2 leaked objects', '1 skipped test',
                     '2 leaks', '1 leak(s)', '16 bytes leaked', '2 leaked blocks',
                     'bad frees: 1', '1 bad free', '2 bad frees', '3 tests failed',
                     'Metal validation error: invalid resource', 'Validation error: invalid resource', 'SKIP: native fixture',
                     'Skipping: device unavailable', '[SKIPPED] native fixture',
                     '[skip] no device', '0 tests executed',
                     'SKIPPED: no device', '1 test(s) skipped', '2 checks(s) skipped',
                     '0 checks passed', 'tests: 0', 'checks=0',
                     'Ran 0 tests in 0.000s', 'executed 0 checks', '0 tests were run',
                     '1 test was skipped', '2 checks were skipped', 'tests skipped: 3',
                     '1 test(s) was skipped', 'skipped 2 checks', 'OK (skipped=1)',
                     'FAIL: pixel mismatch', 'ERROR: native fixture',
                     '[ERROR] --- native fixture failed', '[FAIL] pixel mismatch',
                     'FAILED (failures=1)', 'FAILED: assertion', 'FAIL', 'FAILED', 'ERROR', 'SKIP', 'SKIPPED'):
            with self.subTest(text=text):
                self.assertTrue(check.bad_diagnostics(text))
        for text in ('panic: invalid resource', 'fatal error: native backend',
                     'SKIP device unavailable', 'SKIPPING native fixture'):
            with self.subTest(text=text):
                self.assertTrue(check.bad_diagnostics(text))
        for text in ('tests failed: 1', 'checks failed=2', '1 test(s) failed',
                     '0 test(s) passed', '0 check(s) executed',
                     '1 test was failed', '2 checks were failed', 'errors: 1',
                     'failed=2', '1 error', '2 failures'):
            with self.subTest(text=text):
                self.assertTrue(check.bad_diagnostics(text))
        for text in ('0 tests skipped', 'all tests passed', 'no memory leaks',
                     '0 leaks', '0 leaked resources', '0 leaked allocations', 'bad frees: 0', '0 bad frees', '0 tests failed', 'tests skipped: 0',
                     'tests failed: 0', '0 test(s) failed', 'OK (skipped=0)',
                     'errors: 0', '0 errors', '0 failures'):
            with self.subTest(text=text):
                self.assertFalse(check.bad_diagnostics(text))

    def test_exact_suite_inventory(self):
        summary = lambda n: f'Finished {n} tests in 1ms. All tests were successful.\n'
        self.assertTrue(check.exact_odin_test_counts(summary(22) + summary(23)))
        for output in (summary(18), summary(16) + summary(20),
                       summary(18) + summary(22), summary(23) + summary(18),
                       summary(18) + summary(23) + summary(1), ''):
            with self.subTest(output=output):
                self.assertFalse(check.exact_odin_test_counts(output))


if __name__ == '__main__':
    unittest.main()
