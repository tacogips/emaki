"""Exercise probe journal validation without opening a native window."""
import unittest
import tempfile
from pathlib import Path

from workspace_drain import clocks, journal, probe_events, validate_sample_intervals


class DrainClockTest(unittest.TestCase):
    def test_samples_bracketed_by_child_clock(self):
        import time

        before = time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
        sample = clocks()["mach_ns"]
        after = time.clock_gettime_ns(time.CLOCK_MONOTONIC_RAW)
        self.assertLessEqual(before, sample)
        self.assertLessEqual(sample, after)

    def test_detach_order_and_sample_interval(self):
        def stamps(tick):
            return {"mach_ns": tick, "realtime_ns": tick + 100}

        record = {"detach_clocks": stamps(1), "samples": [
            {"start": stamps(1), "observation": stamps(2), "end": stamps(3)},
            {"start": stamps(5_250_000_004), "end": stamps(5_250_000_005)},
        ]}
        validate_sample_intervals(record)
        record["detach_clocks"]["mach_ns"] = 2
        with self.assertRaisesRegex(ValueError, r"unordered clocks: mach_ns.*mach_ns.*realtime_ns"):
            validate_sample_intervals(record)
        record["detach_clocks"] = stamps(1)
        record["samples"][1]["start"] = stamps(5_250_000_003)
        with self.assertRaisesRegex(ValueError, "insufficient sampling interval"):
            validate_sample_intervals(record)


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


class SlidImageTest(unittest.TestCase):
    """A loaded image is symbolized at its sampled load address, never by PID."""
    # The load address and receipts of the replayed case in direction-53-replay.log.
    LOAD = 0x100020000
    LINKED = 0x100000000
    TIMING = ["0x1000980d0", "0x100093c5c", "0x100094030"]
    FIRST = ["0x100044CF8", "0x10002AAD4", "0x100093C9C", "0x100098130", "0x1000975D4"]
    SECOND = ["0x100044CF8", "0x10002AB3C", "0x100093C9C", "0x100098130", "0x1000975D4"]
    NAMES = {0x1000980d0: "window::window_drain_blocking", 0x100093c5c: "window::window_drain_done",
             0x100094030: "window::window_drain_timeout", 0x100044CF8: "main::capture_backtrace",
             0x10002AAD4: "main::instrumentation_enter", 0x10002AB3C: "main::instrumentation_enter",
             0x100093C9C: "window::window_drain_done", 0x100098130: "window::window_drain_blocking",
             0x1000975D4: "window::window_run_session"}

    def atos(self, argv, **kwargs):
        from types import SimpleNamespace
        self.argv.append(argv)
        self.assertEqual(argv[:3], ["/usr/bin/atos", "-o", "/private/drain"])
        self.assertEqual(argv[3], "-l")
        slide = int(argv[4], 16) - self.LINKED
        table = {address - (self.LOAD - self.LINKED): name for address, name in self.NAMES.items()}
        rows = []
        for text in argv[5:]:
            name = table.get(int(text, 16) - slide)
            rows.append(f"{name} (in drain) (x.odin:1)" if name else "time::unrelated (in drain) + 4")
        return SimpleNamespace(stdout="".join(row + "\n" for row in rows))

    def record(self):
        base = 1_000_000_000
        return dict(main_owner=42, detach_clocks=dict(mach_ns=base, realtime_ns=base),
                    samples=[dict(end=dict(mach_ns=base, realtime_ns=base))],
                    backtrace_request=dict(mach_ns=base + 5_300_000_000, realtime_ns=base + 5_300_000_000),
                    timing=dict(owner=42, addresses=[int(a, 16) for a in self.TIMING], entry=base,
                                first_poll_mach_ns=base + 100, first_poll_realtime_ns=base + 100,
                                timeout_mach_ns=base + 5_000_000_000,
                                timeout_realtime_ns=base + 5_000_000_000),
                    backtraces={1: dict(owner=42, mach_ns=(base + 200, base + 300),
                                        realtime_ns=(base + 200, base + 300), pcs=self.FIRST),
                                2: dict(owner=42, mach_ns=(base + 5_400_000_000, base + 5_400_000_001),
                                        realtime_ns=(base + 5_400_000_000, base + 5_400_000_001),
                                        pcs=self.SECOND)})

    def validate(self, record, load):
        from unittest.mock import patch
        from workspace_drain import resolver, validate_backtrace_evidence
        self.argv = []
        with patch("workspace_drain.subprocess.run", side_effect=self.atos):
            validate_backtrace_evidence(record, resolver("/private/drain", load, lambda: 5))

    def test_nonzero_slide_resolves_timing_and_both_traces_at_the_load_address(self):
        self.validate(self.record(), self.LOAD)
        self.assertEqual(len(self.argv), 3)
        for argv in self.argv:
            self.assertNotIn("-p", argv)
            self.assertEqual(argv[4], hex(self.LOAD))

    def test_wrong_load_owner_timing_and_displaced_edge_are_refused(self):
        with self.assertRaises(ValueError):
            self.validate(self.record(), self.LINKED)
        owner = self.record()
        owner["backtraces"][2]["owner"] = 43
        late = self.record()
        late["backtraces"][1]["mach_ns"] = (6_100_000_000, 6_100_000_001)
        displaced = self.record()
        displaced["backtraces"][2]["pcs"] = self.SECOND[:3] + ["0x1000975D4", "0x100098130"]
        for bad in (owner, late, displaced):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                self.validate(bad, self.LOAD)

    def test_samples_must_agree_on_image_identity_and_range(self):
        from workspace_drain import check_stack, same_image
        sample = ('Process:         drain [123]\nCall graph:\n'
                  '    175 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)\n'
                  '    +       175 window::window_run_session  (in drain) + 404  [0x100021000]\n'
                  '    +         175 window::window_drain_blocking  (in drain) + 172  [0x100022000]\n'
                  'Total number in stack\nBinary Images:\n'
                  '       0x100020000 - 0x10009ffff +drain (1) <ABC> /private/drain\n')
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "stack"
            path.write_text(sample)
            first = check_stack(path, 123, "abc")
            self.assertEqual(first, ("ABC", self.LOAD, 0x10009ffff))
            self.assertEqual(same_image(first, check_stack(path, 123, "ABC")), first)
        for second in (("DEF", first[1], first[2]), (first[0], self.LINKED, first[2]),
                       (first[0], first[1], first[2] + 1)):
            with self.subTest(second=second), self.assertRaises(ValueError):
                same_image(first, second)


