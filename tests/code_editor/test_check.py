#!/usr/bin/env python3
"""Command-recording regressions of the replay controls' builds and runs.

Run from the checkout root. Every command is replaced: nothing is compiled or executed."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check  # noqa: E402

FIELDS = {name: field for name, *_, field in check.MUTATIONS}
ALTERED = {name: (index, field) for name, _, index, _, _, field in check.ALTERED}


class Recorder:
    """Stands in for subprocess.run. A build writes a distinct binary that reports as expected."""

    def __init__(self, tree, after=None):
        self.tree, self.after, self.builds, self.runs = tree, after, [], []

    def __call__(self, argv, **options):
        if argv[0] == "odin":
            out = Path(next(a for a in argv if a.startswith("-out:"))[5:])
            edited = [name for name, file, old, *_ in check.MUTATIONS if old not in (self.tree / file).read_text()]
            out.write_text(f"binary {len(self.builds)}\n")
            self.builds.append((out, edited))
            return subprocess.CompletedProcess(argv, 0)
        binary, trace = Path(argv[0]), Path(argv[1])
        _, edited = next(b for b in self.builds if b[0] == binary)
        stem = trace.name.removesuffix(".itf.json")
        self.runs.append((binary, stem))
        code, error = 0, ""
        if edited:
            code, error = 1, f"mismatch {FIELDS[edited[0]]}\n"
        elif stem == "corrupted":
            code, error = 1, "mismatch note\n"
        elif stem.startswith("altered-"):
            index, field = ALTERED[stem.removeprefix("altered-")]
            code, error = 1, f"mismatch {field}\n at step {index} \n"
        if self.after:
            self.after(self)
        return subprocess.CompletedProcess(argv, code, "", error)


class ReplayControlBuilds(unittest.TestCase):
    def controls(self, after=None):
        with tempfile.TemporaryDirectory(prefix="code-editor-counts.", dir=raven_home.output_dir()) as directory:
            out = Path(directory) / "out"
            traces = Path(directory) / "traces"
            out.mkdir()
            traces.mkdir()
            state = {"lang": 0, "note": False, "undoStack": [{"beforeHead": 0}], "redoStack": [1]}
            for name in check.TRACES:
                (traces / f"{name}.itf.json").write_text(json.dumps({"states": [{"st": state}] * 4}))
            tree = out / "mutation-tree"
            originals = {}
            for _, file, old, *_ in check.MUTATIONS:
                originals[file] = originals.get(file, "") + old + "\n"

            def copytree(source, target, **kw):
                for file, text in originals.items():
                    if Path(file).is_relative_to(source):
                        (tree / file).parent.mkdir(parents=True, exist_ok=True)
                        (tree / file).write_text(text)

            recorder = Recorder(tree, after)
            with patch.object(check.subprocess, "run", recorder), patch.object(check.shutil, "copytree", copytree), \
                    patch("builtins.print"):
                check.run_controls(out, traces)
            restored = {file: (tree / file).read_text() for file in originals}
            self.assertEqual(restored, originals)
            return recorder

    def test_one_clean_runner_and_one_build_per_source_edit(self):
        recorder = self.controls()
        self.assertEqual(len(recorder.builds), 5)
        self.assertEqual(len({out for out, _ in recorder.builds}), 5, "no binary path is built twice")
        self.assertEqual([edited for _, edited in recorder.builds], [[], *([m[0]] for m in check.MUTATIONS)])
        clean, mutants = recorder.builds[0][0], [out for out, _ in recorder.builds[1:]]
        expected = [(clean, name) for name in check.TRACES] + [(clean, "corrupted")]
        expected += [(clean, f"altered-{a[0]}") for a in check.ALTERED]
        expected += [(binary, m[4]) for binary, m in zip(mutants, check.MUTATIONS)]
        self.assertEqual(recorder.runs, expected)
        self.assertEqual(len(recorder.runs), 13)

    def rejected(self, tamper):
        with self.assertRaisesRegex(AssertionError, "drifted"):
            self.controls(tamper)

    def test_a_changed_clean_runner_is_not_reused(self):
        def tamper(r):
            if len(r.runs) == 1:
                r.builds[0][0].write_text("replaced\n")
        self.rejected(tamper)

    def test_a_changed_clean_source_is_not_reused(self):
        def tamper(r):
            if len(r.runs) == 1:
                (r.tree / "odin/added.odin").write_text("package added\n")
        self.rejected(tamper)


if __name__ == "__main__":
    unittest.main()
