"""Package-scoped gate for odin/file_editor.

From the checkout root, with the pinned Raven executable already built (`mise run build:port-raven`):

    mise exec -- python -B tests/file_editor/check.py

It never rebuilds Raven and never runs the repository-wide `mise run test`. Everything runs in the
foreground in a fresh file-editor-<nonce> in the Raven output directory. Each command's argv, cwd, duration,
expected and actual status and complete combined output go to the evidence commands.log, and a JSON
manifest naming that absolute path is printed last. A missing tool, a timeout, an unexpected
status or an empty evidence set fails the gate.

Gate groups (the manifest lists a group in `passed` only after every check of it succeeded):
  lean       Raven Lean proofs, olean compile, axiom audit, Oracle vectors
  odin test  `odin test tests/file_editor` in checked (-o:none -debug) builds (and speed in the release check), with the
             Lean vectors compared with the public production decisions
  example    examples/file_editor linked and run in every selected mode, leaks=0, otool -L
  private    a caller that names a private helper is rejected by the compiler
  deps       production, example and replay dependency closures and import audit
  quint      Raven/Quint typecheck, directed `quint test --backend rust`, seeded `simulate`
  replay     the real Odin replay of every directed and randomized ITF in every selected mode, with
             altered-expectation, unknown-operation and truncation controls
  mutations  production mutants that must diverge at their witness step, each restored and rerun
  allocation the allocation sweeps ran as part of the suites

The status is `complete` only when every group passed.
"""

