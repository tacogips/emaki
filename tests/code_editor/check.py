"""Package closures, replay failure controls and counted host tests of verify:code-editor.

Usage: check.py OUT_DIR TRACE_DIR. Both directories are private to the run.
"""
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

ROOT = Path.cwd().resolve()
# The workspace root package is forbidden by itself. Its code_ime child is reused.
FORBIDDEN_PACKAGE = "odin/workspace_host"
FORBIDDEN_TREES = ("odin/strip_window", "vendor/gekko/window")
# The editor reuses only odin/hop/session, which holds no view or GPU source. The editor and
# its consumer may not import Gekko's GPU or window packages themselves.
OWNED = ("odin/code_input", "odin/code_editor", "tests/code_editor")
FORBIDDEN_IMPORT = re.compile(r'^\s*(?:foreign\s+)?import\b[^"\n]*"[^"\n]*gekko/(?:gpu|window)"', re.MULTILINE)
REQUIRED = ("odin/code_input", "odin/code_editor", "odin/workspace_host/code_ime")
ENTRIES = ("odin/code_editor", "tests/code_editor")
TRACES = [
    "formatDiagnosticPreservesTextTest", "historyOrderAndRedoClearTest", "hopLifecycleAndStaleClearTest",
    "printableDeferNoDoubleInsertTest", "readOnlyBlocksEditTest",
]
# Every Code pane input and Hop test, and the offscreen underline and badge readbacks.
HOST_TESTS = ["emaki_workspace_host." + name for name in (
    "code_focused_commands", "code_clipboard_transactions", "code_readline_commands",
    "code_readline_vim_precedence", "rich_readline_routing", "code_format_undo",
    "code_format_invalid_json", "code_format_languages", "code_vim_format",
    "code_vim_gate_escape_and_undo", "code_pane_shares_the_editor", "workspace_board_is_exclusive",
    "code_hop_select_cancel_and_repeat", "code_hop_stale_invalid_and_trivial", "code_hop_precedes_vim",
    "code_command_enter_submits", "code_hop_cancelled_by_blur_and_offscreen",
    "code_hop_stale_badges_are_cancelled", "code_hop_chords_reject_extra_modifiers",
    "code_hop_cmd_j_through_host_key", "non_code_cmd_j_preserves_focus_pane_down",
)]
PIXEL_TESTS = [
    "main.marked_code_pixels_at_1x", "main.marked_code_pixels_at_2x",
    "main.hop_code_badges_at_1x", "main.hop_code_badges_at_2x",
]
# name, file, original, replacement, trace, first diverging field
MUTATIONS = [
    ("printable-inserts", "odin/code_input/keymap.odin",
     "command.kind == .Insert && allows_text_input &&",
     "command.kind == .Insert && !allows_text_input &&",
     "printableDeferNoDoubleInsertTest", "doc"),
    ("stale-badges", "odin/code_editor/hop.odin",
     "\t\ts.generation == ed.engine_revision(e) &&\n", "",
     "hopLifecycleAndStaleClearTest", "hop"),
    ("plain-json", "odin/code_editor/editor.odin",
     "engine_cfg.language = cfg.language", "engine_cfg.language = .PlainText",
     "formatDiagnosticPreservesTextTest", "lang"),
    ("stale-redo", "odin/document/history.odin",
     "\tdestroy_entries(&h.undone)\n\tclear(&h.undone)\n\th.undone_head = 0\n\th.total = sat_add",
     "\th.total = sat_add",
     "historyOrderAndRedoClearTest", "redo"),
]
# name, trace, state, field to alter, alteration, first diverging field
ALTERED = [
    ("language", "historyOrderAndRedoClearTest", 0, "lang", lambda value: {"#bigint": "1"}, "lang"),
    ("interior-undo-head", "historyOrderAndRedoClearTest", 2, "undoStack",
     lambda stack: [dict(stack[0], beforeHead={"#bigint": "1"}), *stack[1:]], "undo"),
    ("missing-redo", "historyOrderAndRedoClearTest", 3, "redoStack", lambda stack: [], "redo"),
]


def check_closure(out, entry):
    name = entry.replace("/", "-")
    report = out / f"deps-{name}.json"
    subprocess.run(["odin", "build", entry, "-vet", "-build-mode:obj", "-no-entry-point",
                    f"-out:{out / name}.o", "-export-dependencies:json",
                    f"-export-dependencies-file:{report}"],
                   check=True, timeout=check_jobs.TIMEOUT, stdin=subprocess.DEVNULL)
    packages = {Path(f).resolve().parent for f in json.loads(report.read_text())["source_files"]}
    missing = [r for r in (entry, *REQUIRED) if ROOT / r not in packages]
    forbidden = [p for p in packages
                 if p == ROOT / FORBIDDEN_PACKAGE or any(p.is_relative_to(ROOT / t) for t in FORBIDDEN_TREES)]
    if missing or forbidden:
        raise AssertionError(f"{entry}: missing {missing}, forbidden {forbidden}")
    print("CLOSURE_OK", entry, len(packages))


