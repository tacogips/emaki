"""Package-scoped gate for odin/document_view.

From the checkout root, with the pinned Raven executable already built (`mise run build:port-raven`):

    mise exec -- python -B odin/document_view/check.py

It never rebuilds Raven and never runs the repository-wide `mise run test`; run that separately.
Everything runs in the foreground in a fresh document-view-<nonce> in the Raven output directory. Each command's
argv, cwd, duration, expected and actual status and complete combined output go to
<out>/commands.log and a JSON manifest naming that absolute path is printed last. A missing tool, a
timeout, an unexpected status or an empty evidence set fails the gate.

Gate groups (the manifest lists a group in `passed` only after every check of it succeeded):
  lean         Raven Lean proofs, olean compile, axiom audit
  vectors      Oracle.lean vectors compared with the production helpers by `odin test`
  odin test    headless `odin test` in debug, plus speed in the release check, with -vet and memory tracking
  example      the external consumer in every selected mode, leaks=0, otool -L
  deps         production dependency closure of package and example, import audit
  quint        Raven/Quint typecheck, `quint test --backend rust` directed cases, `simulate` traces
  replay       the real Odin replay of every directed and randomized ITF, with negative controls
  mutations    seven isolated single-production mutations, each with a matching clean run
  darwin_oracle the Darwin child comparing the frame with rich_layout and the lasso/layout adapter
  allocation   the allocation fault sweeps (set_source, refresh/search, publish, controller growth)

The status is `complete` only when every group passed; there is no `pending` list to hide behind.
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
PKG = Path("odin/document_view")
RAVEN = raven_home.raven()
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TRACK = "-define:ODIN_TEST_TRACK_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
COLL = "-collection:emaki=odin"
MODES = check_modes.select(("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
QNT = PKG / "document_view.qnt"
SEED = "20261216"
DIRECTED = [
    "updateTest", "sameInputRepublishTest", "layoutMismatchTest", "publishRecoveryTest", "staleSelectionTest",
    "obsoleteRetryTest", "timeoutTest", "escapeFreshTest", "replaceTest", "generationTest",
    "invalidPolygonTest", "invalidateTest", "probeTest", "richClearTest", "obsoleteRefreshTest", "searchTest",
]
OPS = ["publish", "start", "move", "release", "retry", "tick", "escape", "replace", "invalidate", "probe",
       "refresh", "search", "measure"]
FAULT_TESTS = [
    "fault_sweep_set_source", "fault_sweep_refresh_and_search_keep_the_old_generation",
    "fault_sweep_publish_leaves_no_frame_and_retries", "controller_growth_and_extraction_fault_sweep",
    "fault_sweep_init", "fault_sweep_rich_source", "fault_sweep_refresh_preserves_committed_state",
    "controller_pending_extraction_fault_sweep",
]
REPLAY_FLAGS = ("-vet", "-vet-packages:main", COLL)

sys.path.insert(0, str(ROOT / "scripts"))
from checkout_simulation import append_capped_log, clip_output, managed_entry, prepared_home, reported_traces

# Keep every simulation and its synchronous consumers in one Raven-owned run.
if os.environ.get("EMAKI_GATE_MANAGED") != "1":
    raise SystemExit(managed_entry(ROOT, [sys.executable, "-B", __file__, *sys.argv[1:]], "document-view-", emit_verdict=True))
RAVEN_HOME = prepared_home(ROOT)
MANAGED_RUN = Path(os.environ["RAVEN_RUN_DIR"])

HOME_ENV = dict(os.environ)
EVIDENCE = Path(os.environ["EMAKI_GATE_EVIDENCE"])
(EVIDENCE / "run-path").write_text(str(MANAGED_RUN))
OUT = Path(tempfile.mkdtemp(prefix="document-view-", dir=MANAGED_RUN)).resolve()
(OUT / "build").mkdir()
_root = subprocess.run([sys.executable, "-B", "scripts/odin_paths.py"], check=True, text=True,
                       stdout=subprocess.PIPE, env={**HOME_ENV, "ODIN_BUILD_ROOT": str(OUT / "build")}).stdout.strip()
Path(_root).mkdir(parents=True, exist_ok=True)
RUN_DIR = Path(tempfile.mkdtemp(prefix="run.", dir=_root)).resolve()
BASE_ENV = {**HOME_ENV, "TMPDIR": str(RUN_DIR), "TMP": str(RUN_DIR), "TEMP": str(RUN_DIR)}
LOG = EVIDENCE / "commands.log"
COMMANDS = []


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
    if isinstance(expect, tuple):
        if proc.returncode not in expect:
            fail(f"unexpected status {proc.returncode} (expected one of {expect}): {' '.join(argv)}")
    elif (expect is None and proc.returncode == 0) or (expect is not None and proc.returncode != expect):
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
    """First `lean` that actually runs: the mise-pinned one, then PATH entries (an elan shim without a
    default toolchain is skipped instead of being trusted just because it exists)."""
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
    for f in sorted((ROOT / PKG).glob("*_test.odin")):
        text = f.read_text()
        if not text.startswith("#+test\n"):
            fail(f"{f.name}: test sources must start with #+test")
        names += re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", text)
    attrs = sum(f.read_text().count("@(test)") for f in (ROOT / PKG).glob("*_test.odin"))
    if not names or len(names) != len(set(names)) or attrs != len(names):
        fail("test names missing, duplicated or unrecognized")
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
    verified = PKG / "proofs/Verified.lean"
    names = theorem_names(verified)
    src = (ROOT / verified).resolve()
    env = lean_env(src.parent, OUT / "lean/olean", OUT / "lean/out")
    formal_part.proved(verified, report=log)
    olean = Path(env["LEAN_PATH"])
    run(LEAN, f"--root={ROOT / PKG / 'proofs'}", "-DwarningAsError=true", "-o", olean / "Verified.olean", verified,
        env=env, label="lean olean")
    audit = OUT / "lean/Axioms.lean"
    audit.write_text("import Verified\n" + "".join(f"#print axioms Emaki.DocumentView.{n}\n" for n in names))
    out = run(LEAN, audit, env=env, label="lean axioms").stdout
    reports = re.findall(r"'(Emaki\.DocumentView\.[\w.']+)' (does not depend on any axioms|depends on axioms: \[([^\]]*)\])", out)
    if {r[0].removeprefix("Emaki.DocumentView.") for r in reports} != set(names):
        fail("axiom report does not cover exactly the named theorems")
    for name, _, axs in reports:
        used = {a.strip() for a in axs.split(",") if a.strip()}
        if not used <= ALLOWED_AXIOMS:
            fail(f"{name} depends on {sorted(used - ALLOWED_AXIOMS)}")
    log(f"lean: {len(names)} theorems audited")
    vec = run(LEAN, "--run", PKG / "proofs/Oracle.lean", env=env, label="oracle vectors").stdout
    lines = [l for l in vec.splitlines() if l.split(" ", 1)[0] in ("extend", "localize", "anchor")]
    families = {l.split(" ", 1)[0] for l in lines}
    if families != {"extend", "localize", "anchor"} or len(lines) != len(vec.splitlines()):
        fail(f"vector output malformed or incomplete: {sorted(families)}")
    if len(lines) != len(set(lines)):
        fail("duplicate oracle vectors")
    path = OUT / "vectors.txt"
    path.write_text("\n".join(lines) + "\n")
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
    run("odin", "check", PKG, "-vet", "-no-entry-point", label="check package")
    run("odin", "check", PKG / "example", "-vet", COLL, label="check example")
    for mode, flags in MODES:
        binary = OUT / f"tests-{mode}"
        run("odin", "build", PKG, "-build-mode:test", "-vet", COLL, *flags, ONE, TRACK, FAIL_BAD,
            f"-out:{binary}", label=f"build tests {mode}")
        proc = run(binary, env={"DOCUMENT_VIEW_VECTORS": str(vectors)}, label=f"tests {mode}")
        finished(proc.stdout, f"tests -o:{mode}", len(names))
        m = re.search(r"document_view vectors: compared extend=(\d+) localize=(\d+) anchor=(\d+)", proc.stdout)
        if not m or not all(int(x) > 0 for x in m.groups()):
            fail(f"tests -o:{mode}: Lean vectors were not compared")
        log(f"tests -o:{mode}: {len(names)} tests; vectors {m.groups()}")


def example():
    for mode, flags in MODES:
        exe = OUT / f"example-{mode}"
        run("odin", "build", PKG / "example", "-vet", COLL, *flags, f"-out:{exe}", label=f"build example {mode}")
        proc = run(exe, label=f"example {mode}")
        if "example: ok" not in proc.stdout or "example: leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"example -o:{mode}: missing success or clean tracking line")
        libs = run("otool", "-L", exe, label="otool").stdout.splitlines()
        deps = {l.strip().split(" ")[0] for l in libs[1:] if l.strip() and not l.startswith("exit")}
        deps = {d for d in deps if d.startswith("/")}
        if deps != {"/usr/lib/libSystem.B.dylib"}:
            fail(f"example links beyond libSystem: {sorted(deps)}")


def deps():
    base = (sys.executable, "-B", DEPS)
    common = ("--collection", "emaki=odin", "--forbid-tests-under", "odin", "--forbid", "vendor/gekko",
              "--forbid", "vendor/raven", "--forbid", "odin/rich_layout", "--forbid", "odin/lasso/layout",
              "--forbid", "odin/metalview")
    lib = run(*base, PKG, *common, "--forbid", PKG / "example", "--forbid", PKG / "replay", "--forbid",
              PKG / "darwin_oracle", label="deps package")
    ex = run(*base, PKG / "example", *common, "--require", PKG, label="deps example")
    for what, proc in (("package", lib), ("example", ex)):
        dirs = {l.strip() for l in proc.stdout.splitlines() if l.strip() and not l.startswith(("exit ", "$ "))}
        for need in ("odin/stream", "odin/editor", "odin/rich", "odin/decor", "odin/lasso"):
            if need not in dirs:
                fail(f"deps {what}: expected owner package {need}, closure {sorted(dirs)}")
    # The production package imports only repository owners and base/core, never test or Darwin code.
    for f in sorted((ROOT / PKG).glob("*.odin")):
        if f.name.endswith("_test.odin"):
            continue
        for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', f.read_text(), re.M):
            if not imp.startswith(("base:", "core:", "../")):
                fail(f"{f.name}: unexpected production import {imp}")
            if imp.startswith("../") and imp.split("/")[1] not in (
                    "decor", "document", "editor", "heightmap", "highlight", "lasso", "rich", "stream"):
                fail(f"{f.name}: import {imp} is outside the approved owner set")


def allocation():
    names = ",".join(f"document_view.{n}" for n in FAULT_TESTS)
    for mode, _ in MODES:
        proc = run(OUT / f"tests-{mode}", f"-tests:{names}", label=f"fault sweeps {mode}")
        finished(proc.stdout, f"fault sweeps -o:{mode}", len(FAULT_TESTS))
    sweeps = (ROOT / PKG / "controller_fault_test.odin").read_text()
    for need_text in ("start_oom > 0", "release_oom > 0", "retry_oom > 0", "tick_oom > 0"):
        if need_text not in sweeps:
            fail(f"controller fault sweeps must assert {need_text} (failures were injected)")


def darwin_oracle():
    child = PKG / "darwin_oracle"
    text = (ROOT / child / "oracle.odin").read_text()
    for need in ('"../../rich_layout"', '"../../lasso/layout"'):
        if need not in text:
            fail(f"darwin_oracle/oracle.odin must import {need}")
    if not (ROOT / child / "oracle_test.odin").read_text().startswith("#+test\n"):
        fail("darwin_oracle/oracle_test.odin must start with #+test")
    for f in ("oracle.odin", "oracle_test.odin"):
        if "#+build darwin\n" not in (ROOT / child / f).read_text():
            fail(f"darwin_oracle/{f} must carry #+build darwin")
    for mode, flags in MODES:
        proc = run("odin", "test", child, "-vet", COLL, *flags, ONE, TRACK, FAIL_BAD, f"-out:{OUT}/oracle-{mode}",
                   label=f"oracle {mode}")
        finished(proc.stdout, f"darwin_oracle -o:{mode}", 7)
    base = (sys.executable, "-B", DEPS)
    proc = run(*base, child, "--collection", "emaki=odin", "--forbid-tests-under", PKG, "--require",
               "odin/rich_layout", "--require", "odin/lasso/layout", "--require", PKG, label="deps oracle")
    dirs = {l.strip() for l in proc.stdout.splitlines()}
    if "odin/rich_layout" not in dirs or "odin/lasso/layout" not in dirs:
        fail(f"darwin_oracle closure lacks the real layout packages: {sorted(dirs)}")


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
        prev = states[0]["s"]
        for st in states[1:]:
            op, s = st.get("op"), st.get("s")
            if op not in OPS or not isinstance(s, dict):
                fail(f"{what}: {p} has unknown operation {op!r}")
            c["steps"] += 1
            c["op:" + op] += 1
            if op == "refresh" and num(s["gen"]) > num(prev["gen"]):
                c["refresh_commit"] += 1
            if op == "search" and num(s["gen"]) > num(prev["gen"]):
                c["search_commit"] += 1
            if op == "search" and num(s["hits"]) == 1:
                c["search_hit"] += 1
            if op == "replace":
                c[f"replace_src:{num(st['iarg'])}"] += 1
                if num(prev["qid"]) != 0 and num(s["qid"]) == 0:
                    c["replace_clears_query"] += 1
                if num(prev["rm"]) == 1 and num(s["rm"]) == 0:
                    c["rich_marks_disappear"] += 1
            if num(s["rm"]) == 1:
                c["rich_marks"] += 1
            if num(s["evk"]) == 1 and [num(x) for x in s["evmedia"]] == [43]:
                c["emit_media_43"] += 1
            prev = s
            evk, why, err = num(s["evk"]), num(s["evwhy"]), num(s["err"])
            if evk == 1:
                c["emit"] += 1
            if evk == 2:
                c[f"cancel:{why}"] += 1
            if err:
                c[f"err:{err}"] += 1
            if op == "publish" and num(s["rout"]) > 0:
                c["publish_ok"] += 1
            if s["pf"] is True:
                c["frame_present"] += 1
            if op == "release" and num(s["phase"]) == 2:
                c["pending_release"] += 1
            if op in ("retry", "tick") and num(st["itok"]) == 1:
                c["obsolete_token"] += 1
            if op == "replace" and evk == 2:
                c["replace_cancel"] += 1
    return c


def need(c, keys, what):
    missing = [k for k in keys if c[k] <= 0]
    if missing:
        fail(f"{what}: no witness for {missing}; counts {dict(c)}")
    log(f"{what}: {dict(sorted(c.items()))}")


def quint_and_replay():
    run(RAVEN, "quint", "check", ROOT / QNT, label="raven quint check")
    run("quint", "typecheck", ROOT / QNT, label="quint typecheck")
    # Directed cases on the Rust evaluator, one ITF per named run.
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
    need(dt, ["op:" + o for o in OPS] + ["emit", "cancel:1", "cancel:2", "cancel:3", "err:1", "err:2", "err:3",
                                         "publish_ok", "frame_present", "pending_release", "obsolete_token",
                                         "replace_cancel", "err:4", "refresh_commit", "search_commit", "search_hit",
                                         "replace_src:1", "replace_src:2", "replace_clears_query",
                                         "rich_marks_disappear", "rich_marks", "emit_media_43"],
         "directed witnesses")
    # Seeded randomized traces: 100 traces of 41 states in the managed checkout run.
    proc = run(RAVEN, "quint", "simulate", ROOT / QNT, "safe", "100", "40", SEED, cwd=ROOT, label="raven quint simulate")
    rpaths = reported_traces(proc.stdout, RAVEN_HOME, MANAGED_RUN, SEED, 100)
    if len(rpaths) != 100:
        fail(f"expected 100 randomized traces, found {len(rpaths)}")
    rt = tally(rpaths, "randomized", exact_states=41)
    signatures = {tuple((st["op"], num(st["itr"]), num(st["iser"]), num(st["ipass"]), num(st["ipr"]), num(st["ips"]))
                        for st in itf_states(p)) for p in rpaths}
    if len(signatures) < 95:
        fail(f"randomized traces are not diverse: {len(signatures)} distinct of 100")
    need(rt, ["op:" + o for o in OPS] + ["publish_ok", "frame_present", "pending_release", "err:1", "err:2",
                                         "refresh_commit", "search_commit"],
         "randomized witnesses")
    all_paths = [str(p) for p in dpaths + rpaths]
    for mode, flags in MODES:
        exe = OUT / f"replay-{mode}"
        run("odin", "build", PKG / "replay", *REPLAY_FLAGS, *flags, f"-out:{exe}", label=f"build replay {mode}")
        proc = run(exe, *all_paths, label=f"replay {mode}")
        m = re.search(rf"Replayed {len(all_paths)} traces \(document_view\) leaks=0 bad_frees=0", proc.stdout)
        if not m:
            fail(f"replay -o:{mode}: not every trace replayed cleanly")
        negative_controls(exe, directed, mode)
    return directed


def negative_controls(exe, directed, mode):
    """The replay must reject altered expectations, unknown operations and truncated files; each control is a
    copy of a real directed trace."""
    src = directed / "staleSelectionTest.itf.json"
    ctl = OUT / f"controls-{mode}"
    ctl.mkdir()
    doc = json.loads(src.read_text())
    emit_at = next(i for i, st in enumerate(doc["states"]) if i and num(st["s"]["evk"]) == 1)
    doc["states"][emit_at]["s"]["evk"] = 0
    altered = ctl / "altered-evk.itf.json"
    altered.write_text(json.dumps(doc))
    proc = run(exe, altered, expect=1, label=f"control altered {mode}")
    if f"step {emit_at}" not in proc.stdout or "field s.evk: expected 0 actual 1" not in proc.stdout:
        fail("altered expectation was not rejected at its step with the precise field diff")
    doc = json.loads(src.read_text())
    doc["states"][1]["op"] = "bogus"
    bogus = ctl / "unknown-op.itf.json"
    bogus.write_text(json.dumps(doc))
    proc = run(exe, bogus, expect=1, label=f"control unknown op {mode}")
    if "step 1" not in proc.stdout:
        fail("unknown operation was not rejected at step 1")
    text = src.read_text()
    cut = ctl / "truncated.itf.json"
    cut.write_text(text[: len(text) * 6 // 10])
    run(exe, cut, expect=None, label=f"control truncated {mode}")


# ---------------------------------------------------------------------------
# Isolated mutation controls


def make_tree(name, edits=()):
    """A private checkout-shaped tree: symlinks to the sibling packages and vendor, a real copy of this
    package with the given single-site edits."""
    tree = OUT / "mut" / name
    (tree / "odin").mkdir(parents=True)
    for entry in sorted((ROOT / "odin").iterdir()):
        if entry.name != PKG.name:
            (tree / "odin" / entry.name).symlink_to(entry)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    shutil.copytree(ROOT / PKG, tree / PKG, symlinks=True, ignore=shutil.ignore_patterns("__pycache__"))
    for fname, old, new in edits:
        path = tree / PKG / fname
        text = path.read_text()
        if old is None:
            path.write_text(text + new)
            continue
        if text.count(old) != 1:
            fail(f"mutation {name}: expected exactly one site in {fname}")
        path.write_text(text.replace(old, new))
    return tree


COMPILE_ERROR = re.compile(r"\(\d+:\d+\) (Syntax )?Error:")
UNRELATED = re.compile(r"(?i)\bleak|bad free|segmentation|panic|sigsegv|timed out|out of memory")


def line_of(path, needle):
    for i, l in enumerate((ROOT / path).read_text().splitlines(), 1):
        if needle in l:
            return i
    fail(f"{path}: no line containing {needle!r}")


MUTATIONS = {
    "separator": [("model.odin", "sep: uint = 1 if has_prev else 0", "sep: uint = 0")],
    "clamp": [("model.odin", "r := min(rel, count - 1)", "r := rel")],
    "false_bold": [("styles.odin", "st.weight = decor.Font_Weight.Bold if sp.bold.value else decor.Font_Weight.Normal",
                    "if sp.bold.value {\n\t\t\t\tst.weight = decor.Font_Weight.Bold\n\t\t\t}")],
    "composing": [("snapshot.odin", "return run.composing || run.from == run.to", "return run.from == run.to")],
    "text_revision": [
        ("snapshot.odin", "if !ok || canon(lv) != s.pair.live {",
         "if !ok || mut_untexted(canon(lv)) != mut_untexted(s.pair.live) {"),
        ("snapshot.odin", None,
         "\n@(private)\nmut_untexted :: proc(l: Live) -> Live {\n\tc := l\n\tc.text_revision = 0\n\treturn c\n}\n")],
    "retry_token": [("snapshot.odin",
                     "retry :: proc(v: ^View, token: u64, live: Maybe(Live)) -> (ev: lasso.Event, err: Error) {\n"
                     "\ts, gerr := bound(v)\n\tif gerr != .None {\n\t\treturn {}, gerr\n\t}\n",
                     "retry :: proc(v: ^View, incoming: u64, live: Maybe(Live)) -> (ev: lasso.Event, err: Error) {\n"
                     "\ts, gerr := bound(v)\n\tif gerr != .None {\n\t\treturn {}, gerr\n\t}\n"
                     "\t_ = incoming\n\ttoken := lasso.controller_token(&s.ctl)\n")],
    # An equal producer version must be a no-op, not Obsolete.
    "refresh_equal": [("view.odin", "if version < s.version {", "if version <= s.version {")],
}


def single_test(tree, test, vectors, label):
    out = OUT / f"mutbin-{label}"
    return dict(args=("odin", "test", PKG, "-vet", COLL, "-o:none", "-debug", ONE, TRACK, FAIL_BAD,
                      f"-define:ODIN_TEST_NAMES=document_view.{test}", f"-out:{out}"),
                cwd=tree, env={"DOCUMENT_VIEW_VECTORS": str(vectors)})


def screen(out, what):
    if COMPILE_ERROR.search(out):
        fail(f"{what}: compilation error is not a targeted rejection")
    if UNRELATED.search(out):
        fail(f"{what}: unrelated failure (memory, crash or timeout)")


def mutation_native(name, test, vectors, pin_file, pin_text, extra=()):
    clean = make_tree(f"{name}-clean")
    c = single_test(clean, test, vectors, f"{name}-clean")
    proc = run(*c["args"], cwd=c["cwd"], env=c["env"], label=f"clean {name}")
    finished(proc.stdout, f"clean {name}", 1)
    mutant = make_tree(name, MUTATIONS[name])
    m = single_test(mutant, test, vectors, name)
    proc = run(*m["args"], cwd=m["cwd"], env=m["env"], expect=None, label=f"mutant {name}")
    out = proc.stdout
    screen(out, f"mutant {name}")
    if not re.search(r"Finished 1 tests?", out):
        fail(f"mutant {name}: the single targeted test did not run to completion")
    if pin_file:
        line = line_of(pin_file, pin_text)
        if not re.search(rf"{re.escape(Path(pin_file).name)}:{line}:", out):
            fail(f"mutant {name}: first failure is not at {pin_file}:{line}")
    for want in extra:
        if want not in out:
            fail(f"mutant {name}: missing witness {want!r}")
    log(f"mutation {name}: rejected as required")


def pinned_vector(vectors, pattern):
    for l in vectors.read_text().splitlines():
        if re.fullmatch(pattern, l):
            return l
    fail(f"no vector matches {pattern}")


def mutation_replay(name, directed, trace, pick, want_fields):
    states = itf_states(directed / trace)
    idx = next(i for i, st in enumerate(states) if i and pick(st))
    action = states[idx]["op"]
    trace_path = directed / trace
    results = {}
    for which, edits in (("clean", ()), ("mutant", MUTATIONS[name])):
        tree = make_tree(f"{name}-{which}", edits)
        exe = OUT / f"mutbin-{name}-{which}"
        run("odin", "build", PKG / "replay", *REPLAY_FLAGS, "-o:none", "-debug", f"-out:{exe}", cwd=tree,
            label=f"build replay {name} {which}")
        if which == "clean":
            proc = run(exe, trace_path, cwd=tree, label=f"clean {name}")
            if "Replayed 1 traces (document_view) leaks=0 bad_frees=0" not in proc.stdout:
                fail(f"clean {name}: replay did not pass")
        else:
            proc = run(exe, trace_path, cwd=tree, expect=1, label=f"mutant {name}")
            results = proc.stdout
    screen(results, f"mutant {name}")
    m = re.search(r"step (\d+) action (\w+)", results)
    if not m or int(m.group(1)) != idx or m.group(2) != action:
        fail(f"mutant {name}: first mismatch {m.groups() if m else None}, expected action {action} at step {idx}")
    for want in want_fields:
        if want not in results:
            fail(f"mutant {name}: missing diff {want!r}")
    log(f"mutation {name}: rejected at step {m.group(1)} action {action}")


def mutations(vectors, directed):
    sep = pinned_vector(vectors, r"extend 2 \d+ 1 \d+ \d+ \d+ 1 3 \d+ \d+ \d+")
    mutation_native("separator", "lean_vectors_match_production_helpers", vectors, None, None,
                    extra=[f"extend mismatch: {sep}"])
    clamp = pinned_vector(vectors, r"anchor 0 1 4 2 3 \d+ 10 \d+ 5")
    mutation_native("clamp", "lean_vectors_match_production_helpers", vectors, None, None,
                    extra=[f"anchor mismatch: {clamp}"])
    mutation_native("false_bold", "false_fonts_default_ink_and_absent_stay_absent", vectors,
                    PKG / "styles_test.odin", "testing.expect(t, wok)")
    mutation_native("composing", "composing_empty_and_clipped_out_runs_are_skipped", vectors,
                    PKG / "snapshot_test.odin", "testing.expect_value(t, len(fr.targets), 3)")
    mutation_replay("text_revision", directed, "staleSelectionTest.itf.json", lambda st: st["op"] == "release",
                    ["field s.pf: expected false actual true", "field s.evk: expected 0 actual 1"])
    mutation_replay("retry_token", directed, "obsoleteRetryTest.itf.json",
                    lambda st: st["op"] == "retry" and num(st["itok"]) == 1,
                    ["field s.evk: expected 0 actual 1"])
    # the equal-version refresh (frame still published, so not the first refresh) must stay a no-op
    mutation_replay("refresh_equal", directed, "obsoleteRefreshTest.itf.json",
                    lambda st: st["op"] == "refresh" and num(st["iarg"]) == 2 and st["s"]["pf"] is True,
                    ["field s.err: expected 0 actual 1"])


def main():
    enabled = fault_controls.wanted("verify:document-view", [(f"{name}-{i}", PKG / rel, old)
                                      for name, edits in MUTATIONS.items()
                                      for i, (rel, old, _) in enumerate(edits) if old is not None], report=log)
    preflight()
    vectors = lean_and_vectors()
    odin_tests(vectors)
    example()
    deps()
    directed = quint_and_replay()
    if enabled:
        mutations(vectors, directed)
    darwin_oracle()
    allocation()
    passed = ["lean", "vectors", "odin test", "example", "deps", "quint", "replay"]
    if enabled:
        passed.append("mutations")
    passed.extend(["darwin_oracle", "allocation"])
    manifest = {"status": "complete", "passed": passed, "pending": [],
                "skipped": [] if enabled else ["mutations"], "seed": SEED,
                "log": str(LOG), "commands": len(COMMANDS)}
    (EVIDENCE / "verdict.json").write_text(json.dumps(manifest))


if __name__ == "__main__":
    main()
