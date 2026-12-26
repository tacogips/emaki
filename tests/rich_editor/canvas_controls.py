"""Synthetic controls of the canvas mutation verdict. Nothing is compiled.

Each mutant is fed outputs shaped like the Odin runner's. Only the failure of its
own diagnostics in its own test may count. Run it at optimization levels 0 and 1:
python3 -B and python3 -O -B.
"""
import contextlib
import io
from pathlib import Path
import re
import sys
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parent))
import canvas_mutations as check  # noqa: E402

START = "[INFO ] --- [2026-01-01 00:00:00] Starting test runner inline, one test at a time on the main thread.\n"
STORED = [f"expected is_red(sample(img, slot.x + {x}, slot.y + {y})) to be true"
          for x, y in ((40, 40), (100, 40), (40, 70), (160, 100))]
PIXELS = ["expected is_red(sample(img, 80, 72)) to be true",
          "expected count(preview, stroke, is_blue) > 40 to be true",
          "expected count(committed, stroke, is_blue) > 40 to be true",
          "expected count(reopened, stroke, is_blue) > 40 to be true",
          "expected count(selected, outline, is_yellow) > 5 to be true",
          "expected is_red(sample(undone, 140, 72)) to be true"]
TOOLBAR = "public_toolbar_controls_draw_and_publish_only_changes"
WHEEL = "public_wheel_and_zoom_cells_clamp_without_scrolling"
STAMP = "canvas_stamp_mismatches_leave_the_held_press"
CAMERA = '"camera":{"panX":%s,"panY":10,"zoom":%s}'
# What each real mutant was observed to print: mutant -> [(procedure, message)].
OBSERVED = {
    "swapped rect and ellipse": [
        (TOOLBAR, "expected is_rect && rect.a == d.Pt{20, 20} && rect.b == d.Pt{60, 50} to be true"),
        (TOOLBAR, "expected is_oval && oval.a == d.Pt{90, 20} && oval.b == d.Pt{70, 60} && "
                  "last.shape.fill.present to be true")],
    "clipped origin": [("expect_stored_rect", m) for m in STORED] + [("pixels_at", m) for m in PIXELS],
    "scale applied twice": [("expect_stored_rect", m) for m in STORED] + [("pixels_at", m) for m in PIXELS] +
        [("pixels_at", "expected count(committed, alias, is_blue) > 40 to be true")],
    "wheel routed to text": [(WHEEL, m) for m in (
        "expected zoomed.handled && zoomed.redraw && !zoomed.changed to be true",
        "expected near(zoom_after_stroke(t, &s), 1.2) to be true",
        "expected ok && near(line.a.x, 20 / 1.2) && near(line.b.y, 60 / 1.2) to be true",
        "expected near(latest(t, &s).camera.zoom, 1.2) to be true",
        "expected zoom_after_stroke(t, &s) to be 4, got 1.2",
        "expected near(zoom_after_stroke(t, &s), 0.2) to be true",
        "expected near(zoom_after_stroke(t, &s), 0.4) to be true")],
    "live camera saved": [("public_export_keeps_the_camera_of_the_last_change",
        "expected export_bytes(t, &s) to be {%s}, got {%s}" % (CAMERA % (-20, 1), CAMERA % (-30, 1.2)))],
    "history not published": [(TOOLBAR, "expected click(&s, 1, UNDO).changed to be true"),
                              (TOOLBAR, "expected click(&s, 1, REDO).changed to be true")],
    "release reads cleared stamp": [("canvas_release_snapshots_an_aliased_stamp", m) for m in (
        "expected published && changed && err == .None to be true",
        "expected !gesture_live(p) && !previewing(&r.blocks) to be true",
        "expected shape_count(t, p) to be 1, got 0")],
    "element equality dropped": [(STAMP, "release field 3")] +
        [(STAMP, f"held press, field {n}") for n in range(3, 9)] +
        [(STAMP, "expected send(p, .Up, to).changed to be true")],
    "layout equality dropped": [(STAMP, "release field 2")] +
        [(STAMP, f"held press, field {n}") for n in range(2, 9)] +
        [(STAMP, "expected send(p, .Up, to).changed to be true"),
         (STAMP, "expected shape_count(t, p) to be 1, got 0")],
    "document guard dropped": [("canvas_owner_guards_reject_a_matching_stale_stamp", m) for m in
        ["guard 1"] + [f"guard {n} changed the document" for n in range(1, 7)]],
    "retired by slot alone": [("editable_drawings_stay_pinned_until_retirement",
                               "expected close_blocks(&f.p) to be Busy, got None")],
}


def error(source, procedure, message, line=7):
    return f"[ERROR] --- [2026-01-01 00:00:00] [{source}:{line}:{procedure}()] {message}\n"


def failed(name, lines, extra=""):
    return (1, START + "".join(lines) + extra +
            f"\nFinished 1 test in 2ms. The test failed.\n - {name} \tfailure\n")


