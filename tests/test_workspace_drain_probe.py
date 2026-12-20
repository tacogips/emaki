"""Exercise probe journal validation without opening a native window."""
import unittest
import tempfile
from pathlib import Path

from workspace_drain import journal, probe_events


class ProbeJournalTest(unittest.TestCase):
    def events(self, baseline=0):
        return ["probe.start", f"probe.baseline.{baseline}",
                f"probe.front.registration.{baseline}", "probe.ready",
                "probe.owned_commit.1", "probe.close_authorized.1.1.1.1.0",
                f"probe.front.close.{baseline}", "probe.close",
                f"probe.front.after.{baseline}", "probe.settled.1.1.1.1.0"]

    def test_zero_baseline_and_settled_frame(self):
        probe_events(self.events(), 123, complete=True)

    def test_rejects_activation_and_workspace_change(self):
        for event in ("probe.app.active", "probe.workspace.123", "probe.front.during.123"):
            rows = self.events()
            rows.insert(3, event)
            with self.subTest(event=event), self.assertRaises(ValueError):
                probe_events(rows, 123, complete=True)

    def test_nonzero_baseline_rejects_lost_frontmost_process(self):
        rows = self.events(baseline=456)
        probe_events(rows, 123, complete=True)
        for event in ("probe.front.during.0", "probe.workspace.0"):
            with self.subTest(event=event), self.assertRaises(ValueError):
                probe_events(rows[:4] + [event] + rows[4:], 123, complete=True)

    def test_complete_probe_requires_settlement(self):
        with self.assertRaises(ValueError):
            probe_events(self.events()[:-1], 123, complete=True)

    def test_rejects_unsettled_or_unowned_frame(self):
        for event in ("probe.close_authorized.2.2.2.2.0", "probe.close_authorized.1.1.1.0.0",
                      "probe.close_authorized.1.1.1.1.1"):
            rows = self.events()
            rows[5] = event
            with self.subTest(event=event), self.assertRaises(ValueError):
                probe_events(rows, 123, complete=True)


class JournalIdentityTest(unittest.TestCase):
    def test_live_reader_waits_for_complete_rows_but_final_is_strict(self):
        record = dict(case="late", nonce="abc", pid=123)
        with tempfile.TemporaryDirectory() as directory:
            case = Path(directory)
            path = case / "events"
            for data, expected in (("", []), ("late abc 123", []),
                                   ("late abc 123 1 10 probe.start\nlate abc", ["probe.start"])):
                path.write_text(data)
                self.assertEqual(journal(case, dict(record), live=True), expected)
                with self.assertRaises(ValueError):
                    journal(case, dict(record))
            path.write_text("late abc 123 1 10 probe.start\nmalformed\n")
            with self.assertRaises(ValueError):
                journal(case, dict(record), live=True)
            path.write_text("late abc 123 1 10 probe.start\n")
            self.assertEqual(journal(case, dict(record)), ["probe.start"])

    def test_rejects_wrong_identity_and_truncated_record(self):
        record = dict(case="late", nonce="abc", pid=123)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "events"
            for row in ("late abc 124 1 10 probe.start\n",
                        "late abc 123 2 10 probe.start\n",
                        "late abc 123 1 10 probe.start"):
                path.write_text(row)
                with self.subTest(row=row), self.assertRaises(ValueError):
                    journal(Path(directory), record)

class StackEvidenceTest(unittest.TestCase):
    def test_requires_matching_process_and_blocking_main_thread(self):
        from workspace_drain import check_stack
        valid = ('Process:         drain [123]\nCall graph:\n'
                 '    175 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)\n'
                 '    +       175 window::window_run_session  (in drain) + 404  [0x1000]  session.odin:803\n'
                 '    +         175 window::window_drain_blocking  (in drain) + 172  [0x2000]  session.odin:816\n'
                 'Total number in stack\nBinary Images:\n       0x1000 - 0x2fff +drain (1) <ABC> /private/drain\n')
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'stack'
            path.write_text(valid)
            check_stack(path, 123, "ABC")
            # macOS sample redacts the volume path; UUID remains authoritative.
            path.write_text(valid.replace('/private/drain', '/Volumes/*/drain'))
            check_stack(path, 123, "ABC")
            with self.assertRaises(ValueError):
                check_stack(path, 123, "DEF")
            for invalid in (valid.replace('Total number in stack\n', ''),
                            'Total number in stack\n' + valid.replace('Total number in stack\n', ''),
                            valid.replace('<ABC>', '<DEF>'),
                            valid.split('Binary Images:')[0] + 'Binary Images:\n',
                            valid.replace('+drain (1)', '+other (1)'),
                            valid.replace('0x2fff', '0x1fff'),
                            valid.replace('[123]', '[124]'),
                            valid.replace('DispatchQueue_1: com.apple.main-thread', 'worker'),
                            valid.replace('window_drain_blocking', 'window_drain_blocking_fake'),
                            valid.replace('    +         175 window::window_drain_blocking',
                                          '    +       175 window::window_drain_blocking'),
                            valid.replace('    +       175 window::window_run_session  (in drain) + 404  [0x1000]  session.odin:803', 'window_run_session'),
                            valid.replace('    +         175 window::window_drain_blocking',
                                          '    175 Thread_2 worker\n    +         175 window::window_drain_blocking')):
                path.write_text(invalid)
                with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                    check_stack(path, 123, "ABC")

    def test_unwind_requires_exact_adjacent_symbols(self):
        from workspace_drain import check_unwind
        valid = ('window::window_drain_blocking (in drain) (session.odin:816)\n'
                 'window::window_run_session (in drain) (session.odin:803)\n')
        check_unwind(valid)
        for invalid in (valid.replace('window_drain_blocking', 'fake_window_drain_blocking'),
                        valid.replace('window_run_session', 'window_run_session_extra'),
                        valid.replace('(in drain)', '(in other)', 1),
                        valid.replace('\nwindow::window_run_session', '\nother frame\nwindow::window_run_session')):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                check_unwind(invalid)



