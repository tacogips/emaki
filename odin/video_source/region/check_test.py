#!/usr/bin/env python3
"""Controls for the region evidence gate."""
import json
import shutil
import importlib.util
import os
import time
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

os.environ["ODIN_CHECK_RELEASE"] = "1"  # the existing cases assert the release check
import check  # noqa: E402
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_jobs  # noqa: E402


class SharedCommandVerdictTests(unittest.TestCase):
    def test_nested_evidence_needs_both_complete_transcripts(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            folder = base / "commands"
            folder.mkdir()
            quint = folder / "commands-quint.log"
            replay = folder / "commands-replay.log"
            success = "exit=0 duration=0.001\n"
            q = "passed 1 test(s)\n"*9 + "Checked invariants: safe\n"*2 + success*14
            r = "Replayed 209 traces (commands) leaks=0 bad_frees=0\n"*2 + success*4
            quint.write_text(q)
            replay.write_text(r)
            self.assertEqual(check.command_evidence(base), {
                "quint": "commands/commands-quint.log", "replay": "commands/commands-replay.log"})
            for path, original, damaged in (
                (quint, q, q[:-1]), (quint, q, q.replace("safe", "other")),
                (replay, r, r.replace("209", "208")), (replay, r, r + success),
                (replay, r, r.replace("exit=0", "exit=1", 1))):
                path.write_text(damaged)
                with self.assertRaises(ValueError):
                    check.command_evidence(base)
                path.write_text(original)

    def test_requires_exact_complete_verdict(self):
        success = ("PASS 9 directed and 200 random command traces, builds=none,speed, "
                   "owner reuse and lost sibling controls\n")
        check.audit_shared_commands(success, "", 0)
        for stdout, stderr, status in (
            ("", "", 0), (success.replace("200", "199"), "", 0),
            (success.replace("none,speed", "none"), "", 0),
            (success + success, "", 0), (success, "warning\n", 0),
            (success, "", 1), (success, "", False),
        ):
            with self.subTest(stdout=stdout, stderr=stderr, status=status), self.assertRaises(ValueError):
                check.audit_shared_commands(stdout, stderr, status)


class BenchmarkVerdictTests(unittest.TestCase):
    def test_requires_complete_audit_verdict(self):
        good = "PASS 2160 accounting and 2160 timing frames, report SHA-256 " + "a" * 64 + "\n"
        for verdict, accepted in (
            ((good, "", 0), True), (("", "", 0), False),
            ((good + good, "", 0), False), ((good.replace("2160", "2159", 1), "", 0), False),
            ((good.replace("a" * 64, "A" * 64), "", 0), False),
            ((good, "warning\n", 0), False), ((good, "", 1), False),
            ((good, "", False), False),
        ):
            def run(*args, results, **kwargs):
                results.extend([( "", "", 0)] * 3 + [verdict])
                return "benchmark.log"

            with self.subTest(verdict=verdict), mock.patch.object(check, "run_stage", side_effect=run):
                if accepted:
                    self.assertEqual(check.benchmark_stage(Path("/evidence")), "benchmark.log")
                else:
                    with self.assertRaises(ValueError):
                        check.benchmark_stage(Path("/evidence"))

spec = importlib.util.spec_from_file_location("region_replay_control", Path(__file__).parent / "replay/control.py")
replay_control = importlib.util.module_from_spec(spec)
spec.loader.exec_module(replay_control)


class ReplayControls(unittest.TestCase):
    def test_receipt_edge_rows_are_checked_and_duplicates_rejected(self):
        for output, error in (
            ("receipt_edge 1 2 2 | 0\n", "incomplete decision table"),
            ("receipt_edge 0 2 2 | 0\n", "invalid receipt edge table"),
            ("receipt_edge 1 2 2 | 0\n" * 2, "invalid receipt edge table"),
        ):
            result = subprocess.CompletedProcess(["producer"], 0, output, "")
            with self.subTest(output=output), \
                    mock.patch.object(replay_control.subprocess, "run", return_value=result), \
                    self.assertRaisesRegex(ValueError, error):
                replay_control.table("producer")

    def test_basic_table_rejects_wrong_decisions_even_without_trace_coverage(self):
        cases = (
            ("region 1 1 0", "1 0 1", "2 1 0"),
            ("region 2 1 1", "2 0 0", "2 1 0"),
            ("cancel 1 0", "1 0 0", "0 1 0"),
            ("cancel 2 1", "0 1 0", "2 0 0"),
            ("poll 2 1 0", "0 1 0", "0 1 1"),
            ("poll 2 2 1", "0 1 0", "0 1 1"),
            ("poll 2 3 1", "2 0 0", "0 1 0"),
            ("poll 1 1 1", "1 0 0", "0 1 1"),
        )
        for key, correct, wrong in cases:
            for value, error in ((correct, "incomplete decision table"),
                                 (wrong, "invalid basic decision table")):
                result = subprocess.CompletedProcess(["producer"], 0, f"{key} | {value}\n", "")
                with self.subTest(key=key, value=value), \
                        mock.patch.object(replay_control.subprocess, "run", return_value=result), \
                        self.assertRaisesRegex(ValueError, error):
                    replay_control.table("producer")

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=check.raven_output(), prefix="region-replay-test-")
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / "trace.itf.json"
        number = lambda value: {"#bigint": str(value)}
        slot = {"phase": number(0), "gen": number(0), "stamp": number(0)}
        state = {"a": slot, "b": slot, **{key: number(0) for key in
                 ("imports", "retired", "binds", "commands", "published")}, "current": number(1)}
        row = {"#meta": {}, "op": "init", "index": number(0), "ok": False,
               "encoded": False, "cleanup": False, "s": state}
        self.trace = {"#meta": {"status": "ok"}, "states": [row]}

    def replay(self, trace):
        self.path.write_text(json.dumps(trace), encoding="utf-8")
        replay_control.replay(self.path, {})

    def test_initial_state_is_compared_and_empty_or_failed_trace_rejected(self):
        self.replay(self.trace)
        for bad in ({"#meta": {"status": "ok"}, "states": []},
                    {"#meta": {"status": "error"}, "states": self.trace["states"]},
                    {"#meta": {"status": "ok"}, "states": [None]}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                self.replay(bad)
        self.trace["states"][0]["s"]["current"] = {"#bigint": "2"}
        with self.assertRaisesRegex(ValueError, r"step=0 field=current expected=2 actual=1"):
            self.replay(self.trace)

    def test_duplicate_json_keys_are_rejected(self):
        self.path.write_text('{"#meta":{"status":"ok"},"states":[],"states":[]}', encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "duplicate trace key"):
            replay_control.replay(self.path, {})

    def test_unused_operation_inputs_are_checked(self):
        self.trace["states"][0]["cleanup"] = True
        with self.assertRaisesRegex(ValueError, "invalid init"):
            self.replay(self.trace)

    def test_pending_poll_preserves_bound_ticket_and_command_after_seek(self):
        number = lambda value: {"#bigint": str(value)}
        clone = lambda value: json.loads(json.dumps(value))
        initial = self.trace["states"][0]
        bound = clone(initial)
        bound.update(op="draw", ok=True, encoded=True)
        bound["s"]["a"] = {"phase": number(2), "gen": number(1), "stamp": number(1)}
        for key in ("imports", "binds", "commands"):
            bound["s"][key] = number(1)
        seek = clone(bound)
        seek.update(op="seek", ok=False, encoded=False)
        seek["s"]["current"] = number(2)
        pending = clone(seek)
        pending["op"] = "pending"
        trace = {"#meta": {"status": "ok"}, "states": [initial, bound, seek, pending]}
        decisions = {"region 1 1 1": (2, 1, 0), "poll 2 0 0": (2, 0, 0)}
        self.path.write_text(json.dumps(trace), encoding="utf-8")
        replay_control.replay(self.path, decisions)
        for field in ("phase", "gen", "stamp", "commands", "retired", "published"):
            changed = clone(trace)
            state = changed["states"][-1]["s"]
            target = state["a"] if field in ("phase", "gen", "stamp") else state
            target[field] = number(int(target[field]["#bigint"]) + 1)
            self.path.write_text(json.dumps(changed), encoding="utf-8")
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "step=3 field="):
                replay_control.replay(self.path, decisions)


