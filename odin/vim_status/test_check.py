#!/usr/bin/env python3
"""Exercise the production evidence path gate with real filesystem objects."""
import json
import os
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check
import mutation_check


class EvidencePathTests(unittest.TestCase):
    def test_replay_inventory(self):
        with tempfile.TemporaryDirectory(dir=check.RAVEN) as directory:
            root = Path(directory)
            for i in range(100):
                (root / f'{i}.itf.json').write_text(json.dumps({'states': [{}] * 61}))
            with self.assertRaisesRegex(ValueError, 'missing traces'):
                check.replay_inventory(root)
            for i, witness in enumerate(check.QUINT_WITNESSES):
                (root / f'directed_{witness}_{i}.itf.json').write_text('{"states":[{},{}]}')
            self.assertEqual(len(check.replay_inventory(root)), 100 + len(check.QUINT_WITNESSES))
            extra = root / f'directed_{witness}_999.itf.json'
            extra.write_text('{"states":[{},{}]}')
            with self.assertRaisesRegex(ValueError, 'repeated trace'):
                check.replay_inventory(root)
            extra.unlink()
            (root / '33.itf.json').write_text('{"states":[{},{}]}')
            with self.assertRaisesRegex(ValueError, 'incomplete trace'):
                check.replay_inventory(root)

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

    def test_aggregate_deadline(self):
        self.assertEqual(check.command_timeout('native', ['mise', 'run', 'test:mac']), 900)
        for stage, task in [('editor', 'smoke:mac'), ('editor', 'smoke:mac-vim'),
                            ('native', 'test:metalview')]:
            self.assertEqual(check.command_timeout(stage, ['mise', 'run', task]), 180)

    def test_editor_smokes(self):
        summary = 'emaki: smoke passed (19 steps, 20 frames)\n'
        rendered = 'emaki: smoke-vim status bar rendered: uploads=6 textures=6 cells=6 leases=0 readers=0\n'
        self.assertTrue(check.editor_smokes_passed(summary * 3 + rendered))
        for bad in (summary * 2 + rendered, summary * 3, summary * 3 + rendered * 2,
                    summary * 3 + rendered.replace('leases=0', 'leases=1'),
                    summary * 3 + rendered.replace('uploads=6', 'uploads=0')):
            self.assertFalse(check.editor_smokes_passed(bad))

    def test_pixel_pair_summary(self):
        pair = f'Finished {len(check.PIXEL_TESTS)} tests in 79.602ms. All tests were successful.\n'
        self.assertTrue(check.pixel_suite_passed(pair))
        self.assertTrue(check.pixel_pair_passed(pair))
        for bad in ('', pair * 2, pair.replace(f'{len(check.PIXEL_TESTS)} tests', '1 test'),
                    pair.replace(f'{len(check.PIXEL_TESTS)} tests', '2 tests'), 'skipped ' + pair):
            self.assertFalse(check.pixel_suite_passed(bad))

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

    def test_failed_mutation_baseline_stops_before_any_edits(self):
        with tempfile.TemporaryDirectory(dir=check.RAVEN) as directory:
            work = Path(directory).resolve() / "isolated"
            tool = str(Path(sys.executable).resolve())
            with patch.object(mutation_check.subprocess, "check_output", return_value=tool + "\n") as lookup, \
                    patch.object(mutation_check, "run_suite", return_value=(1, "build failed")) as run, \
                    patch("builtins.print"):
                self.assertEqual(mutation_check.main(["--work-dir", str(work)]), 1)
            lookup.assert_called_once_with(["mise", "which", "odin"], cwd=mutation_check.ROOT,
                                           text=True, timeout=mutation_check.TIMEOUT)
            run.assert_called_once_with(work, "baseline", tool)

    def test_mutation_table(self):
        self.assertEqual(tuple(m[0] for m in mutation_check.MUTANTS), check.MUTANT_NAMES)
        self.assertEqual(set(check.MISSING), set())
        cache_qnt = (check.ROOT / 'odin/vim_status/cache.qnt').read_text()
        for witness in check.QUINT_WITNESSES:
            with self.subTest(witness=witness):
                self.assertIn(f'run {witness} =', cache_qnt)
        self.assertIn('capacityPressure', check.QUINT_WITNESSES)
        test_sources = ''.join(p.read_text() for p in check.ROOT.joinpath('odin/vim_status').glob('*_test.odin'))
        for name, rel, old, new, test, fragment in mutation_check.MUTANTS:
            with self.subTest(mutant=name):
                self.assertEqual((check.ROOT / rel).read_text().count(old), 1)
                self.assertNotEqual(old, new)
                self.assertIn(test + ' :: proc', test_sources)
                summary = f'MUTANT-KILLED {name}: test vim_status.{test} reported the expected fragment'
                self.assertFalse(check.bad_diagnostics(summary))
        for marker in ('BASELINE-PASS finished 23 tests', 'RESTORED-PASS finished 23 tests'):
            self.assertFalse(check.bad_diagnostics(marker))
        mac_pixels = (check.ROOT / 'odin/mac/vim_status_pixels_test.odin').read_text()
        for name in check.PIXEL_TESTS:
            self.assertIn(name + ' :: proc', mac_pixels)
        self.assertIn('smoke-vim status bar rendered: uploads=', (check.ROOT / 'odin/mac/vim_smoke.odin').read_text())
        hop_native = (check.ROOT / 'odin/mac/hop_native_test.odin').read_text()
        self.assertIn('test_native_vim_status_host_exclusions :: proc', hop_native)
        pass_hook = (check.ROOT / 'odin/metalview/pass_hook_test.odin').read_text()
        self.assertIn('test_pass_hook_real_encode :: proc', pass_hook)

    def test_source_inventory(self):
        check.check_test_inventory(check.ROOT / 'odin/vim_status')
        with tempfile.TemporaryDirectory(dir=check.RAVEN) as tmp:
            root = Path(tmp)
            (root / 'consumer').mkdir()
            (root / 'main.odin').write_text('@(test)\n' * 23)
            consumer = root / 'consumer' / 'suite.odin'
            for count in (23, 25):
                consumer.write_text('@(test)\n' * count)
                with self.assertRaisesRegex(ValueError, 'consumer: expected 24'):
                    check.check_test_inventory(root)

    def test_exact_suite_inventory(self):
        summary = lambda n: f'Finished {n} tests in 1ms. All tests were successful.\n'
        a, b = summary(23), summary(24)
        self.assertTrue(check.exact_odin_test_counts([a, b, '']))
        for outputs in ([a, a, ''], [b, b, ''], [b, a, ''], [a + b, '', ''],
                        [a, '', b], [a, b, summary(1)], [a, b + 'Finished 1 test failed', ''],
                        [a, b], [], [summary(22), b, ''], [a, summary(18), '']):
            with self.subTest(outputs=outputs):
                self.assertFalse(check.exact_odin_test_counts(outputs))


if __name__ == '__main__':
    unittest.main()