class CaseBudgetTest(unittest.TestCase):
    @staticmethod
    def write_probe_ir(argv, **kwargs):
        if argv[0] == "odin":
            ir = Path(argv[-1].removeprefix("-out:"))
            (ir / "main.ll").write_text("instrumentation_enter instrumentation_exit")

    def test_image_uuid_requires_one_uuid(self):
        from unittest.mock import patch
        from workspace_drain import image_uuid

        binary = Path("/private/drain")
        uuid = "01234567-89AB-CDEF-0123-456789ABCDEF"
        line = f"UUID: {uuid} (arm64) {binary}\n"
        with patch("workspace_drain.subprocess.check_output", return_value=line) as lookup:
            self.assertEqual(image_uuid(binary), uuid)
            lookup.assert_called_once_with(["/usr/bin/dwarfdump", "--uuid", str(binary)],
                                           text=True, timeout=180)
        for output in ("", line + line):
            with self.subTest(output=output), \
                 patch("workspace_drain.subprocess.check_output", return_value=output), \
                 self.assertRaisesRegex(ValueError, "expected one child image UUID"):
                image_uuid(binary)

    def test_check_reads_linked_image_uuid_once_before_children(self):
        from unittest.mock import Mock, call, patch
        from workspace_drain import check

        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory).resolve()
            commands = Mock()
            commands.run.side_effect = self.write_probe_ir
            commands.image_uuid.return_value = "ABC"
            with patch("workspace_drain.subprocess.run", commands.run), \
                 patch("workspace_drain.image_uuid", commands.image_uuid), \
                 patch("workspace_drain.supervise", commands.supervise):
                check(base)
            builds = commands.mock_calls[:2]
            self.assertEqual([(entry[0], entry.args[0][:2]) for entry in builds],
                             [("run", ["odin", "build"]), ("run", ["xcrun", "clang"])])
            self.assertEqual(commands.mock_calls[2:], [
                call.image_uuid(base / "drain"),
                call.supervise(base, "late", "ABC"),
                call.supervise(base, "permanent", "ABC"),
            ])

    def test_check_lookup_timeout_leaves_no_children(self):
        from subprocess import TimeoutExpired
        from unittest.mock import patch
        from workspace_drain import check

        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory).resolve()
            timeout = TimeoutExpired(["/usr/bin/dwarfdump"], 180)
            with patch("workspace_drain.subprocess.run", side_effect=self.write_probe_ir), \
                 patch("workspace_drain.image_uuid", side_effect=timeout) as lookup, \
                 patch("workspace_drain.supervise") as supervise:
                with self.assertRaises(TimeoutExpired) as error:
                    check(base)
            self.assertIs(error.exception, timeout)
            lookup.assert_called_once_with(base / "drain")
            supervise.assert_not_called()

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
                    supervise(base, "late", "ABC")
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
                    supervise(base, "late", "ABC")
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