import collections
import hashlib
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
PKG = Path("odin/file_editor")
DOCUMENT_FILE = Path("odin/document_file")
TESTS = Path("tests/file_editor")
EXAMPLE = Path("examples/file_editor")
RAVEN = raven_home.raven()
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TRACK = "-define:ODIN_TEST_TRACK_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
COLL = "-collection:emaki=odin"
MODES = check_modes.select(("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
QNT = TESTS / "file_editor.qnt"
SEED = "20261222"
DIRECTED = [
    "cleanOpenTest", "dirtyVetoTest", "saveRevertTest", "deferredSaveTest", "forgedTicketTest",
    "externalChangeTest", "equalBytesReplacementTest", "changedAtFinishTest", "closeTest", "newDocTest",
    "busyTest", "uncertainNewerEditTest",
]
OPS = ["edit", "ext", "open", "new", "save", "begin", "finish", "uncertain", "close", "restart"]
SWEEP_TESTS = ["init_allocation_sweep_never_leaks_or_half_initializes",
               "open_and_save_allocation_sweeps_keep_state_and_disk"]
REPLAY_FLAGS = ("-vet", "-vet-packages:main", COLL)

sys.path.insert(0, str(ROOT / "scripts"))
from checkout_simulation import append_capped_log, clip_output, managed_entry, prepared_home, reported_traces

# Keep every simulation and its synchronous consumers in one Raven-owned run.
if os.environ.get("EMAKI_GATE_MANAGED") != "1":
    raise SystemExit(managed_entry(ROOT, [sys.executable, "-B", __file__, *sys.argv[1:]], "file-editor-"))
RAVEN_HOME = prepared_home(ROOT)
MANAGED_RUN = Path(os.environ["RAVEN_RUN_DIR"])

HOME_ENV = dict(os.environ)
EVIDENCE = Path(os.environ["EMAKI_GATE_EVIDENCE"])
(EVIDENCE / "run-path").write_text(str(MANAGED_RUN))
OUT = Path(tempfile.mkdtemp(prefix="file-editor-", dir=MANAGED_RUN)).resolve()
(OUT / "build").mkdir()
_root = subprocess.run([sys.executable, "-B", "scripts/odin_paths.py"], check=True, text=True,
                       stdout=subprocess.PIPE, env={**HOME_ENV, "ODIN_BUILD_ROOT": str(OUT / "build")}).stdout.strip()
Path(_root).mkdir(parents=True, exist_ok=True)
RUN_DIR = Path(tempfile.mkdtemp(prefix="run.", dir=_root)).resolve()
BASE_ENV = {**HOME_ENV, "TMPDIR": str(RUN_DIR), "TMP": str(RUN_DIR), "TEMP": str(RUN_DIR)}
LOG = EVIDENCE / "commands.log"
COMMANDS = []
PASSED = []


def log(text):
    append_capped_log(LOG, text)


def fail(message):
    log(f"GATE FAILED: {message}")
    raise SystemExit(f"{message}; log {LOG}")


def run(*args, expect=0, cwd=None, timeout=1800, env=None, label=None):
    argv = [str(a) for a in args]
    cwd = Path(cwd) if cwd else ROOT
    log(f"$ {' '.join(argv)}  (cwd {cwd})")
    started = time.time()
    try:
        proc = subprocess.run(argv, cwd=cwd, env={**BASE_ENV, **(env or {})}, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired:
        fail(f"timeout after {timeout}s: {' '.join(argv)}")
    took = time.time() - started
    log(clip_output(proc.stdout))
    want = "nonzero" if expect is None else str(expect)
    log(f"exit {proc.returncode} (expected {want}) in {took:.1f}s [end of command]")
    if proc.returncode < 0:
        fail(f"terminated by signal {-proc.returncode}: {' '.join(argv)}")
    if (expect is None and proc.returncode == 0) or (expect is not None and proc.returncode != expect):
        fail(f"unexpected status {proc.returncode} (expected {want}): {' '.join(argv)}")
    COMMANDS.append({"label": label or argv[0], "argv": argv, "status": proc.returncode, "seconds": round(took, 1)})
    return proc


def tool(name):
    path = shutil.which(name, path=BASE_ENV.get("PATH"))
    if path is None:
        fail(f"missing required tool: {name}")
    return path


LEAN = "lean"


def resolve_lean():
    """First `lean` that actually runs: the mise-pinned one, then PATH entries."""
    candidates = []
    mise = shutil.which("mise", path=BASE_ENV.get("PATH"))
    if mise:
        p = subprocess.run([mise, "which", "lean"], cwd=ROOT, env=BASE_ENV, text=True, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL)
        if p.returncode == 0 and p.stdout.strip():
            candidates.append(p.stdout.strip())
    for d in BASE_ENV.get("PATH", "").split(os.pathsep):
        c = Path(d) / "lean"
        if d and c.is_file() and os.access(c, os.X_OK):
            candidates.append(str(c))
    tried = []
    for c in dict.fromkeys(candidates):
        p = subprocess.run([c, "--version"], cwd=ROOT, env=BASE_ENV, text=True, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT)
        tried.append(f"{c}: exit {p.returncode}: {p.stdout.strip()}")
        if p.returncode == 0:
            return c
    fail("no working lean (install the mise pin: `mise install`): " + " | ".join(tried or ["none on PATH"]))


def preflight():
    global LEAN
    if sys.platform != "darwin":
        fail("macOS is required")
    LEAN = resolve_lean()
    for t in ("odin", "otool", "quint"):
        log(f"tool {t}: {tool(t)}")
    run("quint", "--version", label="quint version")
    log(f"tool lean: {LEAN}")
    ver = run("odin", "version").stdout
    if "dev-2026-12" not in ver:
        fail(f"Odin dev-2026-12 is required, found {ver.strip()}")
    if not RAVEN.is_file() or not os.access(RAVEN, os.X_OK):
        fail('missing bin/raven; build Raven first')
    run(LEAN, "--version")
    log(f"output {OUT}")


def test_names():
    names = []
    for f in sorted((ROOT / TESTS).glob("*_test.odin")):
        text = f.read_text()
        if not text.startswith("#+test\n"):
            fail(f"{f.name}: test sources must start with #+test")
        names += re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", text)
    attrs = sum(f.read_text().count("@(test)") for f in (ROOT / TESTS).glob("*_test.odin"))
    if not names or len(names) != len(set(names)) or attrs != len(names):
        fail("test names missing, duplicated or unrecognized")
    for need in SWEEP_TESTS:
        if need not in names:
            fail(f"missing allocation sweep test {need}")
    return names


def theorem_names(path):
    text = re.sub(r"/-.*?-/", "", Path(path).read_text(), flags=re.S)
    text = re.sub(r"--[^\n]*", "", text)
    if re.search(r"\bsorry\b|\badmit\b|^\s*axiom\s|native_decide", text, re.M):
        fail(f"{path}: sorry, admit, axiom or native_decide")
    names = re.findall(r"^\s*theorem\s+([A-Za-z_][\w.']*)", text, re.M)
    if not names or len(names) != len(set(names)):
        fail(f"{path}: no theorems or duplicates")
    return names


def lean_env(src_dir, olean, outdir):
    olean.mkdir(parents=True, exist_ok=True)
    outdir.mkdir(parents=True, exist_ok=True)
    return {"RAVEN_TOOL_LEAN": LEAN, "RAVEN_LEAN_SRC": str(src_dir), "RAVEN_LEAN_OLEAN": str(olean),
            "RAVEN_LEAN_OUT": str(outdir), "LEAN_PATH": str(olean)}


def lean_and_vectors():
    verified = TESTS / "proofs/Verified.lean"
    names = theorem_names(verified)
    src = (ROOT / verified).resolve()
    env = lean_env(src.parent, OUT / "lean/olean", OUT / "lean/out")
    formal_part.proved(verified)
    olean = Path(env["LEAN_PATH"])
    run(LEAN, f"--root={ROOT / TESTS / 'proofs'}", "-DwarningAsError=true", "-o", olean / "Verified.olean", verified,
        env=env, label="lean olean")
    audit = OUT / "lean/Axioms.lean"
    audit.write_text("import Verified\n" + "".join(f"#print axioms Emaki.FileEditor.{n}\n" for n in names))
    out = run(LEAN, audit, env=env, label="lean axioms").stdout
    reports = re.findall(r"'(Emaki\.FileEditor\.[\w.']+)' (does not depend on any axioms|depends on axioms: \[([^\]]*)\])", out)
    if {r[0].removeprefix("Emaki.FileEditor.") for r in reports} != set(names):
        fail("axiom report does not cover exactly the named theorems")
    for name, _, axs in reports:
        used = {a.strip() for a in axs.split(",") if a.strip()}
        if not used <= ALLOWED_AXIOMS:
            fail(f"{name} depends on {sorted(used - ALLOWED_AXIOMS)}")
    log(f"lean: {len(names)} theorems audited")
    vec = run(LEAN, "--run", TESTS / "proofs/Oracle.lean", env=env, label="oracle vectors").stdout
    lines = [l for l in vec.splitlines() if l.split(" ", 1)[0] in ("discard", "auth", "ticket", "dirty", "finish")]
    families = collections.Counter(l.split(" ", 1)[0] for l in lines)
    if dict(families) != {"discard": 12, "auth": 64, "ticket": 96, "dirty": 16, "finish": 32} or len(lines) != len(vec.splitlines()):
        fail(f"vector output malformed or incomplete: {dict(families)}")
    if len(lines) != len(set(lines)):
        fail("duplicate oracle vectors")
    path = OUT / "vectors.txt"
    path.write_text("\n".join(lines) + "\n")
    PASSED.append("lean")
    return path


def finished(output, what, want):
    m = re.search(r"Finished (\d+) tests?", output)
    if not m or int(m.group(1)) != want:
        fail(f"{what}: ran {m.group(1) if m else 0} tests, expected {want}")
    if re.search(r"\d+ tests? failed", output) and "All tests were successful" not in output:
        fail(f"{what}: failures reported")
    if re.search(r"skipp", output, re.I):
        fail(f"{what}: skipped tests reported")


def odin_tests(vectors):
    names = test_names()
    run("odin", "check", PKG, "-vet", "-no-entry-point", COLL, label="check package")
    run("odin", "check", EXAMPLE, "-vet", COLL, label="check example")
    for mode, flags in MODES:
        proc = run("odin", "test", TESTS, "-vet", COLL, *flags, ONE, TRACK, FAIL_BAD, f"-out:{OUT}/tests-{mode}",
                   env={"FILE_EDITOR_VECTORS": str(vectors)}, label=f"tests {mode}")
        finished(proc.stdout, f"tests -o:{mode}", len(names))
        m = re.search(r"file_editor vectors: compared discard=(\d+) auth=(\d+) ticket=(\d+) dirty=(\d+) finish=(\d+)", proc.stdout)
        if not m or [int(x) for x in m.groups()] != [12, 64, 96, 16, 32]:
            fail(f"tests -o:{mode}: Lean vectors were not compared")
        log(f"tests -o:{mode}: {len(names)} tests; vectors {m.groups()}")
    PASSED.append("odin test")
    PASSED.append("allocation")


def example():
    for mode, flags in MODES:
        exe = OUT / f"example-{mode}"
        run("odin", "build", EXAMPLE, "-vet", COLL, *flags, f"-out:{exe}", label=f"build example {mode}")
        proc = run(exe, label=f"example {mode}")
        if "example: ok" not in proc.stdout or "example: leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"example -o:{mode}: missing success or clean tracking line")
        libs = run("otool", "-L", exe, label="otool").stdout.splitlines()
        deps = {l.strip().split(" ")[0] for l in libs[1:] if l.strip() and not l.startswith("exit")}
        deps = {d for d in deps if d.startswith("/")}
        if deps != {"/usr/lib/libSystem.B.dylib"}:
            fail(f"example links beyond libSystem: {sorted(deps)}")
    PASSED.append("example")


def private_api():
    """A consumer that names a private helper must not compile."""
    d = OUT / "private-api"
    d.mkdir()
    for name in ("rel_path", "publish_target", "probe_target", "install"):
        sub = d / name
        sub.mkdir()
        (sub / "main.odin").write_text(
            'package main\nimport fe "emaki:file_editor"\nmain :: proc() {\n\t_ = fe.%s\n}\n' % name)
        proc = run("odin", "check", sub, COLL, expect=None, label=f"private {name}")
        if "Error" not in proc.stdout or name not in proc.stdout:
            fail(f"private helper {name} was not rejected for the right reason")
    PASSED.append("private")


def deps():
    base = (sys.executable, "-B", DEPS)
    common = ("--collection", "emaki=odin", "--forbid-tests-under", "odin", "--forbid", "vendor/gekko",
              "--forbid", "vendor/raven", "--forbid", "odin/mac", "--forbid", "odin/metalview",
              "--forbid", "odin/gekko", "--forbid", "tests", "--forbid", "examples")
    lib = run(*base, PKG, *common, "--require", DOCUMENT_FILE, label="deps package")
    ex = run(*base, EXAMPLE, "--collection", "emaki=odin", "--forbid-tests-under", "odin", "--forbid", "vendor/gekko",
             "--forbid", "vendor/raven", "--forbid", "odin/mac", "--forbid", "tests", "--require", PKG,
             "--require", "odin/editor", label="deps example")
    for what, proc in (("package", lib), ("example", ex)):
        dirs = {l.strip() for l in proc.stdout.splitlines() if l.strip() and not l.startswith(("exit ", "$ "))}
        for need in ("odin/editor", "odin/document", "odin/highlight"):
            if need not in dirs:
                fail(f"deps {what}: expected owner package {need}, closure {sorted(dirs)}")
    run(*base, TESTS / "replay", "--collection", "emaki=odin", "--require", PKG, "--require", "odin/editor",
        label="deps replay")
    for f in sorted((ROOT / PKG).glob("*.odin")):
        text = f.read_text()
        for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', text, re.M):
            if imp.startswith(("base:", "core:")):
                if imp not in ("base:runtime", "core:c", "core:strings", "core:unicode/utf8"):
                    fail(f"{f.name}: unexpected core import {imp}")
            elif imp.split("/")[-1] not in ("document", "document_file", "editor", "highlight"):
                fail(f"{f.name}: import {imp} is outside the approved owner set")
        foreign = re.findall(r'^foreign import \w+ "([^"]+)"', text, re.M)
        if foreign and (f.name != "files_darwin.odin" or foreign != ["system:System"]):
            fail(f"{f.name}: unexpected foreign import {foreign}")
    PASSED.append("deps")


# ---------------------------------------------------------------------------
# Quint, Rust evaluation and strict ITF replay


def num(x):
    if isinstance(x, dict) and "#bigint" in x:
        return int(x["#bigint"])
    return x


def itf_states(path):
    doc = json.loads(Path(path).read_text())
    states = doc.get("states") if isinstance(doc, dict) else None
    if not isinstance(states, list) or not states:
        fail(f"{path}: no ITF states")
    return states


def tally(paths, what, exact_states=None):
    """Counts of transitions and witnesses beyond initialization. Init-only, truncated or unknown-op
    traces fail the gate."""
    c = collections.Counter()
    for p in paths:
        states = itf_states(p)
        if len(states) < 2:
            fail(f"{what}: {p} is init-only evidence")
        if exact_states is not None and len(states) != exact_states:
            fail(f"{what}: {p} has {len(states)} states, expected {exact_states}")
        if states[0].get("op") != "init":
            fail(f"{what}: {p} does not start with op init")
        c["traces"] += 1
        for st in states[1:]:
            op, s = st.get("op"), st.get("s")
            if op not in OPS or not isinstance(s, dict):
                fail(f"{what}: {p} has unknown operation {op!r}")
            c["steps"] += 1
            c["op:" + op] += 1
            kind, err = num(s["kind"]), num(s["err"])
            if kind == 2:
                c["veto"] += 1
                if err == 3:
                    c["veto_callback_failed"] += 1
            if kind == 5:
                c["pending"] += 1
            if err:
                c[f"err:{err}"] += 1
            if s["blocked"] is True:
                c["blocked"] += 1
                if op == "uncertain" and s["dirty"] is True and num(s["live"]) != num(s["disk"]):
                    c["blocked_with_newer_edits"] += 1
            if s["close"] is True:
                c["close_approved"] += 1
            if op == "finish" and kind == 0:
                c["finish_commit"] += 1
                if s["dirty"] is True:
                    c["finish_with_newer_edits"] += 1
            if op == "save" and kind == 0:
                c["save_commit"] += 1
            if op == "open" and kind == 0:
                c["open_commit"] += 1
            if op == "new" and kind == 0:
                c["new_commit"] += 1
    return c


def need(c, keys, what):
    missing = [k for k in keys if c[k] <= 0]
    if missing:
        fail(f"{what}: no witness for {missing}; counts {dict(c)}")
    log(f"{what}: {dict(sorted(c.items()))}")


def quint_and_replay():
    formal_part.modelled(QNT)
    directed = OUT / "itf-directed"
    directed.mkdir()
    proc = run("quint", "test", ROOT / QNT, "--backend", "rust", "--match", "Test$", f"--seed={SEED}",
               "--out-itf", f"{directed}/{{test}}.itf.json", label="quint test (rust)")
    got = sorted(p.name for p in directed.glob("*.itf.json"))
    want = sorted(f"{n}.itf.json" for n in DIRECTED)
    if got != want:
        fail(f"directed ITF set differs: got {got}, want {want}")
    if len(re.findall(r"\bok\b|✓|passing", proc.stdout)) == 0 or re.search(r"\bfail(ed|ing)\b", proc.stdout):
        fail("quint test did not report the directed cases as passing")
    dpaths = sorted(directed.glob("*.itf.json"))
    dt = tally(dpaths, "directed")
    need(dt, ["op:" + o for o in OPS] + ["veto", "veto_callback_failed", "pending", "err:1", "err:2", "err:5",
                                         "close_approved", "finish_commit", "finish_with_newer_edits",
                                         "save_commit", "open_commit", "new_commit", "err:6", "blocked",
                                         "blocked_with_newer_edits"], "directed witnesses")
    proc = run(RAVEN, "quint", "simulate", ROOT / QNT, "safe", "100", "40", SEED, cwd=ROOT, label="raven quint simulate")
    rpaths = reported_traces(proc.stdout, RAVEN_HOME, MANAGED_RUN, SEED, 100)
    if len(rpaths) != 100:
        fail(f"expected 100 randomized traces, found {len(rpaths)}")
    rt = tally(rpaths, "randomized", exact_states=41)
    signatures = {tuple((st["op"], num(st["iv"]), num(st["ich"]), st["ifc"], num(st["itk"])) for st in itf_states(p))
                  for p in rpaths}
    if len(signatures) < 95:
        fail(f"randomized traces are not diverse: {len(signatures)} distinct of 100")
    need(rt, ["op:" + o for o in OPS] + ["veto", "pending", "err:1", "err:2", "err:5", "close_approved",
                                         "finish_commit", "save_commit", "open_commit", "err:6", "blocked"],
         "randomized witnesses")
    all_paths = [str(p) for p in dpaths + rpaths]
    for mode, flags in MODES:
        exe = OUT / f"replay-{mode}"
        run("odin", "build", TESTS / "replay", *REPLAY_FLAGS, *flags, f"-out:{exe}", label=f"build replay {mode}")
        proc = run(exe, *all_paths, label=f"replay {mode}")
        if not re.search(rf"Replayed {len(all_paths)} traces \(file_editor\) leaks=0 bad_frees=0", proc.stdout):
            fail(f"replay -o:{mode}: not every trace replayed cleanly")
        negative_controls(exe, directed, mode)
    PASSED.append("quint")
    PASSED.append("replay")
    return directed


def step_of(doc, pick):
    for i, st in enumerate(doc["states"]):
        if i and pick(st):
            return i
    fail("no step matches the control witness")


def altered_control(exe, directed, mode, name, trace, pick, field, new, expect_diff):
    """Alter one expected observable of a real directed trace. The replay must reject it at that
    step with the precise field diff."""
    src = directed / trace
    doc = json.loads(src.read_text())
    idx = step_of(doc, pick)
    doc["states"][idx]["s"][field] = new
    path = OUT / f"controls-{mode}" / f"{name}.itf.json"
    path.parent.mkdir(exist_ok=True)
    path.write_text(json.dumps(doc))
    proc = run(exe, path, expect=1, label=f"control {name} {mode}")
    if f"step {idx} " not in proc.stdout or expect_diff not in proc.stdout:
        fail(f"control {name}: not rejected at step {idx} with {expect_diff!r}")


def negative_controls(exe, directed, mode):
    # Expected grant: the forbidden save of a changed file must not be reported as granted.
    altered_control(exe, directed, mode, "grant", "externalChangeTest.itf.json",
                    lambda st: st["op"] == "save" and num(st["s"]["err"]) == 2, "err", 0,
                    "field s.err: expected 0 actual 2")
    # Expected veto: a dirty open must not be reported as done.
    altered_control(exe, directed, mode, "veto", "dirtyVetoTest.itf.json",
                    lambda st: st["op"] == "open" and num(st["s"]["kind"]) == 2 and num(st["s"]["err"]) == 0,
                    "kind", 0, "field s.kind: expected 0 actual 2")
    # Expected baseline: a deferred save installs the captured snapshot, not the live text.
    altered_control(exe, directed, mode, "baseline", "deferredSaveTest.itf.json",
                    lambda st: st["op"] == "finish" and num(st["s"]["kind"]) == 0, "base", 3,
                    "field s.base: expected 3 actual 2")
    # Expected block: an unverified save blocks the binding although newer text is live.
    altered_control(exe, directed, mode, "block", "uncertainNewerEditTest.itf.json",
                    lambda st: st["op"] == "uncertain", "blocked", False,
                    "field s.blocked: expected false actual true")
    ctl = OUT / f"controls-{mode}"
    src = directed / "cleanOpenTest.itf.json"
    doc = json.loads(src.read_text())
    doc["states"][1]["op"] = "bogus"
    bogus = ctl / "unknown-op.itf.json"
    bogus.write_text(json.dumps(doc))
    proc = run(exe, bogus, expect=1, label=f"control unknown op {mode}")
    if "step 1" not in proc.stdout:
        fail("unknown operation was not rejected at step 1")
    doc = json.loads(src.read_text())
    del doc["states"][1]["s"]["gen"]
    malformed = ctl / "missing-field.itf.json"
    malformed.write_text(json.dumps(doc))
    proc = run(exe, malformed, expect=1, label=f"control malformed {mode}")
    if "step 1" not in proc.stdout:
        fail("a malformed step was not rejected at step 1")
    text = src.read_text()
    cut = ctl / "truncated.itf.json"
    cut.write_text(text[: len(text) * 6 // 10])
    run(exe, cut, expect=None, label=f"control truncated {mode}")


# ---------------------------------------------------------------------------
# Isolated mutation controls


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def make_tree(name):
    """Copy the packages that mutants can edit. Link the other dependencies."""
    tree = OUT / "mut" / name
    (tree / "odin").mkdir(parents=True)
    (tree / "tests").mkdir()
    for entry in sorted((ROOT / "odin").iterdir()):
        if entry.name not in {PKG.name, DOCUMENT_FILE.name}:
            (tree / "odin" / entry.name).symlink_to(entry)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    ignore = shutil.ignore_patterns("__pycache__")
    for package in (PKG, DOCUMENT_FILE):
        shutil.copytree(ROOT / package, tree / package, symlinks=True, ignore=ignore)
    shutil.copytree(ROOT / TESTS, tree / TESTS, symlinks=True, ignore=ignore)
    return tree


def edit_tree(tree, edits):
    for fname, old, new in edits:
        path = tree / fname
        text = path.read_text()
        if text.count(old) != 1:
            fail(f"mutation: expected exactly one site in {fname}: {old!r}")
        path.write_text(text.replace(old, new))


COMPILE_ERROR = re.compile(r"\(\d+:\d+\) (Syntax )?Error:")
UNRELATED = re.compile(r"(?i)\bleak|bad free|segmentation|panic|sigsegv|timed out|out of memory")

MUTATIONS = {
    # Weaken target matching: the identity of the destination is no longer compared.
    "target_identity": {
        "edits": [(DOCUMENT_FILE / "publish_darwin.odin", "|| !is_regular(st1) || ident_of(st1) != p.expected {",
                   "|| !is_regular(st1) || false {"),
                  (DOCUMENT_FILE / "publish_darwin.odin", "sys_fstat(fd, &st2) != 0 || ident_of(st2) != want {",
                   "sys_fstat(fd, &st2) != 0 || (ident_of(st2) != want && false) {")],
        "trace": "equalBytesReplacementTest.itf.json",
        "pick": lambda st: st["op"] == "save",
        "fields": ["field s.kind: expected 3 actual 0", "field s.err: expected 2 actual 0"],
    },
    # Skip the discard guard.
    "skip_discard": {
        "edits": [(PKG / "session.odin", "return !dirty || force || choice == .Accept", "return true")],
        "trace": "dirtyVetoTest.itf.json",
        "pick": lambda st: st["op"] == "open" and num(st["s"]["kind"]) == 2 and num(st["s"]["err"]) == 0,
        "fields": ["field s.kind: expected 2 actual 0"],
    },
    # Block the binding only while the live text is still the saved snapshot.
    "block_unedited_only": {
        "edits": [(PKG / "session.odin", "if werr == .Post_Publish && p.bound_dest {",
                   "if werr == .Post_Publish && p.bound_dest && ed.engine_text(s.engine) == p.data {")],
        "trace": "uncertainNewerEditTest.itf.json",
        "pick": lambda st: st["op"] == "uncertain",
        "fields": ["field s.blocked: expected true actual false"],
    },
    # Mark live text clean on completion instead of installing the captured snapshot.
    "live_clean": {
        "edits": [(PKG / "session.odin", "fresh, ferr := strings.clone(p.data, s.engine.allocator)",
                   "fresh, ferr := strings.clone(ed.engine_text(s.engine), s.engine.allocator)")],
        "trace": "deferredSaveTest.itf.json",
        "pick": lambda st: st["op"] == "finish" and num(st["s"]["kind"]) == 0,
        "fields": ["field s.base: expected 2 actual 3", "field s.dirty: expected true actual false"],
    },
}


def screen(out, what):
    if COMPILE_ERROR.search(out):
        fail(f"{what}: compilation error is not a targeted rejection")
    if UNRELATED.search(out):
        fail(f"{what}: unrelated failure (memory, crash or timeout)")


def build_and_replay(tree, exe, trace, expect):
    run("odin", "build", TESTS / "replay", *REPLAY_FLAGS, "-o:none", "-debug", f"-out:{exe}", cwd=tree,
        label=f"build replay {exe.name}")
    return run(exe, trace, cwd=tree, expect=expect, label=f"replay {exe.name}")


def mutation(name, spec, directed):
    trace = directed / spec["trace"]
    states = itf_states(trace)
    idx = next(i for i, st in enumerate(states) if i and spec["pick"](st))
    action = states[idx]["op"]
    tree = make_tree(name)
    originals = {f: (tree / f).read_bytes() for f, _, _ in spec["edits"]}
    before = {f: hashlib.sha256(b).hexdigest() for f, b in originals.items()}
    proc = build_and_replay(tree, OUT / f"mut-{name}-clean", trace, 0)
    if "Replayed 1 traces (file_editor) leaks=0 bad_frees=0" not in proc.stdout:
        fail(f"clean {name}: replay did not pass")
    edit_tree(tree, spec["edits"])
    proc = build_and_replay(tree, OUT / f"mut-{name}-mutant", trace, 1)
    screen(proc.stdout, f"mutant {name}")
    m = re.search(r"step (\d+) action (\w+)", proc.stdout)
    if not m or int(m.group(1)) != idx or m.group(2) != action:
        fail(f"mutant {name}: first mismatch {m.groups() if m else None}, expected action {action} at step {idx}")
    for want in spec["fields"]:
        if want not in proc.stdout:
            fail(f"mutant {name}: missing diff {want!r}")
    # Restore the original bytes and rerun the identical trace.
    for f, data in originals.items():
        (tree / f).write_bytes(data)
        if hashlib.sha256((tree / f).read_bytes()).hexdigest() != before[f]:
            fail(f"mutant {name}: restoration of {f} is not byte-identical")
        if digest(ROOT / f) != before[f]:
            fail(f"mutant {name}: the checkout copy of {f} changed")
    proc = build_and_replay(tree, OUT / f"mut-{name}-restored", trace, 0)
    if "Replayed 1 traces (file_editor) leaks=0 bad_frees=0" not in proc.stdout:
        fail(f"restored {name}: replay did not pass again")
    log(f"mutation {name}: rejected at step {idx} action {action}, restored and rerun clean")


def mutations(directed):
    for name, spec in MUTATIONS.items():
        mutation(name, spec, directed)
    PASSED.append("mutations")


def main():
    enabled = fault_controls.wanted("verify:file-editor", [(f"{name}-{i}", file, old)
                                      for name, spec in MUTATIONS.items()
                                      for i, (file, old, _) in enumerate(spec["edits"])])
    preflight()
    vectors = lean_and_vectors()
    odin_tests(vectors)
    example()
    private_api()
    deps()
    directed = quint_and_replay()
    if enabled:
        mutations(directed)
    expected = ["lean", "odin test", "allocation", "example", "private", "deps", "quint", "replay"] + (["mutations"] if enabled else [])
    if sorted(PASSED) != sorted(expected):
        fail(f"groups passed {PASSED}, expected {expected}")
    manifest = {"status": "complete", "passed": PASSED, "pending": [], "skipped": [] if enabled else ["mutations"], "seed": SEED,
                "log": str(LOG), "commands": len(COMMANDS)}
    log(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    main()
