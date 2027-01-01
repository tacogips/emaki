"""Package gate for odin/file_window (`mise run verify:file-window`).

Runs on macOS in a Raven-managed directory and never shows a window. The log records every
command with its status. The status is `complete` only when every group passed.
"""

import collections
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home
import check_modes  # noqa: E402

ROOT = Path.cwd()
PKG = Path("odin/file_window")
TESTS = Path("tests/file_window")
FIXTURE = Path("tests/file_editor/fixture")
EXAMPLE = Path("examples/file_window")
RAVEN = raven_home.raven()
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
IMPORTS = ".agents/skills/odin-package-design/scripts/darwin_imports.py"
COLL = "-collection:emaki=odin"
MODES = check_modes.select(("debug", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
TEST_FLAGS = ("-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_TRACK_MEMORY=true",
              "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true")
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
QNT = TESTS / "file_window.qnt"
SEED = "20261223"
SAMPLES, STEPS = 60, 30
DIRECTED = ["editSaveTest", "vetoTest", "conflictTest", "overwriteTest", "createTest", "openTest",
            "releaseTest"]
OPS = ["edit", "ext", "new", "open", "save", "saveas", "close", "complete", "restart"]
REPLAY_FLAGS = ("-vet", "-vet-packages:main")

sys.path.insert(0, str(ROOT / "scripts"))
from checkout_simulation import append_capped_log, clip_output, managed_entry, prepared_home, reported_traces

if os.environ.get("EMAKI_GATE_MANAGED") != "1":
    raise SystemExit(managed_entry(ROOT, [sys.executable, "-B", __file__, *sys.argv[1:]], "file-window-"))
RAVEN_HOME = prepared_home(ROOT)
MANAGED_RUN = Path(os.environ["RAVEN_RUN_DIR"])
EVIDENCE = Path(os.environ["EMAKI_GATE_EVIDENCE"])
(EVIDENCE / "run-path").write_text(str(MANAGED_RUN))
OUT = Path(tempfile.mkdtemp(prefix="file-window-", dir=MANAGED_RUN)).resolve()
(OUT / "build").mkdir()
_root = subprocess.run([sys.executable, "-B", "scripts/odin_paths.py"], check=True, text=True,
                       stdout=subprocess.PIPE, env={**os.environ, "ODIN_BUILD_ROOT": str(OUT / "build")}).stdout.strip()
Path(_root).mkdir(parents=True, exist_ok=True)
RUN_DIR = Path(tempfile.mkdtemp(prefix="run.", dir=_root)).resolve()
BASE_ENV = {**os.environ, "TMPDIR": str(RUN_DIR), "TMP": str(RUN_DIR), "TEMP": str(RUN_DIR)}
LOG = EVIDENCE / "commands.log"
PASSED = []
COMMANDS = []


def log(text):
    append_capped_log(LOG, text)


def fail(message):
    log(f"GATE FAILED: {message}")
    raise SystemExit(f"{message}; log {LOG}")


def run(*args, expect=0, cwd=None, timeout=900, env=None, label=None):
    """expect=None requires a nonzero status."""
    argv = [str(a) for a in args]
    cwd = Path(cwd) if cwd else ROOT
    log(f"$ {' '.join(argv)}  (cwd {cwd})")
    started = time.time()
    try:
        proc = subprocess.run(argv, cwd=cwd, env={**BASE_ENV, **(env or {})}, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired:
        fail(f"timeout after {timeout}s: {' '.join(argv)}")
    log(clip_output(proc.stdout))
    want = "nonzero" if expect is None else str(expect)
    log(f"exit {proc.returncode} (expected {want}) in {time.time() - started:.1f}s [end of command]")
    if proc.returncode < 0:
        fail(f"terminated by signal {-proc.returncode}: {' '.join(argv)}")
    if (expect is None and proc.returncode == 0) or (expect is not None and proc.returncode != expect):
        fail(f"unexpected status {proc.returncode} (expected {want}): {' '.join(argv)}")
    COMMANDS.append(label or argv[0])
    return proc


def resolve_lean():
    mise = shutil.which("mise", path=BASE_ENV.get("PATH"))
    if mise:
        p = subprocess.run([mise, "which", "lean"], cwd=ROOT, env=BASE_ENV, text=True,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if p.returncode == 0 and p.stdout.strip():
            return p.stdout.strip()
    found = shutil.which("lean", path=BASE_ENV.get("PATH"))
    if not found:
        fail("missing required tool: lean")
    return found


def preflight():
    if sys.platform != "darwin":
        fail("macOS is required")
    for name in ("odin", "otool", "quint"):
        if shutil.which(name, path=BASE_ENV.get("PATH")) is None:
            fail(f"missing required tool: {name}")
    version = run("odin", "version").stdout
    if "dev-2026-12" not in version:
        fail(f"Odin dev-2026-12 is required, found {version.strip()}")
    if not RAVEN.is_file():
        fail('missing bin/raven; build Raven first')


def lean_and_vectors():
    lean = resolve_lean()
    verified = TESTS / "proofs/Verified.lean"
    text = re.sub(r"/-.*?-/", "", verified.read_text(), flags=re.S)
    text = re.sub(r"--[^\n]*", "", text)
    if re.search(r"\bsorry\b|\badmit\b|^\s*axiom\s|native_decide", text, re.M):
        fail("sorry, admit, axiom or native_decide in proofs")
    names = re.findall(r"^\s*theorem\s+([A-Za-z_][\w.']*)", text, re.M)
    required = {"close_advances_iff", "no_effect_preserves", "release_only_from_closing",
                "released_absorbing", "released_releases_nothing", "release_at_most_once"}
    if set(names) != required or len(names) != len(required):
        fail(f"theorem set differs: {names}")
    olean = OUT / "lean/olean"
    lean_out = OUT / "lean/out"
    olean.mkdir(parents=True)
    lean_out.mkdir(parents=True)
    src = (ROOT / verified).resolve()
    env = {"RAVEN_TOOL_LEAN": lean, "RAVEN_LEAN_SRC": str(src.parent), "RAVEN_LEAN_OLEAN": str(olean),
           "RAVEN_LEAN_OUT": str(lean_out), "LEAN_PATH": str(olean)}
    formal_part.proved(verified)
    run(lean, f"--root={src.parent}", "-DwarningAsError=true", "-o", olean / "Verified.olean", src,
        env=env, label="lean olean")
    audit = OUT / "lean/Axioms.lean"
    audit.write_text("import Verified\n" + "".join(f"#print axioms Emaki.FileWindow.{n}\n" for n in names))
    out = run(lean, audit, env=env, label="lean axioms").stdout
    reports = re.findall(
        r"'Emaki\.FileWindow\.([\w.']+)' (?:does not depend on any axioms|depends on axioms: \[([^\]]*)\])", out)
    if {r[0] for r in reports} != required:
        fail("axiom report does not cover exactly the named theorems")
    for name, axioms in reports:
        used = {a.strip() for a in axioms.split(",") if a.strip()}
        if not used <= ALLOWED_AXIOMS:
            fail(f"{name} depends on {sorted(used - ALLOWED_AXIOMS)}")
    vectors = run(lean, "--run", TESTS / "proofs/Oracle.lean", env=env, label="oracle").stdout.splitlines()
    if len(vectors) != 1944 or len(set(vectors)) != 1944 or any(not v.startswith("step ") for v in vectors):
        fail(f"vector output malformed: {len(vectors)} lines")
    path = OUT / "vectors.txt"
    path.write_text("\n".join(vectors) + "\n")
    PASSED.append("lean")
    return path


def odin_tests(vectors):
    names = []
    for f in sorted(TESTS.glob("*_test.odin")):
        names += re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", f.read_text())
    if len(names) != 3 or len(set(names)) != 3:
        fail(f"expected three tests, found {names}")
    run("odin", "check", PKG, "-vet", "-no-entry-point", label="check package")
    for mode, flags in MODES:
        proc = run("odin", "test", TESTS, "-vet", *flags, *TEST_FLAGS, f"-out:{OUT}/tests-{mode}",
                   env={"FILE_WINDOW_VECTORS": str(vectors)}, label=f"tests {mode}")
        ran = re.search(r"Finished (\d+) tests?", proc.stdout)
        if not ran or int(ran.group(1)) != len(names) or "All tests were successful" not in proc.stdout:
            fail(f"tests {mode}: not all {len(names)} tests passed")
    PASSED.append("tests")


def acceptance():
    """The real example, hidden, with disk results read again here."""
    edited = "日本語 ✓ 🎉!"
    for mode, flags in MODES:
        exe = OUT / f"file-window-{mode}"
        run("odin", "build", EXAMPLE, "-vet", COLL, *flags, f"-out:{exe}", label=f"build example {mode}")
        work = (OUT / f"work-{mode}").resolve()
        work.mkdir()
        seeds = {"note.txt": "one\n", "other.txt": "other\n", "existing.txt": "keep\n",
                 "sibling.txt": "sibling\n", "bom.txt": "\ufeffbom\r\n"}
        for name, data in seeds.items():
            (work / name).write_bytes(data.encode())
        proc = run(exe, "--acceptance", "note.txt", cwd=work, timeout=180, label=f"acceptance {mode}")
        for line in ("acceptance: ok", "failures=0", "acceptance: leaks=0 bad_frees=0"):
            if line not in proc.stdout:
                fail(f"acceptance {mode}: missing {line!r}")
        want = {"note.txt": "external\n", "other.txt": "other\n", "existing.txt": edited,
                "sibling.txt": "sibling\n", "new.txt": "日本テfresh", "bom.txt": "\ufeff日本語 ✓ 🎉"}
        got = {p.name: p.read_bytes() for p in work.iterdir()}
        if got != {name: data.encode() for name, data in want.items()}:
            fail(f"acceptance {mode}: unexpected directory contents {got}")
        libs = run("otool", "-L", exe, label="otool").stdout
        if "AppKit.framework" not in libs:
            fail(f"acceptance {mode}: AppKit is not linked")
    PASSED.append("acceptance")


def private_api():
    for name in ("delegate_class", "teardown", "ns_string", "cb_overwrite"):
        sub = OUT / "private-api" / name
        sub.mkdir(parents=True)
        (sub / "main.odin").write_text(
            'package main\nimport fw "emaki:file_window"\nmain :: proc() {\n\t_ = fw.%s\n}\n' % name)
        proc = run("odin", "check", sub, COLL, expect=None, label=f"private {name}")
        if "Error" not in proc.stdout or name not in proc.stdout:
            fail(f"private helper {name} was not rejected for the right reason")
    PASSED.append("private")


def deps():
    base = (sys.executable, "-B", DEPS)
    common = ("--collection", "emaki=odin", "--forbid-tests-under", "odin",
              "--forbid", "vendor/raven", "--forbid", "odin/mac", "--forbid", "tests")
    run(*base, PKG, *common, "--require", "odin/file_editor", "--require", "odin/editor",
        "--forbid", "vendor/gekko", "--forbid", "odin/recovery_host", "--forbid", "examples",
        label="deps package")
    example = run(*base, EXAMPLE, *common, "--require", PKG, "--require", "odin/file_editor",
                  "--require", "odin/editor", "--require", "odin/recovery_host",
                  "--require", "vendor/gekko/dialogs", label="deps example")
    # The executable owns the dialog adapter. Bound its Gekko closure to the
    # pinned dialog and window dependencies while keeping the package Gekko-free.
    allowed = {"vendor/gekko/dialogs", "vendor/gekko/dialogs/state", "vendor/gekko/metal",
               "vendor/gekko/window", "vendor/gekko/window/backdrop", "vendor/gekko/window/retirement"}
    actual = {line for line in example.stdout.splitlines() if line.startswith("vendor/gekko/")}
    if actual - allowed:
        fail(f"deps example: unexpected Gekko directories {sorted(actual - allowed)}")
    run(*base, TESTS / "replay", "--require", PKG, "--require", "odin/file_editor", label="deps replay")
    run(sys.executable, "-B", IMPORTS, PKG, label="darwin imports")
    PASSED.append("deps")


def num(x):
    if isinstance(x, dict) and "#bigint" in x:
        return int(x["#bigint"])
    return x


def states_of(path):
    states = json.loads(Path(path).read_text()).get("states")
    if not isinstance(states, list) or len(states) < 2 or states[0].get("op") != "init":
        fail(f"{path}: not a usable trace")
    return states


def witnesses(paths, what):
    count = collections.Counter()
    for path in paths:
        for st in states_of(path)[1:]:
            op, s = st["op"], st["s"]
            if op not in OPS:
                fail(f"{what}: unknown operation {op!r}")
            count["op:" + op] += 1
            count[f"kind:{num(s['kind'])}"] += 1
            count[f"err:{num(s['err'])}"] += 1
            if num(s["prompts"]) == 345:
                count["overwrite"] += 1
            if num(s["releases"]) == 1:
                count["released"] += 1
    needed = ["op:" + o for o in OPS] + ["kind:1", "kind:2", "err:2", "err:6", "overwrite", "released"]
    missing = [k for k in needed if not count[k]]
    if missing:
        fail(f"{what}: no witness for {missing}")
    log(f"{what}: {dict(sorted(count.items()))}")


def altered(exe, directed, mode, name, trace, op, field, old, new, diff):
    doc = json.loads((directed / trace).read_text())
    index = next((i for i, st in enumerate(doc["states"])
                  if i and st["op"] == op and num(st["s"][field]) == old), None)
    if index is None:
        fail(f"control {name}: no witness step")
    doc["states"][index]["s"][field] = {"#bigint": str(new)}
    path = OUT / f"control-{name}-{mode}.itf.json"
    path.write_text(json.dumps(doc))
    proc = run(exe, path, expect=1, label=f"control {name} {mode}")
    if f"step {index} " not in proc.stdout or diff not in proc.stdout:
        fail(f"control {name}: not rejected at step {index} with {diff!r}")


def controls(exe, directed, mode):
    altered(exe, directed, mode, "conflict", "conflictTest.itf.json", "save", "err", 2, 0,
            "field s.err: expected 0 actual 2")
    altered(exe, directed, mode, "veto", "vetoTest.itf.json", "new", "kind", 2, 0,
            "field s.kind: expected 0 actual 2")
    altered(exe, directed, mode, "release", "releaseTest.itf.json", "complete", "releases", 1, 0,
            "field s.releases: expected 0 actual 1")
    source = directed / "editSaveTest.itf.json"
    for name, change in (("unknown-op", lambda st: st.update(op="bogus")),
                         ("missing-field", lambda st: st["s"].pop("writes"))):
        doc = json.loads(source.read_text())
        change(doc["states"][1])
        path = OUT / f"control-{name}-{mode}.itf.json"
        path.write_text(json.dumps(doc))
        proc = run(exe, path, expect=1, label=f"control {name} {mode}")
        if "step 1 " not in proc.stdout:
            fail(f"control {name}: not rejected at step 1")
    cut = OUT / f"control-truncated-{mode}.itf.json"
    text = source.read_text()
    cut.write_text(text[: len(text) * 6 // 10])
    run(exe, cut, expect=None, label=f"control truncated {mode}")


def quint_and_replay():
    formal_part.modelled(QNT)
    directed = OUT / "itf-directed"
    directed.mkdir()
    run("quint", "test", ROOT / QNT, "--backend", "rust", "--match", "Test$", f"--seed={SEED}",
        "--out-itf", f"{directed}/{{test}}.itf.json", label="quint test")
    got = sorted(p.name for p in directed.glob("*.itf.json"))
    want = sorted(f"{n}.itf.json" for n in DIRECTED)
    if got != want:
        fail(f"directed traces differ: got {got}, want {want}")
    paths = sorted(directed.glob("*.itf.json"))
    proc = run(RAVEN, "quint", "simulate", ROOT / QNT, "safe", str(SAMPLES), str(STEPS), SEED,
               label="raven quint simulate")
    random = reported_traces(proc.stdout, RAVEN_HOME, MANAGED_RUN, SEED, SAMPLES)
    witnesses(random, "seeded")
    every = [str(p) for p in paths + list(random)]
    for mode, flags in MODES:
        exe = OUT / f"replay-{mode}"
        run("odin", "build", TESTS / "replay", *REPLAY_FLAGS, *flags, f"-out:{exe}", label=f"build replay {mode}")
        proc = run(exe, *every, label=f"replay {mode}")
        if f"Replayed {len(every)} traces (file_window) leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"replay {mode}: not every trace replayed")
        controls(exe, directed, mode)
    PASSED.append("replay")
    return directed


MUTANTS = {
    "bypass_veto": ("lifecycle.odin",
                    "f.permitted &&\n\t\t   (f.live == f.baseline || f.answer == .Accept) {", "true {",
                    "vetoTest.itf.json", "close", "field s.phase: expected 0 actual 1"),
    "overwrite_without_consent": (
        "host_darwin.odin",
        "return ask_path((^File_Window)(user), (^File_Window)(user).choices.confirm_overwrite, path)",
        "return .Accept", "overwriteTest.itf.json", "saveas", "field s.db: expected 2 actual 3"),
    "release_twice": (
        "lifecycle.odin", "\tcase .Released:\n\t}",
        "\tcase .Released:\n\t\tif request == .Complete {\n"
        "\t\t\treturn Step{phase = .Released, release = true}\n\t\t}\n\t}",
        "releaseTest.itf.json", "complete", "field s.releases: expected 1 actual 2"),
}


def mutant_tree(name):
    tree = OUT / "mutants" / name
    (tree / "odin").mkdir(parents=True)
    for entry in sorted((ROOT / "odin").iterdir()):
        if entry.name != PKG.name:
            (tree / "odin" / entry.name).symlink_to(entry)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    shutil.copytree(ROOT / PKG, tree / PKG)
    shutil.copytree(ROOT / TESTS / "replay", tree / TESTS / "replay")
    shutil.copytree(ROOT / FIXTURE, tree / FIXTURE)
    return tree


def build_and_replay(tree, name, trace, expect):
    exe = OUT / name
    run("odin", "build", TESTS / "replay", *REPLAY_FLAGS, "-o:none", "-debug", f"-out:{exe}", cwd=tree,
        label=f"build {name}")
    return run(exe, trace, cwd=tree, expect=expect, label=f"run {name}")


def mutants(directed):
    for name, (file, old, new, trace, action, diff) in MUTANTS.items():
        tree = mutant_tree(name)
        path = tree / PKG / file
        original = path.read_bytes()
        build_and_replay(tree, f"{name}-clean", directed / trace, 0)
        text = original.decode()
        if text.count(old) != 1:
            fail(f"mutant {name}: expected exactly one site")
        path.write_text(text.replace(old, new))
        out = build_and_replay(tree, f"{name}-mutant", directed / trace, 1).stdout
        if re.search(r"(?i)\bleak|bad free|segmentation|panic|sigsegv|out of memory", out):
            fail(f"mutant {name}: unrelated failure")
        first = re.search(r"step (\d+) action (\w+)", out)
        if not first or first.group(2) != action or diff not in out:
            fail(f"mutant {name}: expected {diff!r} at action {action}")
        path.write_bytes(original)
        if (ROOT / PKG / file).read_bytes() != original:
            fail(f"mutant {name}: the checkout copy changed")
        build_and_replay(tree, f"{name}-restored", directed / trace, 0)
        log(f"mutant {name}: rejected at step {first.group(1)}, restored and rerun")
    PASSED.append("mutants")


def main():
    enabled = fault_controls.wanted("verify:file-window", [(name, PKG / row[0], row[1]) for name, row in MUTANTS.items()])
    preflight()
    vectors = lean_and_vectors()
    odin_tests(vectors)
    acceptance()
    private_api()
    deps()
    directed = quint_and_replay()
    if enabled:
        mutants(directed)
    expected = ["lean", "tests", "acceptance", "private", "deps", "replay"] + (["mutants"] if enabled else [])
    if PASSED != expected:
        fail(f"groups passed {PASSED}, expected {expected}")
    log(json.dumps({"status": "complete", "passed": PASSED, "skipped": [] if enabled else ["mutants"], "seed": SEED, "log": str(LOG),
                    "commands": len(COMMANDS)}, indent=2))


if __name__ == "__main__":
    main()
