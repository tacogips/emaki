"""Regression checks for evidence bookkeeping; no compiler or cache claims."""
import contextlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("cache_check", ROOT / "odin/markup_cache/check.py")
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class EvidenceTest(unittest.TestCase):
    def test_later_stage_cannot_close_interrupted_section(self):
        with tempfile.TemporaryDirectory(prefix="evidence-boundary-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            log.write_text(
                "=== stage first ===\n$ true\nexit 0\n"
                "expected 0; duration 0.0s [end of command]\n"
                "=== stage second ===\n"
                "=== stage first: PASSED ===\n"
            )
            with patch.object(gate, "LOG", log), \
                    patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                self.assertFalse(gate.write_evidence())
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"))

    def test_runner_summary_must_be_complete_and_unambiguous(self):
        good = "Finished 2 tests in 1.461ms. All tests were successful.\n"
        self.assertEqual(gate.finished(good, "runner", 2), 2)
        self.assertEqual(gate.finished("Finished 1 test in 2ms. The test was successful.\n", "runner", 1), 1)
        for output in (
            "Finished 2 tests in 1ms.\nAll tests were successful.\n",
            "Finished 2 tests in 1ms. The test was successful.\n",
            "Finished 1 tests in 1ms. All tests were successful.\n",
            "Finished 0 tests in 1ms. All tests were successful.\n",
            good + good,
            good + "1 test failed\n",
            good + "skipped 1 test\n",
        ):
            with self.subTest(output=output), self.assertRaises(gate.Gate):
                gate.finished(output, "runner", None)

    def test_mutation_targets_exist_exactly_once(self):
        for name, path, old, _new, _detector in gate.MUTANTS:
            with self.subTest(control=name):
                self.assertEqual((ROOT / path).read_text().count(old), 1)

    def test_replay_mutation_targets_exist_exactly_once(self):
        for name, path, old, _new, _trace, _field in gate.REPLAY_MUTANTS:
            with self.subTest(control=name):
                self.assertEqual((ROOT / path).read_text().count(old), 1)
        self.assertEqual({t for *_x, t, _f in gate.REPLAY_MUTANTS} <= set(gate.DIRECTED), True)
        for required in ("cache.qnt", "tests/replay/replay_test.odin"):
            self.assertTrue((ROOT / "odin/markup_cache" / required).is_file(), required)

    def test_clean_detection_requires_isolated_clean_failure(self):
        # Regression for the reader-pin mutant in the last workflow log: the
        # runner aborted on a production assertion ([FATAL] in unpin, signal
        # 6) instead of reporting the detector, so detection must be refused.
        clean = ("Finished 1 test in 2.0ms. The test failed.\n"
                 " - markup_cache.probe_hit_reserves_and_releases_reader_pin "
                 "\texpected e.refs to be 2, got 1\n")
        self.assertTrue(gate.clean_detection(clean, 1, "probe_hit_reserves_and_releases_reader_pin"))
        crashed = ("[FATAL] --- [index.odin:141:unpin()] runtime assertion: st.pins > 0\n"
                   + clean)
        self.assertFalse(gate.clean_detection(crashed, 1, "probe_hit_reserves_and_releases_reader_pin"))
        self.assertFalse(gate.clean_detection(clean, -6, "probe_hit_reserves_and_releases_reader_pin"))
        self.assertFalse(gate.clean_detection(clean, 0, "probe_hit_reserves_and_releases_reader_pin"))
        full_suite = ("Finished 62 tests in 20.0ms. 8 tests failed.\n"
                      " - markup_cache.probe_hit_reserves_and_releases_reader_pin "
                      "\texpected e.refs to be 2, got 1\n")
        self.assertFalse(gate.clean_detection(full_suite, 1, "probe_hit_reserves_and_releases_reader_pin"))
        self.assertFalse(gate.clean_detection(clean, 1, "some_other_test"))
        self.assertFalse(gate.clean_detection("no summary here\n", 1, "probe_hit_reserves_and_releases_reader_pin"))

    @staticmethod
    @contextlib.contextmanager
    def synthetic_unflagged_env(evidence):
        """Local environment for a synthetic unflagged gate run: the recursion
        guard is absent and the evidence variable names `evidence`. Every
        ambient value of both variables is restored on exit, even on failure."""
        names = (gate.EVIDENCE_VAR, gate.OUTER_GUARD)
        saved = {name: os.environ.get(name) for name in names}
        try:
            os.environ.pop(gate.OUTER_GUARD, None)
            os.environ[gate.EVIDENCE_VAR] = str(evidence)
            yield
        finally:
            for name, value in saved.items():
                if value is None:
                    os.environ.pop(name, None)
                else:
                    os.environ[name] = value

    def check_incomplete_evidence_rejected(self):
        with tempfile.TemporaryDirectory(prefix="evidence-exit-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            log.write_text("")
            with patch.object(gate, "LOG", log), patch.object(gate, "RESULTS", {}), \
                    patch.object(gate, "RUN_DIR", None), \
                    patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "STAGES", [("first", lambda: None)]), \
                    patch.object(gate, "setup_scratch"), \
                    patch.object(gate, "write_manifest", return_value={}) as manifest, \
                    self.synthetic_unflagged_env(dest):
                with self.assertRaises(SystemExit) as result:
                    gate.main()
                self.assertEqual(result.exception.code, 1)
                self.assertEqual(manifest.call_args.args, ("FAILED",))
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"))

    def test_main_rejects_passing_stage_with_incomplete_evidence(self):
        self.check_incomplete_evidence_rejected()

    def test_incomplete_evidence_path_is_independent_of_ambient_environment(self):
        names = (gate.EVIDENCE_VAR, gate.OUTER_GUARD)
        ambients = (
            {},
            {gate.OUTER_GUARD: "1"},
            {gate.EVIDENCE_VAR: "/contaminated-evidence-do-not-create"},
            {gate.OUTER_GUARD: "1", gate.EVIDENCE_VAR: "/contaminated-evidence-do-not-create"},
        )
        for ambient in ambients:
            with self.subTest(ambient=sorted(ambient)):
                original = dict(os.environ)
                try:
                    for name in names:
                        os.environ.pop(name, None)
                    os.environ.update(ambient)
                    before = {name: os.environ.get(name) for name in names}
                    self.check_incomplete_evidence_rejected()
                    self.assertEqual({name: os.environ.get(name) for name in names}, before)
                    # The helper restores on assertion failure too.
                    with self.assertRaises(RuntimeError):
                        with self.synthetic_unflagged_env("/unused"):
                            self.assertNotIn(gate.OUTER_GUARD, os.environ)
                            raise RuntimeError("simulated assertion failure")
                    self.assertEqual({name: os.environ.get(name) for name in names}, before)
                finally:
                    os.environ.clear()
                    os.environ.update(original)

    def test_expected_failure_requires_nonzero_normal_exit(self):
        with tempfile.TemporaryDirectory(prefix="command-test-", dir=raven_home.output_dir()) as tmp:
            log = Path(tmp) / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate.subprocess, "run") as runner:
                runner.return_value = subprocess.CompletedProcess(["mutant"], 0, "")
                with self.assertRaises(gate.Gate):
                    gate.run("mutant", expect=None)
                runner.return_value = subprocess.CompletedProcess(["mutant"], -9, "")
                with self.assertRaises(gate.Gate):
                    gate.run("mutant", expect=None)
                runner.return_value = subprocess.CompletedProcess(["mutant"], 1, "detected")
                self.assertEqual(gate.run("mutant", expect=None).returncode, 1)
                self.assertEqual([c["status"] for c in gate.COMMANDS], [1])

    def test_sections_and_stale_completion(self):
        with tempfile.TemporaryDirectory(prefix="evidence-test-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            log.write_text("=== stage first ===\n$ true\nexit 0\nexpected 0; duration 0.0s [end of command]\n=== stage first: PASSED ===\n")
            groups = {"one": ("first",), "two": ("second",)}
            with patch.object(gate, "LOG", log), patch.object(gate, "EVIDENCE_GROUPS", groups), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                (dest / "complete.json").write_text("stale")
                gate.write_evidence()
                self.assertTrue((dest / "one.log").read_text().endswith("PASS one\n"))
                self.assertTrue((dest / "two.log").read_text().endswith("INCOMPLETE two\n"))
                self.assertFalse((dest / "complete.json").exists())
                gate.RESULTS["second"] = "PASSED"
                gate.write_evidence()
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "two.log").read_text().endswith("INCOMPLETE two\n"))
                with log.open("a") as f:
                    f.write("=== stage second ===\n$ true\nexit 0\nexpected 0; duration 0.0s [end of command]\n=== stage second: PASSED ===\n")
                gate.write_evidence()
                self.assertEqual(json.loads((dest / "complete.json").read_text()), {"passed": True, "skipped": []})
                self.assertTrue((dest / "two.log").read_text().endswith("PASS two\n"))
                log.write_text("=== stage first ===\n$ false\nexit 1\nexpected 0; duration 0.0s [end of command]\n=== stage first: FAILED ===\n"
                               "=== stage second ===\n$ true\nexit 0\nexpected 0; duration 0.0s [end of command]\n=== stage second: PASSED ===\n")
                gate.write_evidence()
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"))

    def test_pass_marker_without_successful_command_is_incomplete(self):
        with tempfile.TemporaryDirectory(prefix="evidence-empty-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                for body in ("", "$ mutant\nexit 1\n", "exit 0\n", "$ command\n",
                             "$ good\nexit 0\n$ interrupted\npartial output\n",
                             "$ good\nexit 0\n$ timeout\nexit timeout after 3s\n"):
                    log.write_text("=== stage first ===\n" + body + "=== stage first: PASSED ===\n")
                    (dest / "complete.json").write_text("stale")
                    gate.write_evidence()
                    self.assertFalse((dest / "complete.json").exists(), body)
                    self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"), body)

    def test_evidence_rejects_wrong_expected_status_and_signals(self):
        with tempfile.TemporaryDirectory(prefix="evidence-status-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                good = "$ good\nexit 0\nexpected 0; duration 0.0s [end of command]\n"
                for bad in ("exit 1\nexpected 0", "exit 0\nexpected nonzero", "exit -9\nexpected nonzero"):
                    log.write_text("=== stage first ===\n" + good + "$ bad\n" + bad +
                                   "; duration 0.0s [end of command]\n=== stage first: PASSED ===\n")
                    self.assertFalse(gate.write_evidence(), bad)
                    self.assertFalse((dest / "complete.json").exists())

    def test_status_must_precede_command_end(self):
        with tempfile.TemporaryDirectory(prefix="evidence-order-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            log.write_text("=== stage first ===\n$ command\n"
                           "expected 0; duration 0.0s [end of command]\nexit 0\n"
                           "=== stage first: PASSED ===\n")
            with patch.object(gate, "LOG", log), patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                self.assertFalse(gate.write_evidence())
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"))

    def test_nested_transcript_is_output_not_gate_commands(self):
        with tempfile.TemporaryDirectory(prefix="evidence-nested-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.object(gate.subprocess, "run") as runner, \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                runner.return_value = subprocess.CompletedProcess(
                    ["outer"], 0, "$ inner\nexit 1\nexpected 0; duration 1s [end of command]\n")
                gate.log("=== stage first ===")
                gate.run("outer")
                gate.log("=== stage first: PASSED ===")
                self.assertTrue(gate.write_evidence())
                section = (dest / "one.log").read_text()
                self.assertIn("| $ inner\n| exit 1\n| expected 0;", section)
                self.assertEqual(json.loads((dest / "complete.json").read_text()),
                                 {"passed": True, "skipped": []})

    def test_expected_failure_alongside_clean_baseline_is_complete(self):
        with tempfile.TemporaryDirectory(prefix="evidence-control-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            log.write_text("=== stage first ===\n"
                           "$ baseline\nexit 0\nexpected 0; duration 0.0s [end of command]\n"
                           "$ mutant\nexit 1\nexpected nonzero; duration 0.0s [end of command]\n"
                           "=== stage first: PASSED ===\n")
            with patch.object(gate, "LOG", log), patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                self.assertTrue(gate.write_evidence())
                self.assertTrue((dest / "one.log").read_text().endswith("PASS one\n"))
                self.assertEqual(json.loads((dest / "complete.json").read_text()),
                                 {"passed": True, "skipped": []})

    def test_nested_stage_markers_cannot_close_gate_section(self):
        with tempfile.TemporaryDirectory(prefix="evidence-stage-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.object(gate.subprocess, "run") as runner, \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                runner.return_value = subprocess.CompletedProcess(
                    ["outer"], 0, "=== stage first: FAILED ===\n=== stage other ===\n")
                gate.log("=== stage first ===")
                gate.run("outer")
                gate.log("=== stage first: PASSED ===")
                self.assertTrue(gate.write_evidence())
                section = (dest / "one.log").read_text()
                self.assertIn("| === stage first: FAILED ===\n", section)
                self.assertIn("| === stage other ===\n", section)
                self.assertTrue(section.endswith("PASS one\n"))

    def test_nested_success_marker_cannot_complete_unfinished_stage(self):
        with tempfile.TemporaryDirectory(prefix="evidence-stage-open-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.object(gate.subprocess, "run") as runner, \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                runner.return_value = subprocess.CompletedProcess(
                    ["outer"], 0, "=== stage first: PASSED ===\n")
                gate.log("=== stage first ===")
                gate.run("outer")
                self.assertFalse(gate.write_evidence())
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"))
                gate.log("=== stage first: PASSED ===")
                self.assertTrue(gate.write_evidence())
                self.assertIn("| === stage first: PASSED ===\n", (dest / "one.log").read_text())

    def test_duplicate_stage_sections_are_incomplete(self):
        with tempfile.TemporaryDirectory(prefix="evidence-duplicate-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            log = dest / "commands.log"
            section = ("=== stage first ===\n$ good\nexit 0\n"
                       "expected 0; duration 0.0s [end of command]\n"
                       "=== stage first: PASSED ===\n")
            log.write_text(section + section)
            with patch.object(gate, "LOG", log), patch.object(gate, "EVIDENCE_GROUPS", {"one": ("first",)}), \
                    patch.object(gate, "RESULTS", {"first": "PASSED"}), \
                    patch.dict(os.environ, {"EMAKI_CACHE_EVIDENCE": str(dest)}):
                self.assertFalse(gate.write_evidence())
                self.assertFalse((dest / "complete.json").exists())
                self.assertTrue((dest / "one.log").read_text().endswith("INCOMPLETE one\n"))

    def test_interrupted_and_unstarted_commands_are_recorded(self):
        with tempfile.TemporaryDirectory(prefix="command-errors-", dir=raven_home.output_dir()) as tmp:
            log = Path(tmp) / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate.subprocess, "run") as runner:
                runner.side_effect = subprocess.TimeoutExpired(["slow"], 3, output=b"partial output")
                with self.assertRaises(gate.Gate):
                    gate.run("slow", timeout=3)
                runner.side_effect = OSError("cannot start")
                with self.assertRaises(gate.Gate):
                    gate.run("missing")
                text = log.read_text()
                self.assertIn("partial output\nexit timeout after 3s\n", text)
                self.assertIn("exit not started: cannot start\n", text)
                self.assertEqual(gate.COMMANDS, [])


class PackageOnlyTest(unittest.TestCase):
    """The partial gate is distinct from the exhaustive workflow gate."""

    def run_main(self, argv, stages, env, groups=None):
        """Runs main() against a private out directory and returns (exit code, log text, out, calls)."""
        calls = []
        with tempfile.TemporaryDirectory(prefix="package-only-", dir=raven_home.output_dir()) as tmp:
            out = Path(tmp) / "out"
            out.mkdir()
            log = out / "commands.log"
            log.write_text("")
            wrapped = [(name, (lambda n=name, f=fn, **_: (calls.append(n), f())[1])) for name, fn in stages]
            clean = {k: v for k, v in os.environ.items() if k not in (gate.EVIDENCE_VAR, gate.OUTER_GUARD, gate.check_modes.ENV, gate.check_modes.CONTROLS_ENV)}
            with patch.object(gate, "OUT", out), patch.object(gate, "LOG", log), \
                    patch.object(gate, "RESULTS", {}), patch.object(gate, "FAILURES", {}), \
                    patch.object(gate, "COMMANDS", []), patch.object(gate, "RUN_DIR", None), \
                    patch.object(gate, "STAGES", wrapped), \
                    patch.object(gate, "EVIDENCE_GROUPS", groups or {"one": ("first",)}), \
                    patch.object(gate, "setup_scratch"), \
                    patch.object(gate, "write_evidence", wraps=gate.write_evidence) as evidence, \
                    patch.dict(os.environ, {**clean, **env}, clear=True):
                code = None
                try:
                    gate.main(argv)
                except SystemExit as e:
                    code = e.code
                manifest = out / "manifest.json"
                return (code, log.read_text(), json.loads(manifest.read_text()) if manifest.exists() else None,
                        calls, evidence.call_count)

    def test_argument_parsing_is_exact(self):
        self.assertFalse(gate.parse_args([]))
        self.assertTrue(gate.parse_args(["--package-only"]))
        for bad in (["--package"], ["--package-only", "x"], ["x"], ["--package-only", "--package-only"]):
            with self.subTest(argv=bad), self.assertRaises(SystemExit) as caught:
                gate.parse_args(bad)
            self.assertEqual(caught.exception.code, 2)

    def test_real_stage_list_excludes_only_the_repository_run(self):
        names = [name for name, _ in gate.STAGES]
        self.assertEqual(names[-1], "repo_tests")
        self.assertEqual(len(names), len(set(names)))
        self.assertEqual([n for n, _ in gate.selected_stages(False)], names)
        partial = [n for n, _ in gate.selected_stages(True)]
        self.assertEqual(partial, [n for n in names if n != "repo_tests"])
        for required in ("preflight", "structure", "deps", "tests", "consumer", "lean", "oracle",
                         "quint_replay", "tsan", "controls", "markup_gate"):
            self.assertIn(required, partial)
        self.assertEqual(gate.EXCLUDED_BY_PACKAGE_ONLY, ("repo_tests",))

    def test_missing_excluded_stage_is_an_error_not_a_green_run(self):
        with patch.object(gate, "STAGES", [("first", lambda: None)]), self.assertRaises(SystemExit):
            gate.selected_stages(True)

    def test_package_only_refuses_external_evidence_before_running_anything(self):
        for kind in ("directory", "empty"):
            with self.subTest(kind=kind):
                with tempfile.TemporaryDirectory(prefix="package-only-evidence-", dir=raven_home.output_dir()) as tmp:
                    dest = Path(tmp) / "evidence"
                    dest.mkdir()
                    (dest / "complete.json").write_text("previous")
                    value = str(dest) if kind == "directory" else ""
                    code, text, manifest, calls, evidence = self.run_main(
                        ["--package-only"], [("first", lambda: None)], {gate.EVIDENCE_VAR: value})
                    self.assertEqual(code, 2)
                    self.assertIn("REFUSED", text)
                    self.assertEqual(calls, [])
                    self.assertEqual(evidence, 0)
                    self.assertIsNone(manifest)
                    self.assertEqual((dest / "complete.json").read_text(), "previous")
                    self.assertEqual(sorted(p.name for p in dest.iterdir()), ["complete.json"])

    def test_package_only_never_writes_evidence_or_runs_repository_stage(self):
        def forbidden():
            raise AssertionError("repo_tests must not run under --package-only")

        code, text, manifest, calls, evidence = self.run_main(
            ["--package-only"], [("first", lambda: None), ("repo_tests", forbidden)], {})
        self.assertEqual(code, 0)
        self.assertEqual(calls, ["first"])
        self.assertEqual(evidence, 0)
        self.assertEqual(manifest["mode"], "package-only")
        self.assertEqual(manifest["excluded_stages"], ["repo_tests"])
        self.assertEqual(manifest["stages"], {"first": "PASSED"})
        self.assertNotIn("repo_tests", manifest["stages"])
        self.assertIn("PACKAGE CHECKS PASSED", text)
        self.assertNotIn("ALL CHECKS PASSED", text)

    def test_default_records_a_control_as_left_out(self):
        code, _, manifest, calls, _ = self.run_main(
            ["--package-only"],
            [("first", lambda: None), ("controls", lambda: self.fail("controls ran")),
             ("repo_tests", lambda: self.fail("repository stage ran"))], {})
        self.assertEqual(code, 0)
        self.assertEqual(calls, ["first"])
        self.assertEqual(manifest["stages"], {"first": "PASSED", "controls": "LEFT OUT"})

    def test_exhaustive_run_keeps_repository_stage_and_evidence(self):
        with tempfile.TemporaryDirectory(prefix="exhaustive-evidence-", dir=raven_home.output_dir()) as tmp:
            dest = Path(tmp)
            code, text, manifest, calls, evidence = self.run_main(
                [], [("first", lambda: None), ("repo_tests", lambda: None)],
                {gate.EVIDENCE_VAR: str(dest)})
            # The synthetic stages log no commands, so the evidence is incomplete and the run fails.
            self.assertEqual(code, 1)
            self.assertEqual(calls, ["first", "repo_tests"])
            self.assertGreater(evidence, 0)
            self.assertEqual(manifest["mode"], "exhaustive")
            self.assertNotIn("excluded_stages", manifest)
            self.assertFalse((dest / "complete.json").exists())
            self.assertNotIn("ALL CHECKS PASSED", text)
            self.assertNotIn("PACKAGE CHECKS PASSED", text)

    def test_exhaustive_success_line_without_evidence_variable(self):
        code, text, manifest, calls, _ = self.run_main([], [("first", lambda: None)], {})
        self.assertEqual(code, 0)
        self.assertIn("ALL CHECKS PASSED", text)
        self.assertNotIn("PACKAGE CHECKS PASSED", text)

    def test_unflagged_run_inside_the_outer_gate_is_refused(self):
        code, text, manifest, calls, _ = self.run_main([], [("first", lambda: None)], {gate.OUTER_GUARD: "1"})
        self.assertEqual(code, 2)
        self.assertEqual(calls, [])
        self.assertIn("REFUSED", text)
        # The flagged package gate is what the nested repository run may start.
        def forbidden():
            raise AssertionError("repo_tests must not run under --package-only")

        code, text, manifest, calls, _ = self.run_main(
            ["--package-only"], [("first", lambda: None), ("repo_tests", forbidden)], {gate.OUTER_GUARD: "1"})
        self.assertEqual(code, 0)
        self.assertEqual(calls, ["first"])

    def test_repository_child_loses_evidence_variable_and_gets_recursion_guard(self):
        seen = {}

        def fake_run(*args, **kwargs):
            seen["args"] = args
            seen["kwargs"] = kwargs

        with patch.object(gate, "run", fake_run):
            gate.stage_repo_tests()
        self.assertEqual(seen["args"][:3], ("mise", "run", "test"))
        self.assertEqual(seen["kwargs"]["env"], {gate.OUTER_GUARD: "1"})
        self.assertEqual(tuple(seen["kwargs"]["unset"]), (gate.EVIDENCE_VAR,))

    def test_unset_applies_only_to_the_child_environment(self):
        with tempfile.TemporaryDirectory(prefix="unset-test-", dir=raven_home.output_dir()) as tmp:
            log = Path(tmp) / "commands.log"
            base = {"PATH": "p", gate.EVIDENCE_VAR: "/evidence", "KEEP": "1"}
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate, "BASE_ENV", base), patch.object(gate.subprocess, "run") as runner, \
                    patch.dict(os.environ, {gate.EVIDENCE_VAR: "/evidence"}):
                runner.return_value = subprocess.CompletedProcess(["x"], 0, "")
                gate.run("other")
                self.assertEqual(runner.call_args.kwargs["env"][gate.EVIDENCE_VAR], "/evidence")
                gate.run("child", env={gate.OUTER_GUARD: "1"}, unset=(gate.EVIDENCE_VAR,))
                child = runner.call_args.kwargs["env"]
                self.assertNotIn(gate.EVIDENCE_VAR, child)
                self.assertEqual((child["KEEP"], child[gate.OUTER_GUARD]), ("1", "1"))
                self.assertEqual(base[gate.EVIDENCE_VAR], "/evidence")
                self.assertEqual(os.environ[gate.EVIDENCE_VAR], "/evidence")

    def test_failure_tail_names_stage_command_and_cause(self):
        def failing_command():
            error = gate.Gate("unexpected status 3 (expected 0)")
            error.command = "odin test odin/markup_cache -vet"
            raise error

        def failing_assertion():
            gate.LAST["command"] = "lean --version"
            raise gate.Gate("axiom report does not cover exactly the named theorems")

        def not_run():
            raise gate.Unexecuted("the ThreadSanitizer gate is defined for macOS arm64 only")

        code, text, manifest, calls, _ = self.run_main(
            ["--package-only"],
            [("tests", failing_command), ("lean", failing_assertion), ("tsan", not_run), ("controls", lambda: None),
             ("repo_tests", lambda: self.fail("repo_tests must not run under --package-only"))],
            {gate.check_modes.CONTROLS_ENV: "1"})
        self.assertEqual(code, 1)
        self.assertEqual(calls, ["tests", "lean", "tsan", "controls"])
        self.assertEqual(manifest["stages"]["controls"], "PASSED")
        tail = text.rstrip("\n").splitlines()[-14:]
        joined = "\n".join(tail)
        for expected in ("FAILED STAGE tests", "command: odin test odin/markup_cache -vet",
                         "cause: unexpected status 3 (expected 0)",
                         "FAILED STAGE lean", "command: gate assertion (last command: lean --version)",
                         "cause: axiom report does not cover exactly the named theorems",
                         "FAILED STAGE tsan", "cause: the ThreadSanitizer gate is defined for macOS arm64 only"):
            self.assertIn(expected, joined)
        self.assertTrue(tail[-1].startswith("GATE FAILED (3 stage(s) not passed)"))
        self.assertNotIn("PACKAGE CHECKS PASSED", text)

    def test_run_failure_carries_the_exact_command(self):
        with tempfile.TemporaryDirectory(prefix="run-failure-", dir=raven_home.output_dir()) as tmp:
            log = Path(tmp) / "commands.log"
            with patch.object(gate, "LOG", log), patch.object(gate, "COMMANDS", []), \
                    patch.object(gate.subprocess, "run") as runner:
                runner.return_value = subprocess.CompletedProcess(["x"], 4, "boom")
                with self.assertRaises(gate.Gate) as caught:
                    gate.run("odin", "test", "a b")
                self.assertEqual(caught.exception.command, "odin test 'a b'")
                self.assertIn("unexpected status 4", str(caught.exception))

    def test_mise_wiring_runs_the_partial_gate_under_test(self):
        import tomllib
        config = tomllib.loads((ROOT / "mise.toml").read_text())
        tasks = config["tasks"]
        task = tasks["verify:markup-cache"]
        self.assertIn("verify:markup-cache", tasks["test"]["depends"])
        self.assertIn("build:port-raven", task["depends"])
        script = task["run"] if isinstance(task["run"], str) else "\n".join(task["run"])
        self.assertIn("odin/markup_cache/check.py --package-only", script)
        self.assertIn("builds run", script)
        self.assertNotIn(gate.EVIDENCE_VAR, script)
        # The repository run is never part of the package task, and the full gate is not a task dependency.
        self.assertNotIn("mise run test", script)
        for existing in ("verify:markup", "verify:composer", "verify:machine"):
            self.assertIn(existing, tasks["test"]["depends"])


if __name__ == "__main__":
    unittest.main()
