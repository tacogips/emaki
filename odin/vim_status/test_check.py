#!/usr/bin/env python3
"""Exercise the production evidence path gate with real filesystem objects."""
import os
import sys
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check
import mutation_check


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

    def test_aggregate_deadline(self):
        self.assertEqual(check.command_timeout('native', ['mise', 'run', 'test:mac']), 900)
        self.assertEqual(check.command_timeout('mutations', ['python3', '-B', 'odin/vim_status/mutation_check.py']), 900)
        self.assertEqual(check.command_timeout('native', ['mise', 'run', 'test:metalview']), 180)
        # czrsq3re regression: each smoke:mac* mise task rebuilt .raven/emaki
        # (~137-180s each) under the old 180s limit, so smoke:mac and
        # smoke:mac-vim timed out during compilation before any smoke ran.
        # The editor stage now builds once (600s) and reuses the binary;
        # each wrapper is pinned byte-identical to its mise.toml task body.
        commands = check.editor_commands()
        self.assertEqual(commands[0], ['mise', 'run', 'test:vim-route'])
        self.assertEqual(commands[1], ['mise', 'run', 'build:mac'])
        self.assertEqual(sum(1 for c in commands if c == ['mise', 'run', 'build:mac']), 1)
        for task in ('smoke:mac', 'smoke:mac-vim', 'smoke:mac-hop'):
            self.assertNotIn(['mise', 'run', task], commands)
        mise_toml = (check.ROOT / 'mise.toml').read_text()
        for cmd, arg, inner in zip(commands[2:],
                                   ('--smoke', '--smoke-vim', '--smoke-hop'), (25, 35, 35)):
            with self.subTest(arg=arg):
                expected = ("import subprocess; subprocess.run(['.raven/emaki','%s'],timeout=%d,check=True)"
                            % (arg, inner))
                self.assertEqual(cmd, [sys.executable, '-c', expected])
                self.assertIn(expected, mise_toml)
                self.assertEqual(check.command_timeout('editor', cmd), 120)
        self.assertEqual(check.command_timeout('editor', commands[0]), 300)
        self.assertEqual(check.command_timeout('editor', commands[1]), 600)

    def test_pixel_pair_summary(self):
        pair = f'Finished {len(check.PIXEL_TESTS)} tests in 79.602ms. All tests were successful.\n'
        self.assertTrue(check.pixel_suite_passed(pair))
        self.assertTrue(check.pixel_pair_passed(pair))
        for bad in ('', pair * 2, pair.replace(f'{len(check.PIXEL_TESTS)} tests', '1 test'),
                    pair.replace(f'{len(check.PIXEL_TESTS)} tests', '2 tests'), 'skipped ' + pair):
            self.assertFalse(check.pixel_suite_passed(bad))
        single = 'Finished 1 test in 1ms. The test was successful.\n'
        self.assertTrue(check.suite_passed(single, 1))
        self.assertFalse(check.suite_passed(single.replace('The test was successful.',
                                                           'All tests were successful.'), 1))
        host = f'Finished {len(check.HOST_TESTS)} tests in 1ms. All tests were successful.\n'
        self.assertTrue(check.suite_passed(host, len(check.HOST_TESTS)))
        for bad_count in (1, len(check.HOST_TESTS) - 1, len(check.HOST_TESTS) + 1):
            self.assertFalse(check.suite_passed(host, bad_count))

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

    def test_mutation_table(self):
        self.assertEqual(tuple(m[0] for m in mutation_check.MUTANTS) +
                         tuple(m[0] for m in mutation_check.MAC_MUTANTS) +
                         tuple(m[0] for m in mutation_check.UNIT_MUTANTS) +
                         tuple(m[0] for m in mutation_check.PIXEL_MUTANTS),
                         check.MUTANT_NAMES)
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
        for mac_name, mac_rel, mac_old, mac_new, mac_fragment in mutation_check.MAC_MUTANTS:
            self.assertIn(mac_name, check.MUTANT_NAMES)
            self.assertEqual((check.ROOT / mac_rel).read_text().count(mac_old), 1, mac_name)
            self.assertNotEqual(mac_old, mac_new, mac_name)
            if mac_name != 'editor-equal-revision-damage-drop':
                self.assertIn(mac_fragment, (check.ROOT / 'odin/mac/vim_smoke.odin').read_text() +
                              (check.ROOT / 'odin/mac/frames.odin').read_text() +
                              (check.ROOT / 'odin/vim_status/presenter.odin').read_text(), mac_name)
            self.assertFalse(check.bad_diagnostics(
                f'MUTANT-KILLED {mac_name}: smoke-vim reported the expected fragment'))
        for pix_name, pix_rel, pix_old, pix_new, pix_fragment in mutation_check.PIXEL_MUTANTS:
            self.assertIn(pix_name, check.MUTANT_NAMES)
            self.assertEqual((check.ROOT / pix_rel).read_text().count(pix_old), 1, pix_name)
            self.assertNotEqual(pix_old, pix_new, pix_name)
            self.assertIn(pix_fragment, mac_pixels, pix_name)
            self.assertIn(mutation_check.PIXEL_TEST + ' :: proc', mac_pixels)
            self.assertFalse(check.bad_diagnostics(
                f'MUTANT-KILLED {pix_name}: pixel test main.{mutation_check.PIXEL_TEST} '
                'reported the expected fragment'))
        # Badge ink must be measured against badge_bg/badge_text (review
        # finding 2): dropping the assertion would let a presenter that
        # paints badge glyphs in `text` pass the roles test unnoticed.
        self.assertIn('vspx_cell_counts(bimg, 800, badge.scissor, theme.badge_bg, theme.badge_text)', mac_pixels)
        self.assertIn('bfill > 0 && bink > 0', mac_pixels)
        self.assertIn('badge renders in badge_text color on badge_bg', mac_pixels)
        hop_native_unit = (check.ROOT / 'odin/mac/hop_native_test.odin').read_text()
        host_src = (check.ROOT / 'odin/mac/host.odin').read_text()
        # The counter must live inside request_damage itself (review
        # finding 1): a detached increment outside it would still pass
        # when the production call below is dropped or revision-gated.
        self.assertRegex(host_src,
                         r'request_damage :: proc\(h: \^Host\) \{\n\tif !h\.failed \{ h\.damage_requests \+= 1 \}')
        for unit_name, unit_rel, unit_old, unit_new, unit_test_name, unit_fragment in mutation_check.UNIT_MUTANTS:
            self.assertIn(unit_name, check.MUTANT_NAMES)
            self.assertEqual((check.ROOT / unit_rel).read_text().count(unit_old), 1, unit_name)
            self.assertNotEqual(unit_old, unit_new, unit_name)
            # The mutant gates only the production call on a revision
            # change; it must not delete the counter increment (that
            # increment is inside request_damage, not at this call site).
            self.assertNotIn('damage_requests', unit_new, unit_name)
            self.assertIn('d.rev_after != d.rev_before', unit_new, unit_name)
            self.assertIn(unit_new, (check.ROOT / unit_rel).read_text().replace(unit_old, unit_new), unit_name)
            self.assertIn(unit_test_name + ' :: proc', hop_native_unit)
            self.assertIn(unit_fragment, hop_native_unit)
            self.assertIn('h.damage_requests > before', hop_native_unit)
            self.assertNotIn('vim_damage_requests', hop_native_unit)
            self.assertNotIn('vim_damage_requests', (check.ROOT / unit_rel).read_text())
            self.assertFalse(check.bad_diagnostics(
                f'MUTANT-KILLED {unit_name}: unit test main.{unit_test_name} '
                'reported the expected fragment'))
        for marker in ('PIXEL-BASELINE-PASS finished 1 test', 'PIXEL-RESTORED-PASS finished 1 test',
                       'UNIT-BASELINE-PASS finished 1 test', 'UNIT-RESTORED-PASS finished 1 test'):
            self.assertFalse(check.bad_diagnostics(marker))
        hop_native = (check.ROOT / 'odin/mac/hop_native_test.odin').read_text()
        for name in check.HOST_TESTS:
            self.assertIn(name + ' :: proc', hop_native)
        self.assertIn('test_native_vim_status_host_exclusions :: proc', hop_native)
        pass_hook = (check.ROOT / 'odin/metalview/pass_hook_test.odin').read_text()
        self.assertIn('test_pass_hook_real_encode :: proc', pass_hook)

    def test_exact_suite_inventory(self):
        summary = lambda n: f'Finished {n} tests in 1ms. All tests were successful.\n'
        self.assertTrue(check.exact_odin_test_counts(summary(23) + summary(24)))
        for output in (summary(18), summary(16) + summary(20),
                       summary(22) + summary(24), summary(23) + summary(18),
                       summary(23) + summary(23), summary(24) + summary(24),
                       summary(23) + summary(24) + summary(1), ''):
            with self.subTest(output=output):
                self.assertFalse(check.exact_odin_test_counts(output))


if __name__ == '__main__':
    unittest.main()
