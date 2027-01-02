"""Checked and speed selector fixtures, then replay mutation controls.

Usage: check.py HOST_DIR TRACE_DIR. Both directories are private to the run.
"""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.insert(0, "tests")
import workspace_silent as silent
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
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
        "rich_code_rich", "rich_stale_controls", "draw_has_no_client", "blur_during_interpretation",
        "focus_during_interpretation", "focus_during_rich_conversion",
        "blur_during_code_conversion", "focus_during_code_conversion",
        "late_text_after_pane_change", "conversion_failure", "close_during_interpretation",
    ],
    "never": ["never_attached"],
    "quit": ["quit_without_menu"],
}
TRACES = [
    "abaTest",
    "budgetCancelTest",
    "budgetEqualTest",
    "budgetEvictTest",
    "budgetRetryTest",
    "busyCloseTest",
    "cancelTest",
    "closeAfterHandoffTest",
    "digitFocusTest",
    "emptyMarkTest",
    "handoffTest",
    "invalidTest",
    "japaneseTest",
    "keyRoundTripTest",
    "lockOnlyTest",
    "lockedTest",
    "pressTest",
    "previewBudgetTest",
    "refusedDigitTest",
    "refusedHandoffTest",
    "refusedPressTest",
    "refusedReturnTest",
    "replaceTest",
    "rowContactTest",
    "rowPartialTest",
    "rowReplaceTest",
    "rowScrollTest",
    "rowSettleTest",
    "scopeCaptureTest",
    "staleControlTest",
    "staleReturnTest",
    "undoMarkedTest",
]
# Offscreen pixel tests of the painted underline, run from the shipped consumer.
PIXEL_TESTS = ["main.marked_code_pixels_at_1x", "main.marked_code_pixels_at_2x"]
CORE = "odin/workspace_host/code_ime/code_ime.odin"
SPLICE = "odin/document/splice.odin"
# name, file, original, replacement, trace, first diverging field
MUTATIONS = [
    ("press-rolls-back", CORE,
     "return commit_preview(b)\n}\n\nundo_mark",
     "return refusal_of(b, rollback(b))\n}\n\nundo_mark", "pressTest", "shown"),
    ("owner-recheck", CORE,
     "return b.attached && !b.revoked && s.publication == b.publication",
     "return b.attached && !b.revoked", "handoffTest", "refused"),
    ("split-surrogate", "vendor/gekko/text_index/index.odin",
     "return k, t.units[k] == u && u >= 0", "return k, u >= 0", "invalidTest", "refused"),
    ("drop-rollback", CORE,
     "case .Restore:\n\t\tdiscard(&b.preview)", "case .Restore:", "cancelTest", "shown"),
    ("preview-history", CORE,
     "settled, !preview)", "settled, true)", "japaneseTest", "history"),
    ("equal-keeps-selection", CORE,
     "if kind == .Unmark && proposed.text == base {",
     "if false && kind == .Unmark && proposed.text == base {", "budgetEqualTest", "selection"),
    ("deliver-twice", CORE,
     "err := ime.insert_text(&b.session, text, repl)",
     "_ = ime.insert_text(&b.session, text, repl)\n\terr := ime.insert_text(&b.session, text, repl)",
     "japaneseTest", "shown"),
    ("no-row-rebase", CORE, "return lo - row_from, hi - row_from, true", "return lo, hi, true",
     "rowScrollTest", "span"),
    ("wrong-capture", CORE, "return {b.publication}\n", "return {b.publication + 1}\n",
     "scopeCaptureTest", "capture"),
    ("skipped-lock", "odin/editor/editor.odin", "\te.read_only = read_only\n", "\t_ = read_only\n",
     "lockOnlyTest", "lock"),
    ("ignored-close", "odin/workspace_host/decision/protocol.odin",
     "case .close: p.live, p.tier = false, 0", "case .close: if focused {p.live, p.tier = false, 0}",
     "closeAfterHandoffTest", "liveness"),
    ("refusal-publishes", CORE, "\t\tb.fault = err\n\t\tdiscard(&b.candidate)\n\t\treturn false\n",
     "\t\tb.fault = err\n\t\tdiscard(&b.candidate)\n\t\tb.projection += 1\n\t\treturn false\n",
     "budgetRetryTest", "effects"),
    ("unrecorded-accept", CORE, "if settle && !recorded(c, from, base[int(from):int(to)], text) {return false, .None}",
     "if false && !recorded(c, from, base[int(from):int(to)], text) {return false, .None}", "budgetRetryTest", "refused"),
    ("budget-floor", "odin/workspace_host/code_ime_replay/main.odin",
     "budget = uint(budget)\n", "budget = uint(max(budget, 1))\n", "budgetRetryTest", "budget"),
]
# Without the suffix adjustment a cut falls inside a scalar although the bytes still rebuild.
UNADJUSTED = "\tfor tail > 0 && !(scalar_start(a, len(a)-tail) && scalar_start(z, len(z)-tail)) {tail -= 1}\n"
PROOF = "odin/workspace_host/proofs/CodeIme.lean"
ORACLE = "odin/workspace_host/proofs/CodeImeOracle.lean"