class BacktraceOwnerEvidenceTest(unittest.TestCase):
    def test_shared_evidence_decisions(self):
        from copy import deepcopy
        from workspace_drain import validate_backtrace_evidence
        base = 1_000_000_000
        record = dict(main_owner=42, detach_clocks=dict(mach_ns=base, realtime_ns=base),
                      samples=[dict(end=dict(mach_ns=base, realtime_ns=base))],
                      backtrace_request=dict(mach_ns=base + 5_300_000_000, realtime_ns=base + 5_300_000_000),
                      timing=dict(owner=42, addresses=[10, 11, 12], entry=base,
                                  first_poll_mach_ns=base + 100, first_poll_realtime_ns=base + 100,
                                  timeout_mach_ns=base + 5_000_000_000,
                                  timeout_realtime_ns=base + 5_000_000_000),
                      backtraces={1: dict(owner=42, mach_ns=(base + 200, base + 300),
                                          realtime_ns=(base + 200, base + 300), pcs=['a']),
                                  2: dict(owner=42, mach_ns=(base + 5_400_000_000, base + 5_400_000_001),
                                          realtime_ns=(base + 5_400_000_000, base + 5_400_000_001), pcs=['b'])})
        identities = 'window::window_drain_blocking (in drain)\nwindow::window_drain_done (in drain)\nwindow::window_drain_timeout (in drain)\n'
        unwind = 'window::window_drain_blocking (in drain)\nwindow::window_run_session (in drain)\n'
        def resolve(addresses):
            return identities if len(addresses) == 3 else unwind
        validate_backtrace_evidence(record, resolve)
        missing = deepcopy(record)
        del missing['timing']
        wrong_owner = deepcopy(record)
        wrong_owner['backtraces'][1]['owner'] = 43
        wrong_timing_owner = deepcopy(record)
        wrong_timing_owner['timing']['owner'] = 43
        missing_timeout = deepcopy(record)
        del missing_timeout['timing']['timeout_mach_ns']
        # Profiler processing may finish after the timeout; only the direct
        # owner receipts establish that the unwinds straddle it.
        delayed = deepcopy(record)
        for clock in ('mach_ns', 'realtime_ns'):
            delayed['samples'][0]['end'][clock] = base + 6_000_000_000
            delayed['backtrace_request'][clock] = base + 11_300_000_000
            delayed['backtraces'][2][clock] = (base + 11_400_000_000, base + 11_400_000_001)
        validate_backtrace_evidence(delayed, resolve)

        invalid_cases = [missing, wrong_owner, wrong_timing_owner, missing_timeout]
        for clock in ('mach_ns', 'realtime_ns'):
            short = deepcopy(record)
            short['backtrace_request'][clock] = base + 5_250_000_000
            invalid_cases.append(short)
            late_first = deepcopy(record)
            late_first['backtraces'][1][clock] = (base + 5_100_000_000, base + 5_100_000_001)
            invalid_cases.append(late_first)
        both_late = deepcopy(record)
        for clock in ('mach_ns', 'realtime_ns'):
            both_late['backtraces'][1][clock] = (base + 5_100_000_000, base + 5_100_000_001)
        invalid_cases.append(both_late)
        for invalid in invalid_cases:
            with self.subTest(invalid=invalid), self.assertRaises((ValueError, KeyError)):
                validate_backtrace_evidence(invalid, resolve)
        different = deepcopy(record)
        different['timing']['addresses'][1] = 13
        def wrong_function(addresses):
            return identities.replace('window_drain_done', 'another_function') if len(addresses) == 3 else unwind
        with self.assertRaises(ValueError):
            validate_backtrace_evidence(different, wrong_function)
        for name in ('window_drain_blocking', 'window_drain_done', 'window_drain_timeout'):
            def wrong_identity(addresses, name=name):
                return identities.replace(name, name + '_fake') if len(addresses) == 3 else unwind
            with self.subTest(function=name), self.assertRaises(ValueError):
                validate_backtrace_evidence(record, wrong_identity)
        reversed_traces = deepcopy(record)
        reversed_traces['backtraces'][1], reversed_traces['backtraces'][2] = (
            reversed_traces['backtraces'][2], reversed_traces['backtraces'][1])
        with self.assertRaises(ValueError):
            validate_backtrace_evidence(reversed_traces, resolve)


