"""Checked and speed selector fixtures, then replay mutation controls.

Usage: check.py HOST_DIR TRACE_DIR. Both directories are private to the run.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.insert(0, "tests")
import workspace_silent as silent
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

PHASES = ("Init", "Service", "Draw", "Close")
SCENARIOS = {
    "full": [
        "utf16_boundaries", "japanese_composition", "cancel_routes", "explicit_replacement",
        "repeated_marks", "empty_payload", "attributed_multiline", "supplementary_selection",
        "long_input", "refusals", "read_only", "printable_once", "shortcuts_while_marked",
        "handled_newline", "vim_modes", "hop", "lasso_projection", "six_queries",
        "invalid_geometry",
        "multiline_first_fragment", "scrolled_and_clipped", "resize_revision", "code_rich_code",
        "rich_code_rich", "draw_has_no_client", "blur_during_interpretation",
        "focus_during_interpretation", "focus_during_rich_conversion",
        "blur_during_code_conversion", "focus_during_code_conversion",
        "late_text_after_pane_change", "conversion_failure", "close_during_interpretation",
    ],
    "never": ["never_attached"],
}
TRACES = [
    "abaTest", "busyCloseTest", "cancelTest", "emptyMarkTest", "handoffTest", "invalidTest",
    "japaneseTest", "lockedTest", "replaceTest", "rowContactTest", "rowPartialTest",
    "rowReplaceTest", "rowScrollTest", "rowSettleTest",
]
# Offscreen pixel tests of the painted underline, run from the shipped consumer.
PIXEL_TESTS = ["main.marked_code_pixels_at_1x", "main.marked_code_pixels_at_2x"]
CORE = "odin/workspace_host/code_ime/code_ime.odin"
# name, file, original, replacement, trace, first diverging field
MUTATIONS = [
    ("owner-recheck", CORE,
     "return b.attached && !b.revoked && s.publication == b.publication",
     "return b.attached && !b.revoked", "handoffTest", "refused"),
    ("split-surrogate", "vendor/gekko/text/index.odin",
     "return k, t.units[k] == u && u >= 0", "return k, u >= 0", "invalidTest", "refused"),
    ("drop-rollback", CORE,
     "case .Restore:\n\t\tdiscard(&b.preview)", "case .Restore:", "cancelTest", "shown"),
    ("preview-history", CORE,
     "proposed, !preview)", "proposed, true)", "japaneseTest", "history"),
    ("deliver-twice", CORE,
     "err := ime.insert_text(&b.session, text, repl)",
     "_ = ime.insert_text(&b.session, text, repl)\n\terr := ime.insert_text(&b.session, text, repl)",
     "japaneseTest", "shown"),
    ("no-row-rebase", CORE, "return lo - row_from, hi - row_from, true", "return lo, hi, true",
     "rowScrollTest", "span"),
]


def run_pixels(out):
    for mode in check_modes.modes():
        result = silent.run_direct(
            ["odin", "test", "odin/workspace_host/consumer", "-vet", "-collection:emaki=odin", f"-o:{mode}",
             "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
             f"-define:ODIN_TEST_NAMES={','.join(PIXEL_TESTS)}", f"-out:{out / ('pixels-' + mode)}"], 900)
        output = result.stdout.decode(errors="replace") + result.stderr.decode(errors="replace")
        sys.stdout.write(output)
        result.check_returncode()
        found = re.search(r"Finished (\d+) tests?", output)
        if not found or int(found[1]) != len(PIXEL_TESTS):
            raise AssertionError(f"pixels {mode}: wanted {len(PIXEL_TESTS)} tests")


def run_fixtures(out):
    for mode in check_modes.modes():
        binary = out / f"code-ime-{mode}"
        silent.build(["odin", "build", "tests/code_ime", "-vet", "-collection:emaki=odin",
                      "-define:WORKSPACE_QUERY_FIXTURE=true", f"-o:{mode}", f"-out:{binary}"], 900)
        for case, expected in SCENARIOS.items():
            label = f"code-ime {mode} {case}"
            result = silent.run_direct([binary, case], 180)
            sys.stdout.write(result.stdout.decode(errors="replace"))
            sys.stderr.write(result.stderr.decode(errors="replace"))
            silent.require_inert(result, PHASES, label)
            result.check_returncode()
            lines = result.stdout.decode().splitlines()
            seen = [line.removeprefix("SCENARIO ") for line in lines if line.startswith("SCENARIO ")]
            if seen != expected or f"CODE_IME_OK {case}" not in lines:
                raise AssertionError(f"{label}: scenarios {seen}")


def replay(tree, out, trace, label):
    binary = out / f"replay-{label}"
    silent.build(["odin", "build", str(tree / "odin/workspace_host/code_ime_replay"), "-vet",
                  f"-out:{binary}"], 600)
    return subprocess.run([str(binary), str(trace)], stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=180)


def run_mutations(out, traces):
    found = sorted(p.name.removesuffix(".itf.json") for p in traces.glob("*Test.itf.json"))
    if found != TRACES:
        raise AssertionError(f"named traces differ: {found}")
    tree = out / "mutation-tree"
    for part in ("odin", "vendor/gekko", "vendor/raven/quint-odin"):
        shutil.copytree(part, tree / part, ignore=shutil.ignore_patterns(".git", ".raven"))
    for trace in sorted({m[4] for m in MUTATIONS}):
        done = replay(tree, out, traces / f"{trace}.itf.json", f"baseline-{trace}")
        if done.returncode:
            raise AssertionError(f"baseline {trace} failed: {done.stderr}")
    for name, file, old, new, trace, field in MUTATIONS:
        path = tree / file
        original = path.read_text()
        if original.count(old) != 1:
            raise AssertionError(f"{name}: expected one match, found {original.count(old)}")
        path.write_text(original.replace(old, new))
        try:
            done = replay(tree, out, traces / f"{trace}.itf.json", name)
        finally:
            path.write_text(original)
        if done.returncode != 1 or f"mismatch {field}" not in done.stderr.splitlines():
            raise AssertionError(
                f"{name}: wanted mismatch {field}, got {done.returncode} {done.stderr}")
        print("MUTATION_REJECTED", name, field)


def main():
    out, traces = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    run_mutations(out, traces)
    run_fixtures(out)
    run_pixels(out)


if __name__ == "__main__":
    main()