def passed():
    return (0, START + "\nFinished 1 test in 2ms. The test was successful.\n")


def replies(label, suite, test):
    source = "blocks_test.odin" if label == "retired by slot alone" else "canvas_test.odin"
    name = f"{suite[1]}.{test}"
    observed = OBSERVED[label]
    intended = [error(source, procedure, message, 100 + i) for i, (procedure, message) in enumerate(observed)]
    other = error(source, observed[0][0], "expected ok to be true")
    leak = (error("runner.odin", "run_test_task", f"Memory failure in `{name}` with 1 leak and 0 bad frees.") +
            "        +++ leak         8B @ 0x1 [a.odin:1:a()]\n")
    bad_free = (error("runner.odin", "run_test_task", f"Memory failure in `{name}` with 0 leaks and 1 bad free.") +
                "        +++ bad free        @ 0x1 [a.odin:1:a()]\n")
    accept = failed(name, intended)
    reject = {
        "survivor": passed(),
        "wrong assertion": failed(name, [other]),
        "an extra assertion": failed(name, intended + [other]),
        "another procedure": failed(name, [error(source, "helper", m) for _, m in observed]),
        "another source": failed(name, [error("other.odin", p, m) for p, m in observed]),
        "another test": failed("main.other", intended),
        "leak alone": failed(name, [leak]),
        "assertion with a leak": failed(name, intended, leak),
        "assertion with a bad free": failed(name, intended, bad_free),
        "selector miss": (0, START + "\nFinished 0 tests in 1ms. All tests were successful.\n"),
        "runner error": (2, "error: unknown flag -tests\n"),
        "trap": (133, START + f"[FATAL] --- [t] [a.odin:1:()] Bounds check failed\n\nTest #0 {name} trapped.\n"),
    }
    dirty = {
        "failing baseline": failed(name, intended),
        "leaking baseline": (0, passed()[1] + leak),
        "baseline selecting nothing": (0, START + "\nFinished 0 tests in 1ms. All tests were successful.\n"),
    }
    return accept, reject, dirty


def verdict(mutant, baseline, mutated_reply, broken_build):
    """True when the driver accepts the run; also reports whether it restored the source."""
    label, source, old, new, suite, test = mutant
    files = {}
    built = {}

    def copytree(_, destination, **__):
        path = Path(destination)
        while path.name not in ("odin", "tests"):
            if path.name == "vendor":
                return
            path = path.parent
        target = path.parent / source
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(old)
        files["source"] = target

    def process(argv, **options):
        if argv[:2] == ["odin", "build"]:
            mutated = files["source"].read_text() == new
            built[argv[-1].removeprefix("-out:")] = mutated
            code = 1 if mutated and broken_build else 0
            return SimpleNamespace(returncode=code, stdout="", stderr="a.odin Error\n" if code else "")
        code, text = mutated_reply if built[str(argv[0])] else baseline
        return SimpleNamespace(returncode=code, stdout=text, stderr="")

    real = check.subprocess, check.shutil, check.MUTANTS
    restored = []

    class Scratch(real_temporary):
        def __exit__(self, *info):
            restored.append("source" not in files or files["source"].read_text() == old)
            return super().__exit__(*info)

    check.MUTANTS = [mutant]
    check.shutil = SimpleNamespace(copytree=copytree)
    check.subprocess = SimpleNamespace(run=process)
    check.tempfile = SimpleNamespace(TemporaryDirectory=Scratch)
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            check.main()
        return True, restored == [True]
    except AssertionError:
        return False, restored == [True]
    finally:
        check.subprocess, check.shutil, check.MUTANTS = real
        check.tempfile = sys.modules["tempfile"]


real_temporary = __import__("tempfile").TemporaryDirectory


def main():
    wrong = []
    for mutant in check.MUTANTS:
        label, _, _, _, suite, test = mutant
        accept, reject, dirty = replies(label, suite, test)
        cases = [("intended", passed(), accept, False, True),
                 ("build failure", passed(), accept, True, False)]
        cases += [(name, passed(), reply, False, False) for name, reply in reject.items()]
        cases += [(name, reply, accept, False, False) for name, reply in dirty.items()]
        for name, baseline, reply, broken, expected in cases:
            accepted, restored = verdict(mutant, baseline, reply, broken)
            if accepted != expected:
                wrong.append(f"{label}: {name} {'accepted' if accepted else 'rejected'}")
            if not restored:
                wrong.append(f"{label}: {name} left the source mutated")
    if len(check.MUTANTS) != 11:
        wrong.append(f"{len(check.MUTANTS)} mutants, expected 11")
    if wrong:
        raise SystemExit("canvas verdict controls (optimize=%d):\n%s" % (sys.flags.optimize, "\n".join(wrong)))
    print(f"CANVAS_VERDICT_CONTROLS_OK {len(check.MUTANTS)} mutants, optimize={sys.flags.optimize}")


if __name__ == "__main__":
    main()