def check_owned_imports():
    found = [str(p) for part in OWNED for p in sorted(Path(part).rglob("*.odin"))
             if FORBIDDEN_IMPORT.search(p.read_text())]
    if found:
        raise AssertionError(f"editor sources import Gekko GPU or window: {found}")
    print("IMPORTS_OK", *OWNED)


def build_replay(tree, out, label):
    binary = out / f"replay-{label}"
    binary.unlink(missing_ok=True)
    subprocess.run(["odin", "build", str(tree / "odin/code_editor/replay"), "-vet", f"-out:{binary}"],
                   check=True, timeout=check_jobs.TIMEOUT, stdin=subprocess.DEVNULL)
    return binary


def replay(binary, trace):
    return subprocess.run([str(binary), str(trace)], stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=check_jobs.TIMEOUT)


def source_digest(tree):
    h = hashlib.sha256()
    for path in sorted(tree.rglob("*.odin")):
        h.update(str(path.relative_to(tree)).encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()


class CleanRunner:
    """The one runner of the unedited tree, reused only while it and the tree are unchanged."""

    def __init__(self, tree, out):
        self.tree, self.binary = tree, build_replay(tree, out, "clean")
        self.digest = hashlib.sha256(self.binary.read_bytes()).hexdigest()
        self.sources = source_digest(tree)

    def replay(self, trace):
        if (not self.binary.is_file() or hashlib.sha256(self.binary.read_bytes()).hexdigest() != self.digest
                or source_digest(self.tree) != self.sources):
            raise AssertionError("the clean replay runner or its source drifted")
        return replay(self.binary, trace)


def require_mismatch(done, name, field):
    if done.returncode != 1 or f"mismatch {field}" not in done.stderr.splitlines():
        raise AssertionError(f"{name}: wanted mismatch {field}, got {done.returncode} {done.stderr}")
    print("CONTROL_REJECTED", name, field)


def run_controls(out, traces, enabled=True):
    found = sorted(p.name.removesuffix(".itf.json") for p in traces.glob("*Test.itf.json"))
    if found != TRACES:
        raise AssertionError(f"named traces differ: {found}")
    tree = out / "mutation-tree"
    for part in ("odin", "vendor/gekko", "vendor/raven/quint-odin"):
        shutil.copytree(part, tree / part, symlinks=True, ignore=shutil.ignore_patterns(".git"))
    clean = CleanRunner(tree, out)
    for trace in TRACES:
        done = clean.replay(traces / f"{trace}.itf.json")
        if done.returncode:
            raise AssertionError(f"baseline {trace} failed: {done.stderr}")
    # A corrupted observable in a private trace copy must fail the unchanged runner.
    source = traces / "hopLifecycleAndStaleClearTest.itf.json"
    data = json.loads(source.read_text())
    last = data["states"][-1]["st"]
    last["note"] = not last["note"]
    corrupted = out / "corrupted.itf.json"
    corrupted.write_text(json.dumps(data))
    require_mismatch(clean.replay(corrupted), "corrupted-trace", "note")
    for name, trace, index, key, alter, field in ALTERED:
        data = json.loads((traces / f"{trace}.itf.json").read_text())
        state = data["states"][index]["st"]
        altered = alter(state[key])
        if altered == state[key]:
            raise AssertionError(f"{name}: the alteration changes nothing")
        state[key] = altered
        path = out / f"altered-{name}.itf.json"
        path.write_text(json.dumps(data))
        done = clean.replay(path)
        require_mismatch(done, name, field)
        if f" step {index} " not in done.stderr:
            raise AssertionError(f"{name}: not rejected at step {index}: {done.stderr}")
    if not enabled:
        return
    for name, file, old, new, trace, field in MUTATIONS:
        path = tree / file
        original = path.read_text()
        if original.count(old) != 1:
            raise AssertionError(f"{name}: expected one match, found {original.count(old)}")
        path.write_text(original.replace(old, new))
        try:
            done = replay(build_replay(tree, out, name), traces / f"{trace}.itf.json")
        finally:
            path.write_text(original)
        require_mismatch(done, name, field)


def run_counted(out, package, names, label):
    for mode in check_modes.modes():
        done = subprocess.run(
            ["odin", "test", package, "-vet", "-collection:emaki=odin", f"-o:{mode}",
             "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_RANDOM_SEED=12345",
             "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
             f"-define:ODIN_TEST_NAMES={','.join(names)}", f"-out:{out / (label + '-' + mode)}"],
            capture_output=True, text=True, timeout=check_jobs.TIMEOUT, stdin=subprocess.DEVNULL)
        output = done.stdout + done.stderr
        sys.stdout.write(output)
        done.check_returncode()
        found = re.search(r"Finished (\d+) tests?", output)
        if not found or int(found[1]) != len(names):
            raise AssertionError(f"{label} {mode}: wanted {len(names)} tests")


def main():
    enabled = fault_controls.wanted("verify:code-editor", [row[:3] for row in MUTATIONS])
    out, traces = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    check_owned_imports()
    for entry in ENTRIES:
        check_closure(out, entry)
    run_controls(out, traces, enabled)
    run_counted(out, "odin/workspace_host", HOST_TESTS, "host")
    run_counted(out, "odin/workspace_host/consumer", PIXEL_TESTS, "pixels")


if __name__ == "__main__":
    main()