class MutationVerdictControls(unittest.TestCase):
    def test_all_mutants_require_clean_pristine_and_restored_runs(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            log = folder / "checks.log"
            markers = [f"PASS {mode} {case} pristine mutant restored\n"
                       for mode in ("debug", "speed") for case in ("bind", "cancel", "retire", "oracle")]
            log.write_text("".join(markers))
            units = ("", "...\n" + "-" * 70 + "\nRan 3 tests in 0.010s\n\nOK\n", 0)
            report = f"{folder}\nPASS skip controls builds=debug,speed mutations=8 baseline=8 restored=8\n"
            runs = [units, (report, "", 0)]
            check.audit_mutation_runs(runs, folder)
            for bad in (runs[:1], [("", "", 0), runs[1]], [units, ("", "", 0)],
                        [units, (report, "warning", 0)], [units, (report, "", False)]):
                with self.assertRaises(ValueError):
                    check.audit_mutation_runs(bad, folder)
            for bad in (markers[:-1], markers + markers[:1], markers[1:] + markers[-1:]):
                log.write_text("".join(bad))
                with self.assertRaises(ValueError):
                    check.audit_mutation_runs(runs, folder)

    def test_exact_predicted_discrepancies(self):
        for field, expected, actual in (("bound", False, True),
                                        ("cancel", True, False),
                                        ("retired", False, True),
                                        ("bound", True, False)):
            output = (f"trace=skip step=3 field={field} "
                      f"expected={str(expected).lower()} actual={str(actual).lower()}\n")
            check.audit_mutation_verdict(output, 1, trace="skip", step=3,
                                        field=field, expected=expected, actual=actual)

    def test_rejects_survivor_crash_timeout_and_unrelated_output(self):
        good = "trace=skip step=3 field=bound expected=false actual=true\n"
        for output, status in (("", 0), (good, 0), (good, -9), (good, 124),
                               (good.replace("step=3", "step=4"), 1),
                               (good.replace("field=bound", "field=cancel"), 1),
                               (good.replace("actual=true", "actual=false"), 1),
                               (good.replace("trace=skip", "trace=other"), 1),
                               (good + "compiler error\n", 1),
                               (good + good, 1), (good.rstrip(), 1)):
            with self.subTest(output=output, status=status):
                with self.assertRaises(ValueError):
                    check.audit_mutation_verdict(output, status, trace="skip", step=3,
                                                field="bound", expected=False, actual=True)

    def test_rejects_invalid_prediction(self):
        for trace, step, field, expected, actual in (("../skip", 3, "bound", False, True),
                ("skip", True, "bound", False, True), ("skip", -1, "bound", False, True),
                ("skip", 3, "bound extra", False, True), ("skip", 3, "bound", 0, True),
                ("skip", 3, "bound", False, False)):
            with self.subTest(trace=trace, step=step, field=field, expected=expected, actual=actual):
                with self.assertRaises(ValueError):
                    check.audit_mutation_verdict("", 1, trace=trace, step=step,
                                                field=field, expected=expected, actual=actual)

    def test_integer_counter_discrepancy_is_exact(self):
        good = "trace=visible step=2 field=cmd_acq expected=1 actual=0\n"
        check.audit_mutation_verdict(good, 1, trace="visible", step=2,
                                    field="cmd_acq", expected=1, actual=0)
        for output, status in ((good, True), (good.replace("actual=0", "actual=2"), 1),
                               (good.replace("expected=1", "expected=01"), 1),
                               (good + "extra\n", 1)):
            with self.subTest(output=output, status=status):
                with self.assertRaises(ValueError):
                    check.audit_mutation_verdict(output, status, trace="visible", step=2,
                                                field="cmd_acq", expected=1, actual=0)
        for expected, actual in ((True, 0), (1, False), (-1, 0), (0, -1), (1, 1)):
            with self.subTest(expected=expected, actual=actual):
                with self.assertRaises(ValueError):
                    check.audit_mutation_verdict(good, 1, trace="visible", step=2,
                                                field="cmd_acq", expected=expected, actual=actual)


class RegionSmokeControls(unittest.TestCase):
    ordered = ("PASS ordered direct=true pixels=24 issued=2 skipped=1\n"
               "PASS ordered direct=false pixels=24 issued=2 skipped=1\n")
    guards = ("PASS guards direct=true discards=2 readbacks=1\n"
              "PASS guards direct=false discards=2 readbacks=1\n")

    routes = ("PASS repeat scaled=true slots=2 backing=1 live=0\n"
              "PASS repeat scaled=false slots=2 backing=1 live=0\n") + "".join(
                  f"PASS decoded={flag} route={route} frames=4 readbacks=3 discards=1 uploads=0 locks=0 events=0\n"
                  for flag in ("false", "true") for route in ("Native_Direct", "Software_Copy"))

    def test_exact_case_inventory_and_validation(self):
        good = "\n".join(
            f"PASS regions direct={d} alpha={a} decoded={v} orientations=8 pairs=4 rejected=1"
            for d, a, v in (("true", "false", "false"), ("false", "false", "false"),
                            ("false", "true", "false"), ("true", "false", "true"),
                            ("false", "false", "true"))) + "\n"
        good += "".join(f"PASS motion {route} slots=8 samples=4 readbacks=24\n"
                        for route in ("direct", "software", "resize", "rotate"))
        good += self.ordered + self.guards + self.routes
        validation = "Metal API Validation Enabled\n"
        check.audit_region_smoke(good, validation, 0, counters=False)
        with self.assertRaises(ValueError):
            check.audit_region_smoke(good, validation, 0, counters=True)
        for stdout, stderr, status in (
                (good.rsplit("\n", 2)[0] + "\n", validation, 0),
                (good + good.splitlines()[0] + "\n", validation, 0),
                (good, validation + good.splitlines()[0] + "\n", 0),
                (good, validation + "  " + good.splitlines()[0] + "\n", 0),
                (good.replace("pairs=4", "pairs=3", 1), validation, 0),
                (good.replace(self.guards, ""), validation, 0),
                (good.replace(self.ordered, ""), validation, 0),
                (good + self.ordered, validation, 0),
                (good + self.guards, validation, 0),
                (good + "FAIL readback\n", validation, 0),
                (good.replace("live=0", "live=1"), validation, 0),
                (good.replace("uploads=0", "uploads=4"), validation, 0),
                (good, "unexpected diagnostic " + validation, 0),
                (good.replace("discards=2", "discards=1", 1), validation, 0),
                (good, validation + "Validation warning", 0),
                (good, validation + "MTLDebugCommandBuffer invalid state", 0),
                (good, "", 0), (good, validation + "GPU fault\n", 0),
                (good, validation, 1), (good, validation, False)):
            with self.subTest(stdout=stdout, stderr=stderr, status=status), self.assertRaises(ValueError):
                check.audit_region_smoke(stdout, stderr, status, counters=False)

    def test_each_motion_marker_is_exact_and_unique(self):
        regions = "".join(
            f"PASS regions direct={d} alpha={a} decoded={v} orientations=8 pairs=4 rejected=1\n"
            for d, a, v in (("true", "false", "false"), ("false", "false", "false"),
                            ("false", "true", "false"), ("true", "false", "true"),
                            ("false", "false", "true")))
        markers = [f"PASS motion {route} slots=8 samples=4 readbacks=24\n"
                   for route in ("direct", "software", "resize", "rotate")]
        for marker in markers:
            for bad in ("".join(x for x in markers if x != marker),
                        "".join(markers).replace(marker, marker.replace("samples=4", "samples=3")),
                        "".join(markers) + marker):
                with self.subTest(marker=marker, bad=bad), self.assertRaises(ValueError):
                    check.audit_region_smoke(regions + self.ordered + self.guards + self.routes + bad, "Metal API Validation Enabled\n", 0, counters=False)


class ConsumerVerdictControls(unittest.TestCase):
    def test_consumer_runs_both_builds_with_validation_and_audits_each(self):
        evidence = Path('/tmp/region-consumer-evidence')
        builds = [("", "", 0), ("debug output", "debug error", 0),
                  ("", "", 0), ("speed output", "speed error", 0)]

        def stage(directory, name, commands, env, results):
            self.assertEqual(directory, evidence)
            self.assertEqual(name, "region-consumer-control")
            self.assertEqual(env.get("MTL_DEBUG_LAYER"), "1")
            self.assertEqual(len(commands), 4)
            for index, mode in ((0, "none"), (2, "speed")):
                binary = str(evidence / ("region-consumer-" + mode))
                build, run = commands[index:index + 2]
                self.assertEqual(build[:3], ["odin", "build", "odin/video_source/region/consumer"])
                self.assertIn("-o:" + mode, build)
                self.assertIn("-define:VIDEO_SOURCE_COUNTERS=true", build)
                self.assertIn("-define:PIXEL_BUFFER_COUNTERS=true", build)
                self.assertIn("-out:" + binary, build)
                self.assertEqual(run, [binary, binary + ".mov"])
            results.extend(builds)
            return "consumer.log"

        with mock.patch.object(check, "run_stage", side_effect=stage), \
                mock.patch.object(check, "audit_consumer") as audit:
            self.assertEqual(check.consumer_control(evidence), "consumer.log")
            self.assertEqual(audit.call_args_list, [mock.call(*builds[1]), mock.call(*builds[3])])

        for failing_run in (1, 3):
            with self.subTest(failing_run=failing_run), \
                    mock.patch.object(check, "run_stage", side_effect=stage), \
                    mock.patch.object(check, "audit_consumer", side_effect=lambda *args: (
                        (_ for _ in ()).throw(ValueError("bad run"))
                        if args == builds[failing_run] else None)), \
                    self.assertRaisesRegex(ValueError, "bad run"):
                check.consumer_control(evidence)

    def test_requires_exact_markers_and_debug_handles(self):
        markers = [f"PASS motion {route} slots=8 samples=4 readbacks=24"
                   for route in ("direct", "software", "resize", "rotate")]
        shared = [f"PASS shared {route} orders=4 skips=4"
                  for route in ("direct", "software", "resize", "rotate")]
        interleaved = [f"PASS interleaved {route} quads=2 skips=1"
                       for route in ("direct", "software", "resize", "rotate")]
        rejected = [f"PASS rejected {route} siblings=1 duplicate=1"
                    for route in ("direct", "software", "resize", "rotate")]
        edges = [f"PASS edges {route} cases=8"
                 for route in ("direct", "software", "resize", "rotate")]
        pending = [f"PASS pending {route} repeated_current=1 unpublished=1"
                   for route in ("direct", "software", "resize", "rotate")]
        skips = [f"PASS pure-skip {route} cases=6 untouched=1 reuse=1"
                 for route in ("direct", "software", "resize", "rotate")]
        validation = "VALIDATION device_class=AGXDebugDevice command_class=MTLDebugCommandBuffer"
        good = "\n".join([validation, *markers, *shared, *interleaved, *rejected, *edges, *pending, *skips]) + "\n"
        stderr = "Metal API Validation Enabled\n"
        final = "PASS allocators heap=1 temp=1 live=0 bad_frees=0\n"
        for suffix in ("", final * 2, final.replace("live=0", "live=1"),
                       final.replace("temp=1", "temp=0"), final.replace("bad_frees=0", "bad_frees=1")):
            with self.subTest(suffix=suffix), self.assertRaises(ValueError):
                check.audit_consumer(good + suffix, stderr, 0)
        good += final
        check.audit_consumer(good, stderr, 0)
        check.audit_consumer(good, "2026-12-16 16:59:14.788 region-consumer-none[40079:4775768] Metal API Validation Enabled\n", 0)
        # A successful allocation audit must be the final stdout record and
        # cannot be supplied or duplicated on the diagnostics stream.
        for out, err in ((good + validation + "\n", stderr),
                         (good.replace(final, ""), stderr + final),
                         (good, stderr + final)):
            with self.subTest(out=out, err=err), self.assertRaises(ValueError):
                check.audit_consumer(out, err, 0)
        for marker in markers:
            for bad in (good.replace(marker + "\n", ""), good + marker + "\n",
                        good.replace(marker, marker.replace("samples=4", "samples=3"))):
                with self.subTest(marker=marker, bad=bad), self.assertRaises(ValueError):
                    check.audit_consumer(bad, stderr, 0)
        for marker in shared:
            for bad in (good.replace(marker + "\n", ""), good + marker + "\n",
                        good.replace(marker, marker.replace("skips=4", "skips=3"))):
                with self.subTest(marker=marker, bad=bad), self.assertRaises(ValueError):
                    check.audit_consumer(bad, stderr, 0)
        for marker in interleaved:
            for bad in (good.replace(marker + "\n", ""), good + marker + "\n",
                        good.replace(marker, marker.replace("quads=2", "quads=1")),
                        good.replace(marker, marker.replace("skips=1", "skips=0"))):
                with self.subTest(marker=marker, bad=bad), self.assertRaises(ValueError):
                    check.audit_consumer(bad, stderr, 0)
            for out in (good, good.replace(marker + "\n", "")):
                with self.subTest(marker=marker, out=out), self.assertRaises(ValueError):
                    check.audit_consumer(out, stderr + marker + "\n", 0)
        for marker in rejected:
            for bad in (good.replace(marker + "\n", ""), good + marker + "\n",
                        good.replace(marker, marker.replace("duplicate=1", "duplicate=0"))):
                with self.subTest(marker=marker, bad=bad), self.assertRaises(ValueError):
                    check.audit_consumer(bad, stderr, 0)
        for marker in edges:
            for bad in (good.replace(marker + "\n", ""), good + marker + "\n",
                        *(good.replace(marker, marker.replace("cases=8", count))
                          for count in ("cases=6", "cases=7", "cases=9", ""))):
                with self.subTest(marker=marker, bad=bad), self.assertRaises(ValueError):
                    check.audit_consumer(bad, stderr, 0)
            # A success printed on stderr must neither replace a missing stdout
            # result nor hide a duplicate beside the Metal validation banner.
            for out in (good, good.replace(marker + "\n", "")):
                with self.subTest(marker=marker, out=out), self.assertRaises(ValueError):
                    check.audit_consumer(out, stderr + marker + "\n", 0)
        for marker in pending:
            for bad in (good.replace(marker + "\n", ""), good + marker + "\n",
                        good.replace(marker, marker.replace("unpublished=1", "unpublished=0")),
                        good.replace(marker, marker.replace("repeated_current=1", "repeated_current=0"))):
                with self.subTest(marker=marker, bad=bad), self.assertRaises(ValueError):
                    check.audit_consumer(bad, stderr, 0)
            for out in (good, good.replace(marker + "\n", "")):
                with self.subTest(marker=marker, out=out), self.assertRaises(ValueError):
                    check.audit_consumer(out, stderr + marker + "\n", 0)
        for marker in skips:
            for bad in (good.replace(marker + "\n", ""), good + marker + "\n",
                        good.replace(marker, marker.replace("cases=6", "cases=5")),
                        good.replace(marker, marker.replace("cases=6", "cases=7")),
                        good.replace(marker, marker.replace("cases=6 ", "")),
                        good.replace(marker, marker.replace("untouched=1", "untouched=0")),
                        good.replace(marker, marker.replace("reuse=1", "reuse=0"))):
                with self.subTest(marker=marker, bad=bad), self.assertRaises(ValueError):
                    check.audit_consumer(bad, stderr, 0)
            for out in (good, good.replace(marker + "\n", "")):
                with self.subTest(marker=marker, out=out), self.assertRaises(ValueError):
                    check.audit_consumer(out, stderr + marker + "\n", 0)
        for out, err, status in ((good.replace("AGXDebugDevice", "AGXDevice"), stderr, 0),
                                 (good.replace("MTLDebugCommandBuffer", "MTLCommandBuffer"), stderr, 0),
                                 (good, "", 0), (good, stderr + "GPU fault\n", 0),
                                 (good, "unexpected diagnostic Metal API Validation Enabled\n", 0),
                                 (good, "2026-12-16 16:59:14.788 region-consumer-none[40079:4775768] warning Metal API Validation Enabled\n", 0),
                                 (good + "unexpected\n", stderr, 0), (good, stderr, 1),
                                 (good, stderr, False)):
            with self.assertRaises(ValueError):
                check.audit_consumer(out, err, status)


class OdinReplayVerdictControls(unittest.TestCase):
    def test_requires_both_complete_clean_verdicts(self):
        build = ("", "", 0)
        good = ("Replayed 202 traces (region) leaks=0 bad_frees=0\n", "", 0)
        check.audit_odin_replay([build, good, build, good], 202)
        for index in (0, 2):
            for status in (1, False):
                results = [build, good, build, good]
                results[index] = ("", "", status)
                with self.subTest(index=index, status=status), self.assertRaises(ValueError):
                    check.audit_odin_replay(results, 202)
        for bad in (("", "", 0),
                    (good[0].replace("202", "201"), "", 0),
                    (good[0] + "extra\n", "", 0),
                    (good[0], "memory error\n", 0),
                    (good[0], "", 1),
                    (good[0].replace("leaks=0", "leaks=1"), "", 0)):
            for index in (1, 3):
                results = [build, good, build, good]
                results[index] = bad
                with self.subTest(bad=bad, index=index), self.assertRaises(ValueError):
                    check.audit_odin_replay(results, 202)
        for count, results in ((201, [build, good, build, good]), (202, [build, good])):
            with self.assertRaises(ValueError):
                check.audit_odin_replay(results, count)


class QuintVerdictControls(unittest.TestCase):
    DIRECTED = "ok skip_retry passed 1 test(s)\n1 passing (12ms)\n"
    RANDOM = "Checked invariants: safe\n[ok] No violation found (42ms at 13 traces/second).\n"

    def test_complete_verdicts(self):
        check.audit_quint_output(self.DIRECTED, 0, "skip_retry")
        check.audit_quint_output(self.RANDOM, 0)

    def test_exit_status_must_be_an_integer(self):
        for status in (False, 0.0, None, "0"):
            with self.subTest(status=status):
                with self.assertRaises(ValueError):
                    check.audit_quint_output(self.RANDOM, status)

    def test_directed_rejects_wrong_incomplete_and_mixed_results(self):
        for output, status in (
            (self.DIRECTED, 1), (self.DIRECTED, -9),
            (self.DIRECTED.replace("skip_retry", "other"), 0),
            (self.DIRECTED.replace("1 test(s)", "2 test(s)"), 0),
            (self.DIRECTED.replace(" (12ms)", ""), 0),
            (self.DIRECTED + self.DIRECTED, 0),
            (self.DIRECTED + "fail other\n", 0),
            (self.DIRECTED + self.RANDOM, 0),
            (self.DIRECTED + "error: backend failed\n", 0),
        ):
            with self.subTest(output=output, status=status):
                with self.assertRaises(ValueError):
                    check.audit_quint_output(output, status, "skip_retry")

    def test_random_rejects_wrong_incomplete_and_mixed_results(self):
        for output in (
            "", self.RANDOM.replace("safe", "other"),
            self.RANDOM.replace(" at 13 traces/second", ""),
            self.RANDOM + self.RANDOM, self.RANDOM + self.DIRECTED,
            self.RANDOM + "[error] unknown\n",
            self.RANDOM + "Checked invariants: other\n",
            self.RANDOM + "[ok] No violation found\n",
        ):
            with self.subTest(output=output):
                with self.assertRaises(ValueError):
                    check.audit_quint_output(output, 0)

    def test_success_cannot_mask_fatal_diagnostics(self):
        for verdict, directed in ((self.DIRECTED, "skip_retry"), (self.RANDOM, None)):
            for diagnostic in ("FATAL: backend stopped", "panic: backend stopped",
                               "Exception: backend stopped", "execution aborted"):
                with self.subTest(directed=directed, diagnostic=diagnostic):
                    with self.assertRaises(ValueError):
                        check.audit_quint_output(verdict + diagnostic + "\n", 0, directed)


class RegionInventoryControls(unittest.TestCase):
    def test_inventory_accepts_real_tests(self):
        check.require_region_tests()

    def test_missing_duplicate_and_non_test_declarations_are_rejected(self):
        path = check.ROOT / "odin/video_source/decisions/region_test.odin"
        original = path.read_text(encoding="utf-8")
        name = "region_skip_reuse_rejects_old_receipt"
        for changed in (
            original.replace(name, name + "_removed"),
            original + "\n@(test)\n" + name + " :: proc(t: ^testing.T) {}\n",
            original.replace("@(test)\n" + name, "// @(test)\n" + name),
        ):
            with self.subTest(changed=changed[-100:]):
                with mock.patch.object(Path, "read_text", return_value=changed):
                    with self.assertRaisesRegex(ValueError, "missing or duplicate"):
                        check.require_region_tests()


class RegionVectorControls(unittest.TestCase):
    def setUp(self):
        self.rows = [f"region {p} {ok} {encoded} | 0 0 0"
                     for p in range(3) for ok in range(2) for encoded in range(2)]
        self.rows += [f"cancel {p} {success} | 0 0 0"
                      for p in range(3) for success in range(2)]
        self.rows += [f"poll {p} {result} {fresh} | 0 0 0"
                      for p in range(3) for result in range(4) for fresh in range(2)]
        self.rows += [f"preflight {handles} {capacity} {used} | 0"
                      for handles in range(2) for capacity in range(1, 17)
                      for used in range(capacity + 2)]
        self.rows += [f"composed {status} {encoded} {success} | 0 0 0 0 0 0 0 0"
                      for status in range(9) for encoded in range(2) for success in range(2)]
        self.rows += [f"receipt {mask} {phase} {op} | 0"
                      for mask in range(1024) for phase in range(3) for op in range(3)]
        self.rows += [f"receipt_edge {scenario} {phase} {op} | 0"
                      for scenario in range(6) for phase in range(3) for op in range(3)]
        self.good = "\n".join(self.rows) + "\n"

    def test_accepts_complete_tables_in_any_order(self):
        check.compare_region_vectors([self.good, "\n".join(reversed(self.rows)) + "\n", self.good])

    def test_receipt_inventory_and_disagreement_rejected(self):
        row = "receipt 1023 2 2 | 0\n"
        for bad in (self.good.replace(row, ""),
                    self.good.replace(row, "receipt 1023 2 2 | 1\n"),
                    self.good + row):
            with self.assertRaises(ValueError):
                check.compare_region_vectors([self.good, bad, self.good])

    def test_receipt_edge_inventory_and_first_difference(self):
        row = "receipt_edge 3 2 2 | 0\n"
        with self.assertRaisesRegex(ValueError, "missing or extra"):
            check.compare_region_vectors([self.good.replace(row, "")] * 3)
        with self.assertRaisesRegex(ValueError, "key=receipt_edge 3 2 2 expected=0 actual=2"):
            check.compare_region_vectors([self.good, self.good.replace(row, row.replace("| 0", "| 2")), self.good])

    def test_composed_inventory_and_values_are_compared(self):
        row = "composed 8 0 0 | 0 0 0 0 0 0 0 0\n"
        for bad in (self.good.replace(row, ""), self.good + row,
                    self.good.replace(row, "composed 8 0 0 | 0 1 0 0 0 0 0 0\n"),
                    self.good.replace(row, "composed 9 0 0 | 0 0 0 0 0 0 0 0\n")):
            with self.assertRaises(ValueError):
                check.compare_region_vectors([self.good, bad, self.good])

    def test_resource_deltas_and_exact_input_inventory(self):
        inventory = check.compare_region_vectors([self.good] * 3)
        self.assertEqual(sum(inventory["counts"].values()), 9684)
        self.assertEqual(inventory["inputs_sha256"],
                         "9689b9903eb82de248dc4581a837ed05003512b342a7d632e20939d547f10bd1")
        row = "composed 8 0 0 | 0 0 0 0 0 0 0 0"
        for suffix in ("1 0", "0 1"):
            bad = self.good.replace(row, row[:-3] + suffix)
            with self.assertRaisesRegex(ValueError, "key=composed 8 0 0"):
                check.compare_region_vectors([self.good, self.good, bad])
        for malformed in (self.good[:-1], self.good.replace(" | ", "\r | ", 1),
                          self.good.replace(row, row[:-1] + "18446744073709551616")):
            with self.assertRaises(ValueError):
                check.compare_region_vectors([malformed] * 3)

    def test_transcript_framing_preserves_producer_output(self):
        transcript = "stdout:\n" + self.good + "\nstderr:\n\nexit=0 duration=1\n"
        groups = check.re.findall(r"(?ms)^stdout:\n(.*?)\nstderr:\n", transcript)
        self.assertEqual(groups, [self.good])
        check.compare_region_vectors(groups * 3)
        with self.assertRaises(ValueError):
            check.compare_region_vectors([self.good + "\n"] * 3)

    def test_rejects_missing_duplicate_malformed_and_divergent_tables(self):
        cases = ["\n".join(self.rows[:-1]) + "\n", self.good + self.rows[0] + "\n",
                 self.good + "extra\n", self.good.replace(" | ", " |  ", 1),
                 self.good.replace(" | 0 0 0", " | 1 0 0", 1)]
        for bad in cases:
            for index in range(3):
                with self.subTest(bad=bad, index=index):
                    outputs = [self.good] * 3
                    outputs[index] = bad
                    with self.assertRaises(ValueError):
                        check.compare_region_vectors(outputs)
        with self.assertRaises(ValueError):
            check.compare_region_vectors([self.good, self.good])

    def test_preflight_boundary_rows_are_required_even_if_all_producers_agree(self):
        for key in ("preflight 0 1 0", "preflight 1 1 2",
                    "preflight 0 16 16", "preflight 1 16 17"):
            row = key + " | 0\n"
            with self.subTest(key=key), self.assertRaises(ValueError):
                check.compare_region_vectors([self.good.replace(row, "")] * 3)

    def test_preflight_malformed_extra_and_divergent_rows_rejected(self):
        original = "preflight 1 16 17 | 0"
        for replacement in ("preflight 1 16 17 | 1",
                            "preflight 1 16 17 | 3",
                            "preflight 1 16 017 | 0",
                            "preflight 1 16 18 | 0"):
            bad = self.good.replace(original, replacement)
            with self.subTest(replacement=replacement), self.assertRaises(ValueError):
                check.compare_region_vectors([self.good, self.good, bad])
        for extra in ("preflight 1 16 18 | 0\n", "preflight 1 0 0 | 0\n"):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                check.compare_region_vectors([self.good + extra] * 3)


class TraceEnvelopeControls(unittest.TestCase):
    def test_directed_inputs_reject_changed_slot_and_observations(self):
        def row(op, index, ok=False, encoded=False, cleanup=False):
            return {"op": op, "index": {"#bigint": str(index)}, "ok": ok,
                    "encoded": encoded, "cleanup": cleanup}
        trace = {"states": [row("init", 0), row("draw", 0, True, True),
                            row("draw", 1, True, False, True), row("pending", 0), row("seek", 0),
                            row("finish", 0, True)]}
        check.audit_directed_inputs(trace, "sharedSkipTest")
        for key, value in (("index", {"#bigint": "0"}), ("ok", False),
                           ("encoded", True), ("cleanup", False), ("ok", 1)):
            changed = json.loads(json.dumps(trace))
            changed["states"][2][key] = value
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                check.audit_directed_inputs(changed, "sharedSkipTest")
        with self.assertRaises(ValueError):
            check.audit_directed_inputs(trace, "unknown")
        changed = json.loads(json.dumps(trace))
        changed["states"][3]["ok"] = True
        with self.assertRaises(ValueError):
            check.audit_directed_inputs(changed, "sharedSkipTest")

    def test_rejects_malformed_envelopes_and_actions(self):
        good = {"#meta": {"status": "ok"},
                "states": [{"op": "init"}, {"op": "draw"}]}
        self.assertEqual(check.audit_trace_envelope(good, 1, "trace"), ["init", "draw"])
        for bad in (None, [], {"#meta": None}, {"#meta": []},
                    {"#meta": {"status": "error"}, "states": good["states"]},
                    {"#meta": {"status": "ok"}, "states": None},
                    {"#meta": {"status": "ok"}, "states": [None, {"op": "draw"}]},
                    {"#meta": {"status": "ok"}, "states": [{"op": "init"}]},
                    {"#meta": {"status": "ok"}, "states": [{"op": "draw"}, {"op": "draw"}]},
                    {"#meta": {"status": "ok"}, "states": [{"op": "init"}, {"op": "other"}]},
                    {"#meta": {"status": "ok"}, "states": [{"op": "init"}, {"op": []}]},
                    {"#meta": {"status": "ok"}, "states": [{"op": "init"}, {"op": {}}]}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                check.audit_trace_envelope(bad, 1, "trace")


class StageTranscriptControls(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=check.raven_output(), prefix="region-stage-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_nonzero_exit_retains_complete_transcript(self):
        result = subprocess.CompletedProcess(["tool", "arg"], 7,
                                             stdout="first\nlast\n", stderr="diagnostic\n")
        with mock.patch.object(check.subprocess, "run", return_value=result):
            with self.assertRaisesRegex(ValueError, "exited 7"):
                check.run_stage(self.root, "sample", [["tool", "arg"]])
        log = (self.root / "sample.log").read_text(encoding="utf-8")
        self.assertGreaterEqual(json.loads(log.splitlines()[0])["timeout"], 1800)
        for item in ('"argv": ["tool", "arg"]',
                     "first\nlast\n", "diagnostic\n", "exit=7 duration="):
            self.assertIn(item, log)

    def test_results_preserve_output_even_with_log_delimiters(self):
        stdout = "value\nstderr:\nforged\nexit=0 duration=1\n"
        stderr = "stdout:\nmore\n"
        result = subprocess.CompletedProcess(["tool"], 0, stdout=stdout, stderr=stderr)
        results = []
        with mock.patch.object(check.subprocess, "run", return_value=result):
            check.run_stage(self.root, "sample", [["tool"]], results=results)
        self.assertEqual(results, [(stdout, stderr, 0)])
        with self.assertRaises(ValueError):
            check.compare_region_vectors([stdout] * 3)

    def test_timeout_is_failure_and_records_partial_output(self):
        failure = subprocess.TimeoutExpired(["tool"], 900, output=b"partial", stderr=b"detail")
        with mock.patch.object(check.subprocess, "run", side_effect=failure):
            with self.assertRaisesRegex(ValueError, "timed out"):
                check.run_stage(self.root, "sample", [["tool"]])
        log = (self.root / "sample.log").read_text(encoding="utf-8")
        for item in ("partial", "detail", "exit=timeout duration="):
            self.assertIn(item, log)

    def test_failed_command_prevents_later_commands(self):
        result = subprocess.CompletedProcess(["first"], 1, stdout="", stderr="failed")
        with mock.patch.object(check.subprocess, "run", return_value=result) as runner:
            with self.assertRaises(ValueError):
                check.run_stage(self.root, "sample", [["first"], ["second"]])
        self.assertEqual(runner.call_count, 1)
        self.assertNotIn('"second"', (self.root / "sample.log").read_text(encoding="utf-8"))

    def test_launch_failure_is_recorded_and_prevents_later_commands(self):
        with mock.patch.object(check.subprocess, "run", side_effect=FileNotFoundError("missing tool")) as runner:
            with self.assertRaisesRegex(ValueError, "could not start"):
                check.run_stage(self.root, "sample", [["missing"], ["second"]])
        self.assertEqual(runner.call_count, 1)
        log = (self.root / "sample.log").read_text(encoding="utf-8")
        self.assertIn("missing tool", log)
        self.assertIn("exit=launch-failed duration=", log)
        self.assertNotIn('"second"', log)


class ModelControlTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=check.raven_output(), prefix="region-model-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def run_control(self, version=check.quint_version() + "\n", second="sharedSkipTest", status=0):
        outputs = [version, "", "ok skipRetryTest passed 1 test(s)\n1 passing (1ms)\n",
                   f"ok {second} passed 1 test(s)\n1 passing (1ms)\n"]
        results = [subprocess.CompletedProcess([], 0, stdout=out, stderr="") for out in outputs]
        results[-1].returncode = status
        with mock.patch.object(check, "raven_output", return_value=self.root), \
                mock.patch.object(check.subprocess, "run", side_effect=results) as runner:
            result = check.region_model_control(self.root)
        return result, runner

    def test_runs_each_named_test_with_anchored_match(self):
        result, runner = self.run_control()
        self.assertEqual(result, "region-model-control.log")
        self.assertEqual(runner.call_count, 4)
        for call in runner.call_args_list:
            self.assertEqual(call.kwargs["cwd"], self.root)
        self.assertIn("--match=^skipRetryTest$", runner.call_args_list[2].args[0])
        self.assertIn("--match=^sharedSkipTest$", runner.call_args_list[3].args[0])

    def test_wrong_version_wrong_test_and_failure_are_rejected(self):
        cases = (
            ({"version": f"1{check.quint_version()}\n"}, "wrong Quint version"),
            ({"version": f"Quint {check.quint_version()}\n"}, "wrong Quint version"),
            ({"second": "other"}, "invalid directed Quint verdict"),
            ({"status": 1}, "region-model-control exited 1"),
        )
        for kwargs, message in cases:
            with self.subTest(kwargs=kwargs):
                (self.root / "region-model-control.log").unlink(missing_ok=True)
                with self.assertRaisesRegex(ValueError, message):
                    self.run_control(**kwargs)


class EvidenceControls(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=check.raven_output(), prefix="region-gate-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def invoke(self, value):
        env = os.environ.copy()
        env.pop("RIELA_VIDEO_EVIDENCE", None)
        if value is not None:
            env["RIELA_VIDEO_EVIDENCE"] = str(value)
        return subprocess.run([sys.executable, "-B", str(Path(check.__file__))],
                              env=env, capture_output=True, text=True, timeout=check_jobs.TIMEOUT)

    def test_missing_relative_and_outside_rejected(self):
        for value in (None, "relative", self.root / "missing", Path(tempfile.gettempdir())):
            with self.subTest(value=value):
                result = self.invoke(value)
                self.assertEqual(result.returncode, 1)
                self.assertIn("rejected", result.stderr)

    def test_nonempty_and_symlink_rejected_without_modification(self):
        existing = self.root / "existing"
        existing.mkdir()
        marker = existing / "marker"
        marker.write_text("keep", encoding="utf-8")
        target = self.root / "target"
        target.mkdir()
        alias = self.root / "alias"
        alias.symlink_to(target, target_is_directory=True)
        for value in (existing, alias):
            with self.subTest(value=value):
                result = self.invoke(value)
                self.assertEqual(result.returncode, 1)
                self.assertIn("rejected", result.stderr)
        self.assertEqual(marker.read_text(encoding="utf-8"), "keep")
        self.assertEqual(list(target.iterdir()), [])

    def test_fresh_evidence_fails_without_manifest(self):
        evidence = self.root / "fresh"
        evidence.mkdir()
        def stage(_evidence, name, commands, **kwargs):
            if name == "shared-commands":
                kwargs["results"].append((
                    "PASS 9 directed and 200 random command traces, builds=none,speed, "
                    "owner reuse and lost sibling controls\n", "", 0))
            if name == "benchmark":
                kwargs["results"].extend([("", "", 0)] * 3 + [(
                    "PASS 2160 accounting and 2160 timing frames, report SHA-256 " + "a" * 64 + "\n", "", 0)])
            return name + ".log"

        with mock.patch.dict(os.environ, {"RIELA_VIDEO_EVIDENCE": str(evidence)}), \
                mock.patch.object(check, "package_stages", return_value={"debug": "debug.log", "speed": "speed.log", "deps": "deps.log"}), \
                mock.patch.object(check, "region_vector_control", return_value="region-vector-control.log"), \
                mock.patch.object(check, "lean_stage", return_value="lean.log"), \
                mock.patch.object(check, "region_model_control", return_value="region-model-control.log"), \
                mock.patch.object(check, "region_trace_control", return_value="region-trace-control.log"), \
                mock.patch.object(check, "audit_mutation_runs"), \
                mock.patch.object(check, "region_smoke_control", return_value="region-smoke-control.log"), \
                mock.patch.object(check, "consumer_control", return_value="region-consumer-control.log"), \
                mock.patch.object(check, "run_stage", side_effect=stage), \
                mock.patch.object(check, "command_evidence", return_value={"quint": "q.log", "replay": "r.log"}), \
                mock.patch.object(check, "audit_odin_replay"):
            self.assertEqual(check.main(), 1)
        self.assertFalse((evidence / "manifest.json").exists())
        self.assertFalse((evidence / ".manifest.pending").exists())

    def test_shared_command_failure_stops_later_stages(self):
        verdict = ("PASS 9 directed and 200 random command traces, builds=none,speed, "
                   "owner reuse and lost sibling controls\n", "", 0)
        for results in ([], [verdict, verdict], [(verdict[0], "warning\n", 0)],
                        [(verdict[0].replace("200", "199"), "", 0)],
                        [(verdict[0], "", 1)]):
            with self.subTest(results=results):
                evidence = self.root / ("case" + str(len(list(self.root.iterdir()))))
                evidence.mkdir()
                called = []
                def stage(_evidence, name, commands, **kwargs):
                    called.append(name)
                    if name == "shared-commands":
                        kwargs["results"].extend(results)
                    return name + ".log"
                with mock.patch.dict(os.environ, {"RIELA_VIDEO_EVIDENCE": str(evidence)}), \
                        mock.patch.object(check, "package_stages", return_value={}), \
                        mock.patch.object(check, "decision_checks", return_value={}), \
                        mock.patch.object(check, "run_stage", side_effect=stage), \
                        mock.patch.object(check, "region_smoke_control") as smoke, \
                        mock.patch.object(check, "consumer_control") as consumer:
                    self.assertEqual(check.main(), 1)
                self.assertEqual(called, ["shared-commands"])
                smoke.assert_not_called()
                consumer.assert_not_called()
                self.assertFalse((evidence / "manifest.json").exists())

    def test_parent_traversal_rejected(self):
        child = self.root / "child"
        child.mkdir()
        with self.assertRaises(ValueError):
            check.evidence_directory(str(child / ".." / "child"))


class ManifestControls(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=check.raven_output(), prefix="region-manifest-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.started = time.time_ns()
        self.data = {"complete": True, "failures": [], "skipped": [],
                     "stages": {name: name + ".log" for name in check.REQUIRED}}
        for name in check.REQUIRED:
            (self.root / (name + ".log")).write_text("output\nexit=0\n", encoding="utf-8")
        self.write_manifest()

    def write_manifest(self):
        (self.root / "manifest.json").write_text(json.dumps(self.data), encoding="utf-8")

    def test_publish_only_after_all_logs_validate(self):
        manifest = self.root / "manifest.json"
        manifest.unlink()
        stages = self.data["stages"]
        for bad in (dict(stages, replay="missing.log"), dict(stages, native=stages["speed"])):
            with self.assertRaises(ValueError):
                check.publish_manifest(self.root, self.started, bad)
            self.assertFalse(manifest.exists())
            self.assertFalse((self.root / ".manifest.pending").exists())
        check.publish_manifest(self.root, self.started, stages)
        self.assertEqual(check.validate_manifest(self.root, self.started), self.data)
        with self.assertRaises(ValueError):
            check.publish_manifest(self.root, self.started, stages)

    def test_native_requires_both_complete_runs(self):
        smoke, consumer = "region-smoke-control.log", "region-consumer-control.log"
        line = "exit=0 duration=0.140\n"
        with mock.patch.object(check, "region_smoke_control", return_value=smoke), \
                mock.patch.object(check, "consumer_control", return_value=consumer):
            for a, b in ((7, 4), (8, 3), (8, 5), (8, 4)):
                folder = self.root / f"case-{a}-{b}"
                folder.mkdir()
                (folder / smoke).write_text(line * a)
                (folder / consumer).write_text(line * b)
                if (a, b) == (8, 4):
                    name = check.native_stage(folder, self.started, "d" * 64)
                    self.assertEqual((folder / name).read_text().count(line), 12)
                else:
                    with self.assertRaises(ValueError):
                        check.native_stage(folder, self.started, "d" * 64)

    def test_digest_detects_nested_source_edits(self):
        path = self.root / "vendor/gekko/pixel_buffer/fixture.odin"
        path.parent.mkdir(parents=True)
        path.write_text("first")
        before = check.source_digest(self.root)
        path.write_text("other")
        self.assertNotEqual(before, check.source_digest(self.root))

    def test_valid_inventory(self):
        self.assertEqual(check.validate_manifest(self.root, self.started), self.data)

    def test_incomplete_and_wrong_inventory(self):
        for key, value in (("complete", 1), ("failures", ["failed"]),
                           ("skipped", ["native"]), ("stages", {})):
            with self.subTest(key=key):
                original = self.data[key]
                self.data[key] = value
                self.write_manifest()
                with self.assertRaises(ValueError):
                    check.validate_manifest(self.root, self.started)
                self.data[key] = original

    def test_extra_fields_and_stages_rejected(self):
        self.data["unexpected"] = True
        self.write_manifest()
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)
        del self.data["unexpected"]
        self.data["stages"]["unexpected"] = "lean.log"
        self.write_manifest()
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_stage_values_must_be_strings_and_distinct(self):
        for value in (None, False, 0, [], {}, "vectors.log"):
            with self.subTest(value=value):
                self.data["stages"]["lean"] = value
                self.write_manifest()
                with self.assertRaises(ValueError):
                    check.validate_manifest(self.root, self.started)

    def test_nonregular_stage_rejected_without_reading_it(self):
        fifo = self.root / "fifo.log"
        os.mkfifo(fifo)
        self.data["stages"]["lean"] = fifo.name
        self.write_manifest()
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_duplicate_json_key(self):
        (self.root / "manifest.json").write_text('{"complete":true,"complete":true}', encoding="utf-8")
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_duplicate_nested_stage_key_and_malformed_json(self):
        manifest = self.root / "manifest.json"
        for content in ('{"stages":{"lean":"a","lean":"b"}}', '{'):
            with self.subTest(content=content):
                manifest.write_text(content, encoding="utf-8")
                with self.assertRaises(ValueError):
                    check.validate_manifest(self.root, self.started)

    def test_non_utf8_manifest_rejected(self):
        (self.root / "manifest.json").write_bytes(b"\xff")
        with self.assertRaisesRegex(ValueError, "UTF-8"):
            check.validate_manifest(self.root, self.started)

    def test_manifest_symlink_and_external_hardlinks_rejected(self):
        manifest = self.root / "manifest.json"
        alias = self.root.parent / (self.root.name + "-alias")
        self.addCleanup(lambda: alias.unlink(missing_ok=True))
        os.link(manifest, alias)
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)
        alias.unlink()
        manifest.rename(alias)
        manifest.symlink_to(alias)
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_stage_external_hardlink_rejected(self):
        alias = self.root.parent / (self.root.name + "-stage-alias")
        self.addCleanup(lambda: alias.unlink(missing_ok=True))
        os.link(self.root / "lean.log", alias)
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_invalid_paths_and_empty_log(self):
        for value in ("../outside", "/tmp/outside", "./lean.log", "missing.log", "",
                      "nested//lean.log", "lean.log/", "lean\x00.log"):
            with self.subTest(value=value):
                self.data["stages"]["lean"] = value
                self.write_manifest()
                with self.assertRaises(ValueError):
                    check.validate_manifest(self.root, self.started)
        self.data["stages"]["lean"] = "lean.log"
        (self.root / "lean.log").write_text("", encoding="utf-8")
        self.write_manifest()
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_symlink_and_hardlink_rejected(self):
        log = self.root / "vectors.log"
        log.unlink()
        log.symlink_to(self.root / "lean.log")
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)
        log.unlink()
        os.link(self.root / "lean.log", log)
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_manifest_cannot_be_used_as_stage_log(self):
        self.data["stages"]["lean"] = "manifest.json"
        self.write_manifest()
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)
        alias = self.root / "manifest-alias.log"
        os.link(self.root / "manifest.json", alias)
        self.data["stages"]["lean"] = alias.name
        self.write_manifest()
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_nested_symlink_and_directory_rejected(self):
        nested = self.root / "nested"
        nested.mkdir()
        (nested / "alias").symlink_to(self.root, target_is_directory=True)
        for value in ("nested/alias/lean.log", "nested"):
            with self.subTest(value=value):
                self.data["stages"]["lean"] = value
                self.write_manifest()
                with self.assertRaises(ValueError):
                    check.validate_manifest(self.root, self.started)
    def test_stale_log_and_manifest_rejected(self):
        log = self.root / "lean.log"
        os.utime(log, ns=(1, 1))
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)
        log.write_text("fresh", encoding="utf-8")
        os.utime(self.root / "manifest.json", ns=(1, 1))
        with self.assertRaises(ValueError):
            check.validate_manifest(self.root, self.started)

    def test_log_modified_after_manifest_rejected(self):
        manifest_time = (self.root / "manifest.json").stat().st_mtime_ns
        log = self.root / "lean.log"
        os.utime(log, ns=(manifest_time + 1_000_000_000, manifest_time + 1_000_000_000))
        with self.assertRaisesRegex(ValueError, "modified after manifest"):
            check.validate_manifest(self.root, self.started)