class CaseBudgetTest(unittest.TestCase):
    def test_budget_reserves_cleanup_and_caps_calls(self):
        from unittest.mock import patch
        from workspace_drain import work_budget
        with patch("workspace_drain.time.monotonic", side_effect=[10, 46, 48]):
            self.assertEqual(work_budget(50, 15), 15)
            self.assertEqual(work_budget(50, 15), 2)
            with self.assertRaises(TimeoutError):
                work_budget(50, 15)

    def test_early_exit_is_recorded_even_after_poll_reaps(self):
        import json
        from unittest.mock import Mock, patch
        from workspace_drain import supervise
        child = Mock(pid=123)
        child.poll.return_value = 7
        child.wait.return_value = 7
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            with patch("workspace_drain.subprocess.Popen", return_value=child):
                with self.assertRaises(ValueError):
                    supervise(base, "late")
            result = json.loads(next(base.glob("late.*/result.json")).read_text())
            self.assertEqual((result["reaped"], result["returncode"]), (123, 7))
            child.wait.assert_called_once()
            child.kill.assert_not_called()


    def test_cleanup_reaps_after_work_deadline(self):
        import json
        from unittest.mock import Mock, patch
        from workspace_drain import supervise
        child = Mock(pid=123)
        child.poll.return_value = None
        child.wait.return_value = -9
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            with patch("workspace_drain.subprocess.Popen", return_value=child), \
                 patch("workspace_drain.work_budget", side_effect=TimeoutError("work deadline")):
                with self.assertRaises(TimeoutError):
                    supervise(base, "late")
            result = json.loads(next(base.glob("late.*/result.json")).read_text())
            self.assertEqual((result["reaped"], result["returncode"]), (123, -9))
            child.kill.assert_called_once()
            child.wait.assert_called_once_with()


