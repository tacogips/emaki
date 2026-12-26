#!/usr/bin/env python3
"""Command-recording regressions of the negative controls' builds and runs.

Run from the checkout root. Every command is replaced: nothing is compiled or executed."""
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path.cwd()
(ROOT / ".raven").mkdir(exist_ok=True)
SCRATCH = tempfile.TemporaryDirectory(prefix="pdf-embed-controls-", dir=ROOT / ".raven")
os.environ["RAVEN_RUN_DIR"] = SCRATCH.name
sys.path.insert(0, str(Path(__file__).resolve().parent))
import check  # noqa: E402

PASSED = "Finished 1 test in 1ms. The test was successful.\n"


class Recorder:
    """Stands in for check.run. A build writes a distinct binary, a run reports a pass."""

    def __init__(self, after=None):
        self.builds, self.runs, self.after = [], [], after

    def __call__(self, *args, expect=0, label=None, timeout=None):
        argv = [str(a) for a in args]
        if argv[0] == "odin":
            out = next(a for a in argv if a.startswith("-out:"))[5:]
            names = [a for a in argv if a.startswith("-define:ODIN_TEST_NAMES=")]
            self.builds.append((argv[1], Path(argv[2]), out, names))
            Path(out).write_text(f"binary {len(self.builds)}\n")
            if argv[1] == "test":  # compiles and runs at once
                self.runs.append((out, names[0].split("=", 1)[1]))
        else:
            selectors = [a[7:] for a in argv[1:] if a.startswith("-tests:")]
            self.runs.append((argv[0], ",".join(selectors)))
        if self.after:
            self.after(self)
        return 0, PASSED


class ControlBuilds(unittest.TestCase):
    def run_controls(self, recorder):
        check.WORK.mkdir(parents=True, exist_ok=True)
        with patch.object(check, "run", recorder), patch.object(check, "judge") as judged, patch("builtins.print"):
            check.mutations()
        return judged

    def test_one_clean_binary_and_one_build_per_mutation(self):
        recorder = Recorder()
        judged = self.run_controls(recorder)
        names = [c.test for c in check.CONTROLS]
        self.assertEqual((len(names), len(set(names))), (12, 12))
        self.assertEqual(len(recorder.builds), 13)
        self.assertEqual({kind for kind, *_ in recorder.builds}, {"build"})
        self.assertFalse(any(defines for *_, defines in recorder.builds), "tests are selected at run time")
        outs = [out for _, _, out, _ in recorder.builds]
        self.assertEqual(len(set(outs)), 13, "no binary path is built twice")
        clean = outs[0]
        self.assertEqual(recorder.builds[0][1].parts[-3], "clean")
        self.assertEqual(len(recorder.runs), 36)
        expected = []
        for index, c in enumerate(check.CONTROLS):
            mutant = outs[index + 1]
            self.assertEqual(recorder.builds[index + 1][1].parts[-3], c.name)
            selector = f"pdf_embed.{c.test}"
            expected += [(clean, selector), (mutant, selector), (clean, selector)]
        self.assertEqual(recorder.runs, expected)
        self.assertEqual(judged.call_count, 12)

    def rejected(self, after):
        with self.assertRaisesRegex(check.Failure, "drifted"):
            self.run_controls(Recorder(after))

    def test_a_changed_clean_binary_is_not_reused(self):
        def tamper(r):
            if len(r.runs) == 1:
                Path(r.builds[0][2]).write_text("replaced\n")
        self.rejected(tamper)

    def test_a_changed_clean_source_is_not_reused(self):
        def tamper(r):
            if len(r.runs) == 1:
                (r.builds[0][1] / "embed.odin").write_text("package pdf_embed\n")
        self.rejected(tamper)


if __name__ == "__main__":
    unittest.main()
