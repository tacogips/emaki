"""Scratch ownership and log/console contract of the reading-media Gate.

Run as its own process rooted at this directory so `check` is the media gate.
Allocates real private runs through owned_scratch.make_run and injects failure
at the temporary directory creation of Gate.__init__.
"""
import contextlib
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import check

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

REAL_MKDIR = Path.mkdir
REAL_CLEANUP = check.Gate.cleanup
REAL_MAKE_RUN = check.owned_scratch.make_run
REAL_EVIDENCE = check.Gate._fresh_evidence


class Probe:
    """Records the real run, evidence and cleanup calls of one construction."""

    def __init__(self, test, mkdir_error=None, cleanup_effect=None):
        # Isolate evidence from any READING_MEDIA_EVIDENCE the caller holds: a
        # fresh, empty directory inside the test's cleaned-up sentinel root.
        evidence = Path(test.sentinel).parent / f"evidence-{id(self)}"
        env = mock.patch.dict(os.environ, {"READING_MEDIA_EVIDENCE": str(evidence)})
        env.start()
        test.addCleanup(env.stop)
        self.runs, self.evidence, self.cleanups = [], [], []
        self.stderr = io.StringIO()
        probe = self

        def make_run(repo):
            run = REAL_MAKE_RUN(repo)
            probe.runs.append(run)
            return run

        def fresh(gate):
            ev = REAL_EVIDENCE(gate)
            probe.evidence.append(ev)
            return ev

        def mkdir(path, *a, **k):
            if mkdir_error is not None and path.name == "tmp" and probe.runs and path.parent == probe.runs[0]:
                raise mkdir_error
            return REAL_MKDIR(path, *a, **k)

        def cleanup(gate):
            probe.cleanups.append(gate.scratch)
            result = REAL_CLEANUP(gate)  # real removal happens first
            if cleanup_effect is not None:
                return cleanup_effect()
            return result

        for target, repl in ((check.owned_scratch, ("make_run", make_run)),
                             (check.Gate, ("_fresh_evidence", fresh)),
                             (Path, ("mkdir", mkdir)),
                             (check.Gate, ("cleanup", cleanup))):
            p = mock.patch.object(target, repl[0], repl[1])
            p.start()
            test.addCleanup(p.stop)

    def construct(self):
        with contextlib.redirect_stderr(self.stderr):
            return check.Gate()


class Ownership(unittest.TestCase):
    def setUp(self):
        home = Path(check.subprocess.check_output(
            [str(raven_home.raven()), "home"], text=True).strip()).resolve(strict=True)
        outside = tempfile.TemporaryDirectory(prefix="ownership-sentinel.", dir=home)
        self.addCleanup(outside.cleanup)
        self.sentinel = Path(outside.name) / "sentinel"
        self.sentinel.write_text("keep")

    def assert_released_once(self, probe):
        self.assertEqual(len(probe.runs), 1)
        self.assertEqual(probe.cleanups, probe.runs)
        self.assertFalse(probe.runs[0].exists(), "private run leaked")
        self.assertEqual(self.sentinel.read_text(), "keep")
        for ev in probe.evidence:
            self.assertFalse((ev / "manifest.json").exists())

    def test_setup_failure_releases_once_and_keeps_original_error(self):
        err = OSError("injected tmp failure")
        probe = Probe(self, mkdir_error=err)
        with self.assertRaises(OSError) as ctx:
            probe.construct()
        self.assertIs(ctx.exception, err)
        self.assert_released_once(probe)
        self.assertEqual(probe.stderr.getvalue(), "")

    def test_interrupt_is_not_swallowed(self):
        err = KeyboardInterrupt()
        probe = Probe(self, mkdir_error=err)
        with self.assertRaises(KeyboardInterrupt) as ctx:
            probe.construct()
        self.assertIs(ctx.exception, err)
        self.assert_released_once(probe)

    def test_termination_exit_status_is_preserved(self):
        probe = Probe(self, mkdir_error=SystemExit(143))
        with self.assertRaises(SystemExit) as ctx:
            probe.construct()
        self.assertEqual(ctx.exception.code, 143)
        self.assert_released_once(probe)

    def test_returned_cleanup_diagnostic_is_reported_not_primary(self):
        err = OSError("injected tmp failure")
        probe = Probe(self, mkdir_error=err, cleanup_effect=lambda: "diagnostic-xyz")
        with self.assertRaises(OSError) as ctx:
            probe.construct()
        self.assertIs(ctx.exception, err)
        self.assert_released_once(probe)
        self.assertIn("diagnostic-xyz", probe.stderr.getvalue())

    def test_raised_cleanup_error_is_reported_not_primary(self):
        err = OSError("injected tmp failure")

        def boom():
            raise RuntimeError("secondary-boom")

        probe = Probe(self, mkdir_error=err, cleanup_effect=boom)
        with self.assertRaises(OSError) as ctx:
            probe.construct()
        self.assertIs(ctx.exception, err)
        self.assert_released_once(probe)
        self.assertIn("secondary-boom", probe.stderr.getvalue())

    def test_normal_construction_and_teardown_remove_one_run(self):
        probe = Probe(self)
        gate = probe.construct()
        run = gate.scratch
        self.assertTrue(run.is_dir())
        self.assertEqual(probe.cleanups, [])  # ownership passed to the caller
        self.assertIsNone(gate.cleanup())
        self.assert_released_once(probe)
        self.assertFalse((gate.evidence / "manifest.json").exists())

    def test_stage_log_has_full_detail_and_console_only_reference(self):
        probe = Probe(self)
        gate = probe.construct()
        self.addCleanup(gate.cleanup)
        arg = str(Path(gate.scratch) / "distinct-absolute-argument")
        argv = [sys.executable, "-c", "import sys; print('OUT-' + 'MARK', sys.argv[1])", arg]
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code, text = gate.run_step("lean", argv, timeout=30)
        self.assertEqual(code, 0)
        self.assertEqual(out.getvalue(), "ok     lean: exit=0 log=lean.log\n")
        self.assertNotIn(arg, out.getvalue())
        self.assertNotIn(str(gate.scratch), out.getvalue())
        log = (gate.evidence / "lean.log").read_text()
        self.assertIn("$ " + " ".join(argv), log)
        self.assertIn("OUT-MARK " + arg, log)
        self.assertIn("exit status: 0", log)


if __name__ == "__main__":
    unittest.main()
