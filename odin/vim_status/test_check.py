#!/usr/bin/env python3
"""Exercise the production evidence path gate with real filesystem objects."""
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check


class EvidencePathTests(unittest.TestCase):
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
                     '2 leaks', 'bad frees: 1', '3 tests failed',
                     'Metal validation error: invalid resource', 'Validation error: invalid resource', 'SKIP: native fixture',
                     'Skipping: device unavailable', '[SKIPPED] native fixture',
                     '[skip] no device', '0 tests executed',
                     'SKIPPED: no device', '1 test(s) skipped', '2 checks(s) skipped',
                     '0 checks passed', 'tests: 0', 'checks=0',
                     '1 test was skipped', '2 checks were skipped', 'tests skipped: 3',
                     '1 test(s) was skipped', 'skipped 2 checks'):
            with self.subTest(text=text):
                self.assertTrue(check.bad_diagnostics(text))
        for text in ('tests failed: 1', 'checks failed=2', '1 test(s) failed',
                     '0 test(s) passed', '0 check(s) executed'):
            with self.subTest(text=text):
                self.assertTrue(check.bad_diagnostics(text))
        for text in ('0 tests skipped', 'all tests passed', 'no memory leaks',
                     '0 leaks', 'bad frees: 0', '0 tests failed', 'tests skipped: 0',
                     'tests failed: 0', '0 test(s) failed'):
            with self.subTest(text=text):
                self.assertFalse(check.bad_diagnostics(text))

    def test_exact_suite_inventory(self):
        summary = lambda n: f'Finished {n} tests in 1ms. All tests were successful.\n'
        self.assertTrue(check.exact_odin_test_counts(summary(16) + summary(19)))
        for output in (summary(16), summary(15) + summary(19),
                       summary(16) + summary(18), summary(19) + summary(16),
                       summary(16) + summary(19) + summary(1), ''):
            with self.subTest(output=output):
                self.assertFalse(check.exact_odin_test_counts(output))


if __name__ == '__main__':
    unittest.main()
