"""Command recorder for the real catalog control loops and the pressure group.

Every compiler and test call is replaced, so nothing is compiled or run. The source closure,
diagnostic and native summary validators are the production ones. The pixel probes need real
captures and are replaced here; `check.py` applies them to real frames."""
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
import check  # noqa: E402
import lifecycle_controls  # noqa: E402
import pixel_controls  # noqa: E402
import pixels  # noqa: E402

INFO = "[INFO ] --- [2026-01-01 00:00:00] Memory tracking is enabled. Tests will log their memory usage if there's an issue."
METAL = "2026-01-01 00:00:00.000 test[1:1] Metal API Validation Enabled"
SHADE = (96, 64, 121, 255)
PIXEL_ERRORS = {
    "order": ["blue then red: got", "red then blue: got", "forward capture rejects reversed order",
              "reverse capture rejects forward order"] * 2,
    "hover": ["hover outer band"] * 2,
    "clip": ["outside the clip stays clear", "forward highlights respect inherited clip",
             "ordered highlights respect inherited clip", "lasso respects inherited clip",
             "clipped portion of fitted image is clear"] * 2,
}


def frames(edit):
    """Synthetic captures that differ between frames and edits the way real ones must."""
    out = {}
    for scale in (1, 2):
        width, height = 248 * scale, 200 * scale
        for index, name in enumerate(pixels.FRAMES):
            data = bytearray(bytes(pixels.CLEAR) * (width * height))
            data[:4] = bytes((index, 0, 0, 255))
            if name == "image":
                i = 4 * (78 * scale * width + 72 * scale)
                data[i:i + 4] = bytes(SHADE)
                if edit == "clip":
                    i = 4 * (140 * scale * width + 72 * scale)
                    data[i:i + 4] = bytes(SHADE)
            out[f"{scale}x-{name}.rgba"] = bytes(data)
        clean = {name: out[f"{scale}x-{name}.rgba"] for name in pixels.FRAMES}
        if edit == "hover":
            out[f"{scale}x-hover.rgba"] = clean["image"]
        if edit == "order":
            out[f"{scale}x-forward.rgba"] = clean["reverse"]
            out[f"{scale}x-reverse.rgba"] = clean["forward"]
    return out


class Recorder:
    def __init__(self, evidence, after=None, frames_of=frames, diagnostics=None):
        self.evidence = evidence
        self.facts = {}
        self.builds, self.runs, self.after = [], [], after
        self.frames_of, self.diagnostics = frames_of, diagnostics
        self.compiled = {}
        self.original = pixel_controls.sources(ROOT)
        self.edit = None

    def say(self, text):
        pass

    def edit_of(self, cwd):
        current = pixel_controls.sources(cwd)
        changed = [rel for rel in current if current[rel] != self.original[rel]]
        if not changed:
            return None
        assert len(changed) == 1, changed
        for tag, (rel, old, new) in pixel_controls.EDITS.items():
            if current[rel] == self.original[rel].replace(old.encode(), new.encode()):
                return tag
        for tag, (_, rel, old, new, _) in lifecycle_controls.EDITS.items():
            if current[rel] == self.original[rel].replace(old.encode(), new.encode()):
                return tag
        raise AssertionError(f"unknown edit of {changed}")

    def run(self, name, argv, *, cwd=ROOT, ok=(0,), extra_env=None, **_):
        argv = [str(a) for a in argv]
        cwd = Path(cwd)
        if argv == ["odin", "root"]:
            (self.evidence / "compiler").mkdir(exist_ok=True)
            return 0, str(self.evidence / "compiler") + "\n", ""
        if argv[0] == "odin":
            out = next(a[5:] for a in argv if a.startswith("-out:"))
            reports = [a.split(":", 1)[1] for a in argv if a.startswith("-export-dependencies-file:")]
            Path(out).write_text(f"binary {len(self.builds)}\n")
            for report in reports:
                Path(report).write_text(json.dumps(
                    {"source_files": [str(cwd / rel) for rel in pixel_controls.sources(cwd)]}))
            self.builds.append((argv[1], cwd.resolve(), out, self.edit_of(cwd)))
            self.compiled[out] = (self.edit_of(cwd), cwd.resolve())
            if argv[1] == "build":
                return 0, "", ""
            names = next((a.split("=", 1)[1] for a in argv if a.startswith("-define:ODIN_TEST_NAMES=")), "")
            return self.execute(name, out, names.split(","), cwd, ok, extra_env or {})
        selected = [a[7:] for a in argv[1:] if a.startswith("-tests:")]
        assert len(selected) == 1, argv
        assert cwd.resolve() == self.compiled[argv[0]][1], "a binary runs from the root it was built in"
        return self.execute(name, argv[0], selected[0].split(","), cwd, ok, extra_env or {})

    def execute(self, name, binary, tests, cwd, ok, env):
        edit = self.compiled[binary][0]
        assert edit == self.edit_of(cwd), "a binary was reused for other sources"
        self.runs.append((name, binary, tuple(tests)))
        self.edit = edit
        lines = [METAL, INFO]
        rc = 0
        if name.startswith("pixels-"):
            assert env["MTL_DEBUG_LAYER"] == "1"
            folder = Path(env["CATALOG_PIXELS"])
            for file, data in self.frames_of(edit).items():
                (folder / file).write_bytes(data)
            if edit:
                rc = 1
                lines += [f"[ERROR] [x.odin:1:t()] {m}" for m in PIXEL_ERRORS[edit]]
                lines += [f" - catalog_view.test_gpu_pixels_{s}x \tfailed" for s in (1, 2)]
                lines.append("Finished 2 tests in 1ms. All tests failed.")
            else:
                lines.append("Finished 2 tests in 1ms. All tests were successful.")
        elif edit:
            assert env["MTL_DEBUG_LAYER"] == "1"
            test, *_, wanted = lifecycle_controls.EDITS[edit]
            assert tests == [f"catalog_view.{test}"]
            rc = 1
            wanted = self.diagnostics or wanted
            lines += [f"[ERROR] [x.odin:1:{lifecycle_controls.origin(test)}()] {m}" for m in wanted]
            lines += ["Finished 1 test in 1ms. The test failed.", f" - catalog_view.{test}"]
        else:
            count = len(tests)
            lines.append("Finished 1 test in 1ms. The test was successful." if count == 1
                         else f"Finished {count} tests in 1ms. All tests were successful.")
        if self.after:
            self.after(self, cwd)
        assert rc in ok, (name, rc, ok)
        return rc, "\n".join(lines) + "\n", ""