class SamplingTest(unittest.TestCase):
    def test_hanging_sampler_is_killed_and_reaped(self):
        import subprocess
        import sys
        from unittest.mock import patch
        from workspace_drain import sample_case
        real_popen = subprocess.Popen
        with tempfile.TemporaryDirectory() as directory:
            case = Path(directory)
            with patch('workspace_drain.subprocess.Popen', side_effect=lambda *a, **k: real_popen(
                    [sys.executable, '-c', 'import time; time.sleep(30)'], **k)):
                with self.assertRaises(subprocess.TimeoutExpired):
                    sample_case(case, 123, 1, 0.2)
            log = (case / 'sample-1.log').read_text()
            self.assertIn('sampler returncode=', log)
            self.assertIn(' reaped', log)
            self.assertNotIn('returncode=None', log)

    def test_marker_does_not_hide_sample_failure(self):
        import subprocess
        import sys
        from unittest.mock import patch
        from workspace_drain import sample_case
        real_popen = subprocess.Popen
        script = "print('Sampling completed, processing symbols...'); raise SystemExit(7)"
        with tempfile.TemporaryDirectory() as directory:
            with patch('workspace_drain.subprocess.Popen', side_effect=lambda *a, **k: real_popen(
                    [sys.executable, '-c', script], **k)), \
                    patch('workspace_drain.clocks', side_effect=[{'n': 1}, {'n': 2}]):
                status, observed, end = sample_case(Path(directory), 123, 1, 2)
            self.assertEqual((status, observed['n'], end['n']), (7, 1, 2))

    def test_direct_poll_and_timeout_clocks(self):
        from workspace_drain import validate_timing
        detach = {"mach_ns": 1_000_000_000, "realtime_ns": 10_000_000_000}
        receipt = dict(entry=1_100_000_000, first_poll_mach_ns=1_200_000_000,
                       first_poll_realtime_ns=10_200_000_000,
                       timeout_mach_ns=6_100_000_000,
                       timeout_realtime_ns=15_100_000_000)
        validate_timing(detach, receipt)
        for field, value in (("entry", 999_999_999),
                             ("first_poll_mach_ns", 1_000_000_000),
                             ("first_poll_realtime_ns", 9_999_999_999),
                             ("first_poll_mach_ns", 6_000_000_000),
                             ("first_poll_realtime_ns", 15_000_000_000),
                             ("timeout_mach_ns", 6_099_999_999),
                             ("timeout_mach_ns", 6_350_000_001),
                             ("timeout_realtime_ns", 14_949_999_999),
                             ("timeout_realtime_ns", 15_450_000_001)):
            bad = dict(receipt, **{field: value})
            with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                validate_timing(detach, bad)
        for field in receipt:
            bad = dict(receipt)
            del bad[field]
            with self.subTest(missing=field), self.assertRaises((ValueError, KeyError)):
                validate_timing(detach, bad)

    def test_timing_and_backtrace_journal_identity(self):
        record = dict(case="late", nonce="abc", pid=123)
        timing = "fault.timing.42.a.b.c.110.120.220.5110.5220"
        backtrace = "fault.backtrace.1.42.121.221.122.222.abc.def"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "events"
            def write(events, mode="late", nonce="abc", pid=123):
                path.write_text("".join(f"{mode} {nonce} {pid} {i} {i} {event}\n"
                                        for i, event in enumerate(events, 1)))
            prefix = ["fault.owner.42", "fault.detached.100.200"]
            write(prefix + [backtrace, timing])
            result = dict(record)
            journal(Path(directory), result)
            self.assertEqual(result["timing"]["owner"], result["backtraces"][1]["owner"])
            for events, kwargs in (([timing, timing], {}),
                                   ([timing.replace(".a.b.c.", ".a.a.c.")], {}),
                                   ([timing], {"mode": "permanent"}),
                                   ([timing], {"nonce": "wrong"}),
                                   ([timing], {"pid": 124}),
                                   ([backtrace, backtrace.replace(".42.", ".43.")], {})):
                write(prefix + [backtrace] + events, **kwargs)
                with self.subTest(events=events, identity=kwargs), self.assertRaises(ValueError):
                    journal(Path(directory), dict(record))

    def test_duplicate_timeout_and_backtrace_receipts_are_rejected(self):
        timing = "fault.timing.42.a.b.c.110.120.220.5110.5220"
        first = "fault.backtrace.1.42.121.221.122.222.abc.def"
        second = "fault.backtrace.2.42.5120.5230.5121.5231.abc.def"
        prefix = ["fault.owner.42", "fault.detached.100.200", first, timing]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "events"
            for extra in ([timing], [second, second]):
                path.write_text("".join(f"late abc 123 {i} {i} {event}\n"
                                        for i, event in enumerate(prefix + extra, 1)))
                with self.subTest(extra=extra), self.assertRaises(ValueError):
                    journal(Path(directory), dict(case="late", nonce="abc", pid=123))

    def test_receipt_and_capture_order(self):
        timing = "fault.timing.42.a.b.c.110.120.220.5110.5220"
        first = "fault.backtrace.1.42.121.221.122.222.abc.def"
        second = "fault.backtrace.2.42.5120.5230.5121.5231.abc.def"
        detach = "fault.detached.100.200"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "events"
            for events in ([timing, detach, first], [detach, timing, first],
                           [detach, first, second, timing]):
                path.write_text("".join(f"late abc 123 {i} {i} {event}\n"
                                        for i, event in enumerate(events, 1)))
                with self.subTest(events=events), self.assertRaises(ValueError):
                    journal(Path(directory), dict(case="late", nonce="abc", pid=123))

    def test_successful_report_still_requires_blocking_stack(self):
        import subprocess
        import sys
        from unittest.mock import patch
        from workspace_drain import sample_case, check_stack
        real_popen = subprocess.Popen
        with tempfile.TemporaryDirectory() as directory:
            case = Path(directory)
            (case / 'stack-1.txt').write_text(
                'Process:         drain [123]\nCall graph:\n'
                '    1 Thread_1 com.apple.main-thread\n'
                '      window_run_session\n        window_close\n'
                'Total number in stack\nBinary Images:\n')
            with patch('workspace_drain.subprocess.Popen', side_effect=lambda *a, **k: real_popen(
                    [sys.executable, '-c', "print('Sampling completed, processing symbols...')"], **k)), \
                    patch('workspace_drain.clocks', side_effect=[{'n': 1}, {'n': 2}]):
                status, _, _ = sample_case(case, 123, 1, 2)
            self.assertEqual(status, 0)
            with self.assertRaises(ValueError):
                check_stack(case / 'stack-1.txt', 123, '/private/drain')



if __name__ == "__main__":
    unittest.main()
