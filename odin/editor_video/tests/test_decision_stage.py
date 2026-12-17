"""Check that the partial runner rejects failed or incomplete consumer runs."""
import importlib.util
import json
from pathlib import Path
from types import SimpleNamespace
import unittest
from unittest.mock import patch

CHECK = Path(__file__).resolve().parents[1] / "check.py"
spec = importlib.util.spec_from_file_location("editor_video_check", CHECK)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class DecisionStageTest(unittest.TestCase):
    def test_decision_regressions_require_tracked_complete_run(self):
        good = "Memory tracking is enabled.\nFinished 11 tests in 1ms. All tests were successful.\n"
        for code, output in ((1, good), (0, ""), (0, good + good),
                             (0, good.replace("11 tests", "10 tests")),
                             (0, good.replace("Memory tracking is enabled.", "")),
                             (0, good.replace("All tests were successful.", ""))):
            with self.subTest(code=code, output=output), patch.object(
                check.subprocess, "run", return_value=SimpleNamespace(returncode=code, stdout=output)
            ):
                self.assertFalse(check.decision_regressions())
        with patch.object(check.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=good)) as run:
            self.assertTrue(check.decision_regressions())
            self.assertIn("odin/editor_video/decisions", run.call_args.args[0])
            self.assertIn("-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", run.call_args.args[0])
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.decision_regressions())

    def test_host_regressions_require_complete_tracked_success(self):
        good = "Memory tracking is enabled.\nFinished 12 tests in 1ms. All tests were successful.\n"
        for code, output in ((1, good), (0, ""), (0, good + good),
                             (0, good.replace("12 tests", "11 tests")),
                             (0, good.replace("Memory tracking is enabled.", "")),
                             (0, good.replace("All tests were successful.", ""))):
            with self.subTest(code=code, output=output), patch.object(
                check.subprocess, "run", return_value=SimpleNamespace(returncode=code, stdout=output)
            ):
                self.assertFalse(check.host_regressions())
        with patch.object(check.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=good)) as run:
            self.assertTrue(check.host_regressions())
            self.assertIn("-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", run.call_args.args[0])
            self.assertIn("editor_video.failed_bridge_cleanup_remains_scheduled", run.call_args.args[0][-1])
            self.assertIn("editor_video.preloaded_poster_batches_respect_clip_and_content", run.call_args.args[0][-1])
            self.assertIn("editor_video.retry_damage_waits_for_publishable_service", run.call_args.args[0][-1])
            self.assertIn("editor_video.replacement_reconcile_waits_for_publishable_service", run.call_args.args[0][-1])
            self.assertIn("editor_video.replacement_capture_revokes_prior_placement", run.call_args.args[0][-1])
            self.assertIn("editor_video.uncertain_region_requires_terminal_evidence", run.call_args.args[0][-1])
            self.assertIn("editor_video.native_region_retains_negative_destination_and_excludes_controls", run.call_args.args[0][-1])
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.host_regressions())

    def test_editor_regressions_require_complete_tracked_success(self):
        good = "Memory tracking is enabled.\nFinished 5 tests in 1ms. All tests were successful.\n"
        for code, output in ((1, good), (0, ""), (0, good + good),
                             (0, good.replace("5 tests", "4 tests")),
                             (0, good.replace("Memory tracking is enabled.", "")),
                             (0, good.replace("All tests were successful.", ""))):
            with self.subTest(code=code, output=output), patch.object(
                check.subprocess, "run", return_value=SimpleNamespace(returncode=code, stdout=output)
            ):
                self.assertFalse(check.editor_regressions())
        with patch.object(check.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=good)) as run:
            self.assertTrue(check.editor_regressions())
            self.assertIn("-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", run.call_args.args[0])
            self.assertIn("rich_editor.media_observer_is_guarded_and_tracks_layout", run.call_args.args[0][-1])
            self.assertIn("rich_editor.display_wake_respects_viewport_and_capacity", run.call_args.args[0][-1])
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.editor_regressions())

    def test_unchanged_regressions_require_output_and_success(self):
        for code, output in ((1, "failed"), (0, ""), (0, "   "),
                             (0, "DVTFilePathFSEvents: Failed"),
                             (0, "DVTDeveloperPaths: Failed"),
                             (0, "gputest.init: Unavailable")):
            with self.subTest(code=code, output=output), patch.object(
                check.subprocess, "run", return_value=SimpleNamespace(returncode=code, stdout=output)
            ):
                self.assertFalse(check.unchanged_regressions())
        with patch.object(check.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout="completed")) as run:
            self.assertTrue(check.unchanged_regressions())
            self.assertEqual(run.call_args.args[0], ["mise", "run", "verify:video-region", ":::", "test:rich-editor"])
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.unchanged_regressions())

    def test_partial_replay_controls_require_complete_unskipped_run(self):
        good = "Ran 3 tests in 0.1s\n\nOK\n"
        for code, output in ((1, good), (0, ""), (0, good + good),
                             (0, "Ran 3 tests in 0.1s\n\nOK (skipped=1)\n")):
            with self.subTest(code=code, output=output), patch.object(
                check.subprocess, "run", return_value=SimpleNamespace(returncode=code, stdout=output)
            ):
                self.assertFalse(check.partial_replay_controls())
        with patch.object(check.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=good)):
            self.assertTrue(check.partial_replay_controls())
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.partial_replay_controls())

    def test_dependency_closure_rejects_failure_and_missing_sources(self):
        good = "odin/editor_video/decisions\nodin/editor_video/replay\n"
        for code, output in ((1, good), (0, ""), (0, good + good)):
            with self.subTest(code=code, output=output), patch.object(
                check.subprocess, "run", return_value=SimpleNamespace(returncode=code, stdout=output)
            ):
                self.assertFalse(check.dependency_closure())
        with patch.object(check.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=good)) as run:
            self.assertTrue(check.dependency_closure())
            args = run.call_args.args[0]
            self.assertIn("--forbid-tests-under", args)
            self.assertIn("odin/video_source", args)
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.dependency_closure())

    def test_build_modes_reject_incomplete_or_failed_consumers(self):
        def output(count, success):
            return f"Memory tracking is enabled.\nFinished {count} in 1ms. {success}\n"
        decision = output("13 tests", "All tests were successful.")
        placement = output("1 test", "The test was successful.")
        good = [SimpleNamespace(returncode=0, stdout=s) for s in
                (decision, placement, decision, placement)]
        with patch.object(check.subprocess, "run", side_effect=good) as run:
            self.assertTrue(check.consumer_build_modes())
            self.assertEqual([call.args[0][-1] for call in run.call_args_list],
                             ["-o:none", "-o:none", "-o:speed", "-o:speed"])
        for bad in (SimpleNamespace(returncode=1, stdout=decision),
                    SimpleNamespace(returncode=0, stdout=decision.replace("Memory tracking is enabled.", "")),
                    SimpleNamespace(returncode=0, stdout=decision + decision),
                    SimpleNamespace(returncode=0, stdout=decision.replace("All tests were successful.", ""))):
            with self.subTest(bad=bad), patch.object(check.subprocess, "run", return_value=bad):
                self.assertFalse(check.consumer_build_modes())
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.consumer_build_modes())

    def test_proof_audit_requires_build_and_single_complete_result(self):
        marker = "editor video: 11 required theorems, receipt counterexample and restored audit passed"
        ok = SimpleNamespace(returncode=0, stdout="")
        for results in ([SimpleNamespace(returncode=1, stdout="")],
                        [ok, SimpleNamespace(returncode=1, stdout=marker)],
                        [ok, SimpleNamespace(returncode=0, stdout="")],
                        [ok, SimpleNamespace(returncode=0, stdout=marker + marker)]):
            with self.subTest(results=results), patch.object(check.subprocess, "run", side_effect=results):
                self.assertFalse(check.proof_audit())
        with patch.object(check.subprocess, "run", side_effect=[ok, SimpleNamespace(returncode=0, stdout=marker)]):
            self.assertTrue(check.proof_audit())
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.proof_audit())

    def test_requires_both_counts_and_successful_exit(self):
        output = "Memory tracking is enabled.\nFinished 13 tests in 1ms. All tests were successful.\n"
        good = SimpleNamespace(returncode=0, stdout=output)
        good_placement = SimpleNamespace(returncode=0, stdout="Memory tracking is enabled.\nFinished 1 test in 1ms. The test was successful.\n")
        for results in ([SimpleNamespace(returncode=1, stdout=good.stdout)],
                        [SimpleNamespace(returncode=0, stdout="no tests")],
                        [SimpleNamespace(returncode=0, stdout=output + output)],
                        [SimpleNamespace(returncode=0, stdout=output.replace("Memory tracking is enabled.", ""))],
                        [SimpleNamespace(returncode=0, stdout=output.replace("All tests were successful.", ""))],
                        [good, SimpleNamespace(returncode=1, stdout=good_placement.stdout)],
                        [good, SimpleNamespace(returncode=0, stdout="no tests")]):
            with self.subTest(results=results), patch.object(check.subprocess, "run", side_effect=results):
                self.assertFalse(check.deterministic_decisions())
        with patch.object(check.subprocess, "run", side_effect=[good, good_placement]) as run:
            self.assertTrue(check.deterministic_decisions())
            for call in run.call_args_list:
                self.assertIn("-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", call.args[0])

    def test_command_start_failure_is_rejected(self):
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.deterministic_decisions())

    def test_quint_rejects_command_failure_and_missing_traces(self):
        good = SimpleNamespace(returncode=0, stdout="")
        failed = SimpleNamespace(returncode=1, stdout="failed")
        with patch.object(check.subprocess, "run", return_value=failed):
            self.assertFalse(check.partial_quint_replay())
        with patch.object(check.subprocess, "run", return_value=good):
            self.assertFalse(check.partial_quint_replay())
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.partial_quint_replay())

    def test_directed_replay_requires_exact_trace_and_production_success(self):
        rows = [
            ("init", "free", False, False), ("admit", "starting", False, True),
            ("setup_ok", "live", False, True), ("unavailable", "failed", False, True),
            ("retry", "failed", True, False), ("retry", "draining", False, True),
            ("drained", "draining", True, False), ("drained", "free", False, True),
        ]
        def exercise(change=None, replay_code=0, quint_output="ok failureRetry passed 1 test(s)\n1 passing\n"):
            def run(command, **kwargs):
                if "quint" in command:
                    pattern = command[command.index("--out-itf") + 1]
                    path = Path(pattern.replace("{test}", "failureRetry").replace("{seq}", "0"))
                    states = [dict(zip(("op", "state", "debt", "accepted"), row)) for row in rows]
                    if change:
                        change(states)
                    path.write_text(json.dumps({"states": states}))
                    return SimpleNamespace(returncode=0, stdout=quint_output)
                if "build" in command:
                    return SimpleNamespace(returncode=0, stdout="")
                return SimpleNamespace(returncode=replay_code, stdout="Replayed 1 traces (editor_video_partial_lifecycle) leaks=0 bad_frees=0\n")
            with patch.object(check.subprocess, "run", side_effect=run):
                return check.directed_quint_replay()
        self.assertTrue(exercise())
        self.assertFalse(exercise(lambda rows: rows[4].update(accepted=True)))
        self.assertFalse(exercise(lambda rows: rows.pop()))
        self.assertFalse(exercise(replay_code=1))
        self.assertFalse(exercise(quint_output="1 passing\n"))
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.directed_quint_replay())

    def test_vectors_require_both_modes_and_success(self):
        summary = "{'seek': 48, 'publish': 16, 'axis': 900} matched"
        both = f"none {summary}\nspeed {summary}\n"
        for result in (SimpleNamespace(returncode=1, stdout=both),
                       SimpleNamespace(returncode=0, stdout=f"none {summary}\n"),
                       SimpleNamespace(returncode=0, stdout=both + f"speed {summary}\n")):
            with self.subTest(result=result), patch.object(check.subprocess, "run", return_value=result):
                self.assertFalse(check.proof_vectors())
        with patch.object(check.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=both)):
            self.assertTrue(check.proof_vectors())
        with patch.object(check.subprocess, "run", side_effect=OSError("missing")):
            self.assertFalse(check.proof_vectors())
