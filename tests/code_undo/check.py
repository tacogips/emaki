"""Test the splice and replay the reviewed undo traces against real Odin history."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs
import check_modes
import fault_controls


SUITES = {
    "document": (
        "splice_matches_fresh_build", "splice_index_edges", "room_refusal_keeps_borrows",
        "plain_history_accepts_edit_entries",
    ),
    "editor": (
        "thousand_letters_undo_at_16_mib", "letter_cost_does_not_depend_on_the_file",
        "random_history_matches_whole_texts", "depth_is_never_below_the_snapshot_history",
        "budget_cases", "refused_edit_leaves_everything", "insertion_may_borrow_anything",
        "shared_payload_restores",
    ),
}

TRACES = (
    "branchAfterUndoTest", "bridgeBothWaysTest", "loadBetweenTest", "unrecordedBetweenTest",
)
HISTORY = "odin/document/edit_history.odin"
EDIT = "odin/editor/edit.odin"
SPLICE = "odin/document/splice.odin"
MUTATIONS = {
    "undo-skips-bridge": (
        ((HISTORY, "(undo && h.at_before) || (!undo && !h.at_before)", "!undo && !h.at_before"),),
        "bridgeBothWaysTest", "st.text",
    ),
    "undo-keeps-pending": (
        ((HISTORY, "{h.steps[:], h.text[:], true}", "{nil, nil, true}"),),
        "unrecordedBetweenTest", "st.text",
    ),
    "branch-forgets-old-bridge": (
        ((HISTORY, "if h.at_before {\n\t\t\tbridge =", "if h.at_before && false {\n\t\t\tbridge ="),),
        "branchAfterUndoTest", "st.done",
    ),
    "load-without-step": (
        ((EDIT, "if document.history_undo_depth(&e.history) != 0 || document.history_redo_depth(&e.history) != 0 {",
          "if false && (document.history_undo_depth(&e.history) != 0 || document.history_redo_depth(&e.history) != 0) {"),),
        "loadBetweenTest", "st.done",
    ),
    "free-bridge": (
        ((HISTORY, "extra := h.pending_bytes", "extra := uint(0)"),),
        "editor.budget_cases", None,
    ),
    "pending-borrow-dangles": (
        ((EDIT, " || document.edit_history_borrows_pending(&e.history, edit.insert)", ""),
         (HISTORY, '\tensure(!edit_history_borrows_pending(h, removed) && !edit_history_borrows_pending(h, inserted), "pending step must not borrow from pending storage")\n', "")),
        "editor.insertion_may_borrow_anything", None,
    ),
    "index-not-shifted": (
        ((SPLICE, "index_shift := delta", "index_shift := 0"),),
        "document.splice_matches_fresh_build", None,
    ),
    "room-replaces-early": (
        ((SPLICE, "buf, err := make([dynamic]u8, 0, room_capacity(text_len, MAX_TEXT_LEN), doc.text.allocator)",
          "err := reserve(&doc.text, room_capacity(text_len, MAX_TEXT_LEN))\n\t\tbuf: [dynamic]u8"),),
        "document.room_refusal_keeps_borrows", None,
    ),
}


def flags(mode):
    return ["-vet", f"-o:{mode}", "-define:ODIN_TEST_RANDOM_SEED=12345",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]


def run(argv, log, cwd=ROOT):
    result = check_jobs.run_limited(
        argv, units=check_jobs.command_units(argv), cwd=cwd, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, timeout=check_jobs.TIMEOUT,
    )
    output = result.stdout + result.stderr
    log.write_text(output)
    print(f"{log}: exit {result.returncode}", flush=True)
    return result.returncode, output


def build_replay(tree, out, label):
    package = "odin/editor/replay"
    binary = out / f"replay-{label}"
    code, _ = run(["odin", "check", package, "-vet"], out / f"check-{label}.log", tree)
    if code:
        raise AssertionError(f"{label} replay check failed")
    code, _ = run(["odin", "build", package, "-vet", "-o:none", "-thread-count:1", f"-out:{binary}"],
                  out / f"build-{label}.log", tree)
    if code:
        raise AssertionError(f"{label} replay build failed")
    return binary


def suite(package, mode, out):
    tests = [f"{package}.{name}" for name in SUITES[package]]
    target = out / f"{package}-{mode}"
    code, output = check_jobs.test_binary(f"odin/{package}", target, tests, flags(mode))
    target.with_suffix(".log").write_text(output)
    print(f"{target}.log: exit {code}\n{output}", flush=True)
    if code or f"Finished {len(tests)} tests in" not in output:
        raise AssertionError(f"{package} {mode}: exit {code}, wanted {len(tests)} tests")


def clean_replay(out, traces):
    found = tuple(sorted(p.name.removesuffix(".itf.json") for p in traces.glob("*Test.itf.json")))
    if found != TRACES:
        raise AssertionError(f"named traces differ: {found}")
    binary = build_replay(ROOT, out, "clean")
    code, output = run([binary, *(traces / f"{name}.itf.json" for name in TRACES)],
                       out / "replay-clean.log")
    if code or "Replayed 4 traces (editor) leaks=0 bad_frees=0" not in output:
        raise AssertionError("clean replay did not match the four reviewed traces")


def control(name, changes, expected, field, out, traces):
    work = out / name
    work.mkdir()
    tree = work / "tree"
    for part in ("odin/document", "odin/editor", "odin/decor", "odin/heightmap", "odin/highlight",
                 "odin/vim", "odin/unicode_word", "vendor/raven/quint-odin"):
        if (ROOT / part).is_dir():
            shutil.copytree(ROOT / part, tree / part, ignore=shutil.ignore_patterns(".git"))
    for file, old, new in changes:
        path = tree / file
        original = path.read_text()
        if original.count(old) != 1:
            raise AssertionError(f"{name}: expected one anchor in {file}")
        path.write_text(original.replace(old, new, 1))
    if field:
        binary = build_replay(tree, work, name)
        code, output = run([binary, traces / f"{expected}.itf.json"], work / "control.log", tree)
        detected = "kind STATE_MISMATCH" in output and f"field {field}:" in output
    else:
        package = expected.split(".", 1)[0]
        if run(["odin", "check", f"odin/{package}", "-vet", "-no-entry-point"], work / "check.log", tree)[0]:
            raise AssertionError(f"{name}: mutant did not type check")
        target = work / "test"
        code, output = check_jobs.test_binary(f"odin/{package}", target, [expected], flags("none"),
                                              keep=True, cwd=tree)
        target.with_suffix(".log").write_text(output)
        print(f"{target}.log: exit {code}", flush=True)
        detected = "Finished 1 test in" in output and re.search(r"(?m)^ - " + re.escape(expected) + r"\s", output)
    if code != 1 or not detected:
        raise AssertionError(f"{name}: exit {code}, expected a failure at {field or expected}\n{output}")
    print(f"CONTROL_REJECTED {name} {field or expected}", flush=True)


def main():
    out, traces = (Path(arg).resolve() for arg in sys.argv[1:])
    out.mkdir(parents=True, exist_ok=True)
    anchors = [(name if not i else f"{name}-{i + 1}", file, old)
               for name, (changes, _, _) in MUTATIONS.items()
               for i, (file, old, _) in enumerate(changes)]
    enabled = fault_controls.wanted("verify:code-undo", anchors)
    with ThreadPoolExecutor(max_workers=min(3, check_jobs.workers())) as pool:
        jobs = [pool.submit(suite, package, mode, out)
                for mode in check_modes.modes() for package in SUITES]
        jobs.append(pool.submit(clean_replay, out, traces))
        for job in jobs:
            job.result()
        if enabled:
            jobs = [pool.submit(control, name, *spec, out, traces) for name, spec in MUTATIONS.items()]
            for job in jobs:
                job.result()


if __name__ == "__main__":
    main()
