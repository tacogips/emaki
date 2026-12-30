#!/usr/bin/env python3
"""Exercise the production evidence path gate with real filesystem objects."""
import json
import os
import sys
from pathlib import Path
import tempfile
import shutil
import signal
import subprocess
import unittest
from unittest.mock import MagicMock, call, patch

import check
import mutation_check
import check_modes


class EvidencePathTests(unittest.TestCase):
    def test_replay_inventory(self):
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as directory:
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
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as directory:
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
        self.assertEqual(check.command_timeout('native', ['mise', 'run', 'test:mac']), 1800)
        self.assertEqual(check.command_timeout('mutations', ['python3', '-B', 'odin/vim_status/mutation_check.py']), 1800)
        self.assertEqual(check.command_timeout('native', ['mise', 'run', 'test:metalview']), 1800)
        # czrsq3re regression: each smoke:mac* mise task rebuilt emaki in the Raven output directory
        # (~137-180s each) under an old 180s limit, so smoke:mac and
        # smoke:mac-vim timed out during compilation before any smoke ran.
        self.assertEqual(check.command_timeout('editor', check.SMOKES), 1800)
        self.assertEqual(check.command_timeout('editor', ['mise', 'run', 'test:vim-route']), 1800)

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
        check.raven_output().mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='vim-status-path-test-', dir=check.raven_output()) as name:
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
            for raw in ('', 'relative', str(check.raven_output()), str(filled), str(alias),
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

    def test_mutation_driver_off_starts_no_children(self):
        settings = {check_modes.CONTROLS_ENV: "", check_modes.ENV: ""}
        with patch.dict(os.environ, settings), \
                patch.object(mutation_check.subprocess, "check_output") as lookup, \
                patch.object(mutation_check.subprocess, "run") as run, patch("builtins.print") as output:
            self.assertEqual(mutation_check.main([]), 0)
        lookup.assert_not_called()
        run.assert_not_called()
        self.assertIn("fault controls left out", output.call_args.args[0])

    def test_failed_mutation_baseline_stops_before_any_edits(self):
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as directory:
            work = Path(directory).resolve() / "isolated"
            tool = str(Path(sys.executable).resolve())
            with patch.dict(os.environ, {check_modes.CONTROLS_ENV: "1"}), \
                    patch.object(mutation_check.subprocess, "check_output", return_value=tool + "\n") as lookup, \
                    patch.object(mutation_check, "run_suite", return_value=(1, "build failed")) as run, \
                    patch("builtins.print"):
                self.assertEqual(mutation_check.main(["--work-dir", str(work)]), 1)
            lookup.assert_called_once_with(["mise", "which", "odin"], cwd=mutation_check.ROOT,
                                           text=True, timeout=mutation_check.TIMEOUT)
            run.assert_called_once_with(work, "baseline", tool)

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

    def test_source_inventory(self):
        check.check_test_inventory(check.ROOT / 'odin/vim_status')
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as tmp:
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


class DeadlineTests(unittest.TestCase):
    """Every wait is stubbed: nothing is built, run or smoked."""
    FLOOR = 1800

    def recorded(self, call, results):
        with patch.object(mutation_check.subprocess, "run", side_effect=results) as run, \
                patch("builtins.print"):
            outcome = call()
        return outcome, [c.kwargs["timeout"] for c in run.call_args_list]

    def waits(self, work):
        return (("suite", lambda: mutation_check.run_suite(work, "suite", "odin"), 1),
                ("smoke", lambda: mutation_check.run_mac_smoke(work, "smoke"), 2),
                ("test", lambda: mutation_check.run_mac_test(work, "test", "name"), 1))

    def test_every_child_wait_has_the_floor(self):
        done = subprocess.CompletedProcess([], 0, "out\n", "")
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as directory:
            work = Path(directory) / "work"
            work.mkdir()
            for name, call, count in self.waits(work):
                with self.subTest(wait=name):
                    (rc, _), limits = self.recorded(call, [done] * count)
                    self.assertEqual((rc, len(limits)), (0, count))
                    self.assertGreaterEqual(min(limits), self.FLOOR)
            with patch.dict(os.environ, {check_modes.CONTROLS_ENV: "1"}), \
                    patch.object(mutation_check.subprocess, "check_output", return_value=sys.executable + "\n") as lookup, \
                    patch.object(mutation_check, "run_suite", return_value=(1, "build failed")), patch("builtins.print"):
                self.assertEqual(mutation_check.main(["--work-dir", str(Path(directory).resolve() / "isolated")]), 1)
            self.assertGreaterEqual(lookup.call_args.kwargs["timeout"], self.FLOOR)

    def test_every_expiry_leaves_exit_evidence(self):
        expired = subprocess.TimeoutExpired(["child"], self.FLOOR)
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as directory:
            work = Path(directory) / "work"
            work.mkdir()
            done = subprocess.CompletedProcess([], 0, "built\n", "")
            cases = [(name, call, [expired], name) for name, call, _ in self.waits(work)]
            cases.append(("smoke run", lambda: mutation_check.run_mac_smoke(work, "late"), [done, expired], "late"))
            for name, call, results, label in cases:
                with self.subTest(wait=name):
                    (rc, output), _ = self.recorded(call, results)
                    self.assertEqual(rc, 127)
                    self.assertIn("timed out", output)
                    self.assertIn("exit status: 127", (work / (label + ".log")).read_text())

    def test_compiler_lookup_expiry_runs_nothing(self):
        expired = subprocess.TimeoutExpired(["mise", "which", "odin"], self.FLOOR)
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as directory:
            work = Path(directory).resolve() / "isolated"
            with patch.dict(os.environ, {check_modes.CONTROLS_ENV: "1"}), \
                    patch.object(mutation_check.subprocess, "check_output", side_effect=expired) as lookup, \
                    patch.object(mutation_check, "run_suite") as suite, \
                    patch.object(mutation_check, "run_mac_smoke") as smoke, \
                    patch.object(mutation_check, "run_mac_test") as mac_test, patch("builtins.print"):
                with self.assertRaises(subprocess.TimeoutExpired) as raised:
                    mutation_check.main(["--work-dir", str(work)])
        self.assertIs(raised.exception, expired)
        lookup.assert_called_once_with(["mise", "which", "odin"], cwd=mutation_check.ROOT,
                                       text=True, timeout=mutation_check.TIMEOUT)
        self.assertGreaterEqual(lookup.call_args.kwargs["timeout"], self.FLOOR)
        for execution in (suite, smoke, mac_test):
            execution.assert_not_called()

    def test_stage_expiry_kills_the_group_then_reaps(self):
        cmd = ["python3", "-B", "odin/vim_status/mutation_check.py"]
        budget = check.command_timeout("mutations", cmd)
        self.assertGreaterEqual(budget, self.FLOOR)
        events = MagicMock()
        process = events.popen.return_value
        process.pid = 4242
        process.wait.side_effect = [subprocess.TimeoutExpired(cmd, budget), -signal.SIGKILL]
        with patch.object(check.subprocess, "Popen", events.popen), \
                patch.object(check.os, "killpg", events.killpg):
            self.assertEqual(check.run_bounded(cmd, events.log, {}, budget), 124)
        self.assertIs(events.popen.call_args.kwargs["preexec_fn"], os.setpgrp)
        diagnostic = "FAIL: command exceeded {} seconds and was terminated\n".format(budget)
        self.assertEqual(events.mock_calls[1:], [
            call.popen().wait(timeout=budget), call.killpg(4242, signal.SIGKILL), call.popen().wait(),
            call.log.write(diagnostic), call.log.flush()])
        with patch.object(check, "stage_budget", return_value=3600):
            self.assertEqual(check.command_timeout("mutations", cmd), 3600)

    def test_enclosing_stage_budgets(self):
        for stage, cmd in (("native", ["mise", "run", "test:mac"]), ("native", ["mise", "run", "test:metalview"]),
                           ("editor", check.SMOKES), ("editor", ["mise", "run", "test:vim-route"]),
                           ("mutations", ["python3"]), ("lean", ["mise"])):
            with self.subTest(stage=stage, cmd=cmd):
                self.assertGreaterEqual(check.command_timeout(stage, cmd), self.FLOOR)

    def audit(self, results):
        """Finish an otherwise passing audit with the four version probes stubbed."""
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as directory:
            out = Path(directory)
            for stage in check.STAGES:
                (out / (stage + '.log')).write_text('completed\n')
            metadata = {'statuses': {}}
            with patch.object(check.subprocess, "run", side_effect=results) as run, patch("builtins.print"):
                status = check.finish_audit(out, metadata, [], {}, dict)
            report = json.loads((out / 'report.json').read_text())
            return status, run.call_args_list, report, (out / 'manifest.json').exists()

    def test_version_probes_are_bounded_and_fail_closed(self):
        done = subprocess.CompletedProcess([], 0, "1.0\n", "")
        status, calls, report, published = self.audit([done] * 4)
        self.assertEqual((status, published, report['failures']), (0, True, []))
        self.assertEqual([c.args[0] for c in calls], [command for _, command in check.TOOL_PROBES])
        self.assertEqual(len(calls), 4)
        for probe in calls:
            self.assertGreaterEqual(probe.kwargs["timeout"], self.FLOOR)
        expired = subprocess.TimeoutExpired(["tool"], self.FLOOR, output=b"partial \xff out", stderr=b"and err")
        silent = subprocess.TimeoutExpired(["tool"], self.FLOOR)
        cases = (("expiry", expired, 124, ("partial ", "and err", "exceeded")),
                 ("silent expiry", silent, 124, ("exceeded",)),
                 ("nonzero", subprocess.CompletedProcess([], 3, "seen\n", "why\n"), 3, ("seen", "why")),
                 ("os error", OSError("no tool"), 127, ("no tool",)))
        for index, (name, _) in enumerate(check.TOOL_PROBES):
            for label, result, code, texts in cases:
                with self.subTest(tool=name, case=label):
                    results = [done] * 4
                    results[index] = result
                    status, calls, report, published = self.audit(results)
                    self.assertEqual((status, published, len(calls)), (1, False, 4))
                    self.assertEqual(report['tools'][name]['status'], code)
                    for text in texts:
                        self.assertIn(text, report['tools'][name]['output'])
                    self.assertEqual(len(report['failures']), 1)
                    self.assertTrue(report['failures'][0].startswith(name + ': version command'))

    def test_isolated_copies_import_their_drivers(self):
        program = ("import sys; sys.path.insert(0, 'odin/vim_status'); import check, mutation_check, check_jobs, "
                   "check_modes; print(check_jobs.__file__); print(check_modes.__file__)")
        with tempfile.TemporaryDirectory(dir=check.raven_output()) as directory:
            for name, copy in (("closure", mutation_check.copy_closure), ("mac", mutation_check.copy_mac_closure)):
                with self.subTest(copy=name):
                    work = Path(directory).resolve() / name
                    copy(work)
                    run = subprocess.run([sys.executable, "-B", "-c", program], cwd=work, capture_output=True,
                                         text=True, timeout=self.FLOOR)
                    self.assertEqual(run.returncode, 0, run.stderr)
                    for line in run.stdout.splitlines():
                        self.assertTrue(Path(line).is_relative_to(work), line)


if __name__ == '__main__':
    unittest.main()