def run_pixels(out):
    for mode in check_modes.modes():
        result = silent.run_direct(
            ["odin", "test", "odin/workspace_host/consumer", "-vet", "-collection:emaki=odin", f"-o:{mode}",
             "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
             f"-define:ODIN_TEST_NAMES={','.join(PIXEL_TESTS)}", f"-out:{out / ('pixels-' + mode)}"], check_jobs.TIMEOUT)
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
                      "-define:WORKSPACE_QUERY_FIXTURE=true", f"-o:{mode}", f"-out:{binary}"], check_jobs.TIMEOUT)
        for case, expected in SCENARIOS.items():
            label = f"code-ime {mode} {case}"
            result = silent.run_direct([binary, case], check_jobs.TIMEOUT)
            sys.stdout.write(result.stdout.decode(errors="replace"))
            sys.stderr.write(result.stderr.decode(errors="replace"))
            silent.require_inert(result, PHASES, label)
            result.check_returncode()
            lines = result.stdout.decode().splitlines()
            seen = [line.removeprefix("SCENARIO ") for line in lines if line.startswith("SCENARIO ")]
            if seen != expected or f"CODE_IME_OK {case}" not in lines:
                raise AssertionError(f"{label}: scenarios {seen}")


def build_runner(tree, out, label):
    binary = out / f"replay-{label}"
    silent.build(["odin", "build", str(tree / "odin/workspace_host/code_ime_replay"), "-vet",
                  f"-out:{binary}"], check_jobs.TIMEOUT)
    return binary


def replay(binary, trace):
    return subprocess.run([str(binary), str(trace)], stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=check_jobs.TIMEOUT)


def lean_vectors(out):
    olean = out / "olean"
    olean.mkdir(exist_ok=True)
    env = dict(os.environ, LEAN_PATH=str(olean))
    options = dict(env=env, check=True, timeout=check_jobs.TIMEOUT, stdin=subprocess.DEVNULL, text=True)
    subprocess.run(["mise", "exec", "--", "lean", "-o", str(olean / "CodeIme.olean"), PROOF], **options)
    done = subprocess.run(["mise", "exec", "--", "lean", "--run", ORACLE], capture_output=True, **options)
    path = out / "vectors.txt"
    path.write_text(done.stdout)
    return path


def match_vectors(binary, vectors):
    return subprocess.run([str(binary), "--vectors", str(vectors)], stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=check_jobs.TIMEOUT)


def reject_tampered_budget(binary, out, traces):
    """Only the expected budget of budgetRetryTest's zero-budget step is altered."""
    trace = json.loads((traces / "budgetRetryTest.itf.json").read_text())
    if trace["states"][3]["st"]["budget"] != {"#bigint": "0"}:
        raise AssertionError("budget control: step 3 no longer sets a zero budget")
    trace["states"][3]["st"]["budget"] = {"#bigint": "123"}
    path = out / "tampered-budget.itf.json"
    path.write_text(json.dumps(trace))
    done = subprocess.run([str(binary), str(path)], stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=check_jobs.TIMEOUT)
    if done.returncode != 1 or "mismatch budget" not in done.stderr.splitlines():
        raise AssertionError(f"tampered budget: got {done.returncode} {done.stderr}")
    print("CONTROL_REJECTED tampered-budget")


def run_mutations(out, traces, enabled=True):
    found = sorted(p.name.removesuffix(".itf.json") for p in traces.glob("*Test.itf.json"))
    if found != TRACES:
        raise AssertionError(f"named traces differ: {found}")
    tree = out / "mutation-tree"
    for part in ("odin", "vendor/gekko", "vendor/raven/quint-odin"):
        shutil.copytree(part, tree / part, symlinks=True, ignore=shutil.ignore_patterns(".git"))
    # One runner of the unchanged tree serves every clean input; each change gets its own.
    clean = build_runner(tree, out, "baseline")
    for trace in sorted({m[4] for m in MUTATIONS}):
        done = replay(clean, traces / f"{trace}.itf.json")
        if done.returncode:
            raise AssertionError(f"baseline {trace} failed: {done.stderr}")
    vectors = lean_vectors(out)
    reject_tampered_budget(clean, out, traces)
    done = match_vectors(clean, vectors)
    sys.stdout.write(done.stdout)
    if done.returncode:
        raise AssertionError(f"vectors failed: {done.stderr}")
    if not enabled:
        return
    path = tree / SPLICE
    original = path.read_text()
    if original.count(UNADJUSTED) != 1:
        raise AssertionError("unadjusted-suffix: expected one match")
    path.write_text(original.replace(UNADJUSTED, ""))
    try:
        changed = build_runner(tree, out, "unadjusted-suffix")
        replay(changed, traces / "japaneseTest.itf.json")
        done = match_vectors(changed, vectors)
    finally:
        path.write_text(original)
    # The first vector is the cent sign against G with cedilla: both end in the byte A2.
    wanted = "mismatch vector splice c2a2 c4a2 0 2 c4a2 c4a2"
    if done.returncode != 1 or wanted not in done.stderr.splitlines():
        raise AssertionError(f"unadjusted-suffix: wanted {wanted}, got {done.returncode} {done.stderr}")
    print("MUTATION_REJECTED unadjusted-suffix vector")
    for name, file, old, new, trace, field in MUTATIONS:
        path = tree / file
        original = path.read_text()
        if original.count(old) != 1:
            raise AssertionError(f"{name}: expected one match, found {original.count(old)}")
        path.write_text(original.replace(old, new))
        try:
            done = replay(build_runner(tree, out, name), traces / f"{trace}.itf.json")
        finally:
            path.write_text(original)
        if done.returncode != 1 or f"mismatch {field}" not in done.stderr.splitlines():
            raise AssertionError(
                f"{name}: wanted mismatch {field}, got {done.returncode} {done.stderr}")
        print("MUTATION_REJECTED", name, field)


def main():
    enabled = fault_controls.wanted("verify:code-ime", [row[:3] for row in MUTATIONS] + [("unadjusted-suffix", SPLICE, UNADJUSTED)])
    out, traces = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    run_mutations(out, traces, enabled)
    run_fixtures(out)
    run_pixels(out)


if __name__ == "__main__":
    main()