class DefaultModes(unittest.TestCase):
    """The default run: no optimized compile, no speed stage, and a bad value is an error."""

    def load(self, value=None):
        import importlib.util
        with mock.patch.dict(os.environ):
            os.environ.pop("ODIN_CHECK_RELEASE", None)
            if value is not None:
                os.environ["ODIN_CHECK_RELEASE"] = value
            spec = importlib.util.spec_from_file_location("check_default", Path(check.__file__))
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
        return module

    def default(self):
        """Keep the variable unset while the module under test runs."""
        patch = mock.patch.dict(os.environ)
        patch.start()
        self.addCleanup(patch.stop)
        os.environ.pop("ODIN_CHECK_RELEASE", None)

    def test_bad_value_is_an_error(self):
        with self.assertRaises(SystemExit) as raised:
            self.load("0")
        self.assertEqual(raised.exception.code, 2)

    def test_native_commands_and_verdicts_have_no_optimized_build(self):
        self.default()
        module = self.load()
        self.assertNotIn("speed", module.REQUIRED)
        self.assertNotIn("benchmark", module.REQUIRED)
        self.assertIn("debug", module.REQUIRED)
        commands = []

        def stage(evidence, name, stage_commands, results=None, **kwargs):
            commands.extend(stage_commands)
            results.extend([("", "", 0)] * len(stage_commands))
            return name + ".log"

        with mock.patch.object(module, "run_stage", stage), mock.patch.object(module, "audit_region_smoke"), \
                mock.patch.object(module, "audit_consumer"):
            module.region_smoke_control(Path("evidence"))
            module.consumer_control(Path("evidence"))
        flat = [word for command in commands for word in command]
        self.assertEqual(flat.count("-o:none"), 3)
        self.assertEqual([word for word in flat if "-o:speed" in word], [])
        module.audit_shared_commands("PASS 9 directed and 200 random command traces, builds=none, "
                                     "owner reuse and lost sibling controls\n", "", 0)
        with self.assertRaises(ValueError):
            module.audit_shared_commands("PASS 9 directed and 200 random command traces, builds=none,speed, "
                                         "owner reuse and lost sibling controls\n", "", 0)