class ControlBuilds(unittest.TestCase):
    def controls(self, after=None, **options):
        with tempfile.TemporaryDirectory(prefix="control-builds-", dir=raven_home.output_dir()) as tmp:
            recorder = Recorder(Path(tmp).resolve(), after, **options)

            def audit(images, scale):
                probe = {"order": "forward@33,34", "clip": "image@64,130", "hover": "hover@68,9"}[recorder.edit]
                raise ValueError(f"{scale}x {probe} offset 0,0: recorded")

            try:
                with mock.patch.object(pixels, "audit", audit), mock.patch.object(pixels, "verify"):
                    self.drive(recorder)
                recorder.reports = len(list(Path(tmp).glob("*-sources.json")))
            finally:
                for path in Path(tmp).rglob("*"):
                    if path.is_file():
                        path.chmod(0o644)
            return recorder

    def drive(self, g):
        binaries = pixel_controls.Binaries(g)
        pixel_controls.exercise(g, ROOT, check.validate_native_output, binaries, enabled=True)
        lifecycle_controls.exercise(g, ROOT, binaries, enabled=True)
        check.stage_pressure(g, binaries)

    def test_eleven_builds_serve_every_control_and_the_pressure_group(self):
        g = self.controls()
        self.assertEqual(len(g.builds), 11, [(kind, edit) for kind, _, _, edit in g.builds])
        self.assertEqual({kind for kind, *_ in g.builds}, {"build"})
        self.assertEqual(len({out for _, _, out, _ in g.builds}), 11, "no binary path is built twice")
        self.assertEqual(g.reports, 11, "one compiler report for each compilation")
        clean = [root for _, root, _, edit in g.builds if edit is None]
        self.assertEqual(sorted(p.name for p in clean), sorted([ROOT.name, "lifecycle-control", "pixel-control"]))
        self.assertEqual(sorted(edit for *_, edit in g.builds if edit),
                         sorted([*pixel_controls.EDITS, *lifecycle_controls.EDITS]))
        lifecycle = [r for r in g.runs if r[0].startswith("lifecycle-")]
        captures = [r for r in g.runs if r[0].startswith("pixels-")]
        self.assertEqual((len(lifecycle), len(captures)), (25, 9))
        for tag, (test, *_) in lifecycle_controls.EDITS.items():
            self.assertEqual([r[0] for r in lifecycle if r[0].startswith(f"lifecycle-{tag}-")],
                             [f"lifecycle-{tag}-{stage}" for stage in ("clean", "base", "mutant", "restored", "after")])
        self.assertEqual(g.runs[-1][2], tuple("catalog_view." + n for n in check.PRESSURE_CASES))

    def test_stale_or_changed_clean_binaries_and_sources_are_rejected(self):
        def binary(g, cwd):
            if len(g.runs) == 1:
                Path(g.builds[0][2]).write_text("replaced\n")

        def source(g, cwd):
            if len(g.runs) == 2:
                path = cwd / "odin/catalog_view/view.odin"
                path.chmod(0o644)
                path.write_bytes(path.read_bytes() + b"\n")

        for after in (binary, source):
            with self.subTest(after=after.__name__), self.assertRaisesRegex(ValueError, "drift"):
                # The source case edits only a staged mirror, never the checkout.
                self.controls(after)

    def test_a_compilation_is_never_repeated_under_one_label(self):
        class Twice(ControlBuilds):
            def drive(self, g):
                binaries = pixel_controls.Binaries(g)
                expected = pixel_controls.sources(ROOT)
                binaries.compile("again", ROOT, expected)
                binaries.compile("again", ROOT, expected)

        with self.assertRaisesRegex(ValueError, "duplicate control build"):
            Twice().controls()

    def test_lost_frames_and_wrong_diagnostics_are_rejected(self):
        def lost(edit):
            out = frames(edit)
            if edit == "hover":
                del out["2x-red.rgba"]
            return out

        with self.assertRaisesRegex(ValueError, "missing mutant frames"):
            self.controls(frames_of=lost)
        with self.assertRaisesRegex(ValueError, "unexpected failure"):
            self.controls(diagnostics=("bad allocation",))


if __name__ == "__main__":
    unittest.main()