class DirectEntryEvaluator(unittest.TestCase):
    """The direct entry runs without the source task's export: no download may be possible."""

    RELEASE = "v0.5.0"
    PASSED = "ok {} passed 1 test(s)\n1 passing (1ms)\n"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(dir=check.raven_output(), prefix="region-evaluator-test-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.quint = self.root / "quint"
        self.quint.write_text(f"QUINT_EVALUATOR_VERSION = '{self.RELEASE}'")
        self.evidence = self.root / "evidence"
        self.evidence.mkdir()
        self.seen = []

    def cache(self, name, mode=0o755, release=RELEASE):
        home = self.root / name
        path = home / f"rust-evaluator-{release}" / "quint_evaluator"
        path.parent.mkdir(parents=True)
        path.write_text(name)
        path.chmod(mode)
        return home

    def evaluate(self, stage, env):
        home = Path(env.get("QUINT_HOME", self.root / "inherited"))
        self.seen.append((stage, home))

    def stage(self, evidence, stage, commands, env=None, cwd=None, results=None):
        self.evaluate(stage, os.environ if env is None else env)
        if stage == "region-model-control":
            answers = [check.quint_version() + "\n", "", self.PASSED.format("skipRetryTest"), self.PASSED.format("sharedSkipTest")]
            results.extend((text, "", 0) for text in answers)
        elif stage == "region-trace-control":
            raise ValueError("stop after trace generation")
        elif results is not None:
            results.extend(("", "", 0) for _ in commands)
        return stage + ".log"

    def enter(self, configured, decisions, controls=True):
        environment = {key: value for key, value in os.environ.items() if key != "QUINT_HOME"}
        environment["HOME"] = str(self.cache("decoy-home/.quint").parent)
        environment[check.check_modes.CONTROLS_ENV] = "1" if controls else ""
        if configured is not None:
            environment["QUINT_HOME"] = str(configured)
        patches = [
            mock.patch.dict(os.environ, environment, clear=True),
            mock.patch.object(check, "evidence_directory", return_value=self.evidence),
            mock.patch.object(check, "source_digest", return_value="digest"),
            mock.patch.object(check, "package_stages", return_value={}),
            mock.patch.object(check, "run_stage", self.stage),
            mock.patch.object(check.quint_evaluator, "pinned_quint", return_value=str(self.quint)),
            *decisions,
        ]
        for patch in patches:
            patch.start()
        try:
            with mock.patch("sys.stdout"), mock.patch("sys.stderr"):
                return check.main()
        finally:
            for patch in reversed(patches):
                patch.stop()

    def private(self):
        for stage, home in self.seen:
            self.assertEqual(home, self.evidence / "quint-home", stage)
            copy = home / f"rust-evaluator-{self.RELEASE}" / "quint_evaluator"
            self.assertEqual(copy.read_text(), "configured", stage)

    def test_unusable_caches_evaluate_nothing(self):
        stubs = [mock.patch.object(check, "lean_stage", return_value="lean.log"),
                 mock.patch.object(check, "region_vector_control", return_value="vectors.log")]
        for name, configured in (
                ("missing", self.root / "absent"),
                ("wrong release", self.cache("wrong", release="v0.4.9")),
                ("not executable", self.cache("plain", mode=0o644))):
            with self.subTest(name):
                self.seen.clear()
                (self.root / "decoy-home").exists() and shutil.rmtree(self.root / "decoy-home")
                self.assertEqual(self.enter(configured, stubs), 1)
                self.assertEqual(self.seen, [])

    def test_model_and_traces_use_the_private_copy_of_the_configured_cache(self):
        stubs = [mock.patch.object(check, "lean_stage", return_value="lean.log"),
                 mock.patch.object(check, "region_vector_control", return_value="vectors.log")]
        self.assertEqual(self.enter(self.cache("configured"), stubs), 1)
        self.assertEqual([stage for stage, _ in self.seen], ["region-model-control", "region-trace-control"])
        self.private()

    def test_command_audit_and_mutations_use_the_private_copy(self):
        stubs = [mock.patch.object(check, "decision_checks", return_value={}),
                 mock.patch.object(check, "command_evidence", return_value={}),
                 mock.patch.object(check, "audit_shared_commands"),
                 mock.patch.object(check, "audit_mutation_runs"),
                 mock.patch.object(check, "native_stage", return_value="native.log"),
                 mock.patch.object(check, "benchmark_stage", return_value="benchmark.log"),
                 mock.patch.object(check, "publish_manifest")]
        self.assertEqual(self.enter(self.cache("configured"), stubs), 0)
        self.assertEqual([stage for stage, _ in self.seen], ["shared-commands", "mutations"])
        self.private()

    def test_default_keeps_the_input_refusal_stage(self):
        stubs = [mock.patch.object(check, "decision_checks", return_value={}),
                 mock.patch.object(check, "command_evidence", return_value={}),
                 mock.patch.object(check, "audit_shared_commands"),
                 mock.patch.object(check, "audit_mutation_runs"),
                 mock.patch.object(check, "native_stage", return_value="native.log"),
                 mock.patch.object(check, "benchmark_stage", return_value="benchmark.log"),
                 mock.patch.object(check, "publish_manifest")]
        with mock.patch.dict(os.environ, {check.check_modes.ENV: ""}):
            self.assertEqual(self.enter(self.cache("configured"), stubs, controls=False), 0)
        self.assertEqual([stage for stage, _ in self.seen], ["shared-commands", "input_refusal"])



if __name__ == "__main__":
    unittest.main()
