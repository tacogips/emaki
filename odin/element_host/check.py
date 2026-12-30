"""Package-scoped gate for odin/element_host.

From the checkout root, with the pinned Raven executable already built (`mise run build:port-raven`):

    mise exec -- python -B odin/element_host/check.py

It never rebuilds Raven and never runs the repository-wide `mise run test`; run that separately.
Everything runs in the foreground in a fresh element-host-<nonce> in the Raven output directory. Each command's
argv, cwd, duration, expected and actual status and complete combined output go to
<out>/commands.log, mirrored to stdout, and a JSON manifest naming that absolute path is printed
last. A missing tool, a timeout, an unexpected status or an empty evidence set fails the gate.

Gate groups (the manifest lists a group in `passed` only after every check of it succeeded):
  lean              Raven Lean proofs, olean compile, axiom audit
  vectors           Oracle.lean vectors compared with production by `odin test`
  odin test         headless `odin test` in -o:none -debug (and -o:speed in the release check) with -vet and memory tracking
  example           the headless consumer in every selected mode, leaks=0, otool -L
  deps              production dependency closure of package, example and host_integration
  quint             Raven/Quint typecheck, `quint test --backend rust` directed runs, `simulate` traces
  replay            the real Odin replay of every directed and randomized ITF, with negative controls
  mutations         six isolated single-production mutations, each with a matching clean run
  host_integration  the Darwin executable: real PDF pixels at 1x and 2x and rich_layout anchor placement
  allocation        the allocation fault sweeps and the retained-byte accounting

`--diagnose` runs every group even after a failure, prints what failed and why, and always ends
with status `incomplete`. It exists to give the implementation step specific diagnostics; only a
run without it can report `complete`.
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
PKG = Path("odin/element_host")
RAVEN = raven_home.raven()
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TRACK = "-define:ODIN_TEST_TRACK_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
COLL = "-collection:emaki=odin"
MODES = check_modes.select(("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
LEAN_NS = "Emaki.ElementHost"
QNT = PKG / "host.qnt"
SEED = "20261216"
DIAGNOSE = "--diagnose" in sys.argv[1:]

# Named directed Quint runs required by design.md (alias routing and missing kind, two-host
# isolation, release/reopen with stale operations, lower/future revisions, payload change, hidden
# undo, empty reset, failures and retries, 17 mounted deletions, restoration with eviction).
REQUIRED_DIRECTED = [
    "aliasRoutingTest", "twoHostIsolationTest", "releaseReopenTest", "revisionOrderTest",
    "payloadChangeTest", "hiddenUndoTest", "emptyResetTest", "failureRetryTest",
    "seventeenDeletionsTest", "restoreEvictTest", "duplicateReportTest",
]
FAULT_TESTS = [
    "fault_sweep_registry_open_and_report", "fault_sweep_pdf_mount_draw_and_crop",
    "fault_sweep_markdown_conversion", "fault_sweep_request_allocator_never_leaks_on_cancelled_or_failed_results",
    "retained_bytes_shrink_to_current_data_and_tombstones_are_bounded",
    "every_acquired_mount_has_one_eventual_release_across_failure_paths",
]
SWEEP_NAMES = ("registry", "pdf", "markdown")
REPLAY_FLAGS = ("-vet", "-vet-packages:main", COLL)
INTEGRATION_MARKERS = (
    "host_integration: ok", "host_integration: leaks=0 bad_frees=0", "real_pdf scale=1 ok", "real_pdf scale=2 ok",
    "real_pdf crop ok", "real_pdf book page ok", "real_pdf cropped book ok", "placement ok", "unavailable ok", "invalid_source ok",
    "native handles balanced",
)
ALLOWED_PRODUCTION_OWNERS = {"page", "page_catalog", "rich", "document", "document_view"}

sys.path.insert(0, str(ROOT / "scripts"))
from checkout_simulation import append_capped_log, clip_output, managed_entry, prepared_home, reported_traces

# Keep every simulation and its synchronous consumers in one Raven-owned run.
if os.environ.get("EMAKI_GATE_MANAGED") != "1":
    raise SystemExit(managed_entry(ROOT, [sys.executable, "-B", __file__, *sys.argv[1:]], "element-host-", emit_verdict=True))
RAVEN_HOME = prepared_home(ROOT)
MANAGED_RUN = Path(os.environ["RAVEN_RUN_DIR"])

HOME_ENV = dict(os.environ)
EVIDENCE = Path(os.environ["EMAKI_GATE_EVIDENCE"])
(EVIDENCE / "run-path").write_text(str(MANAGED_RUN))
OUT = Path(tempfile.mkdtemp(prefix="element-host-", dir=MANAGED_RUN)).resolve()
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
    COMMANDS.append({"label": label or argv[0], "argv": argv, "status": proc.returncode, "seconds": round(took, 1)})
    if "-vet" in argv and re.search(r"\bWarning:", proc.stdout):
        fail(f"vet warning in {label or argv[0]}; see command output")
    if proc.returncode < 0:
        fail(f"terminated by signal {-proc.returncode}: {' '.join(argv)}")
    if isinstance(expect, tuple):
        if proc.returncode not in expect:
            fail(f"unexpected status {proc.returncode} (expected one of {expect}): {' '.join(argv)}")
    elif (expect is None and proc.returncode == 0) or (expect is not None and proc.returncode != expect):
        fail(f"unexpected status {proc.returncode} (expected {want}): {' '.join(argv)}")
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


def artifacts():
    """Every file the gate depends on, reported together so one run lists all that is missing."""
    need = [PKG / n for n in ("types.odin", "registry.odin", "host.odin", "pdf.odin", "markdown.odin", "check.py",
                              "design.md", "design-review.md", "implementation.md", "tests.md", "review.md",
                              "host.qnt", "proofs/Verified.lean", "proofs/Oracle.lean", "example/main.odin",
                              "replay/main.odin", "host_integration/main.odin")]
    missing = [str(p) for p in need if not (ROOT / p).is_file()]
    if not list((ROOT / PKG / "host_integration").glob("fixtures/*.pdf")):
        missing.append(f"{PKG}/host_integration/fixtures/*.pdf (a real multi-page local PDF)")
    if not list((ROOT / PKG).glob("tests/*.itf.json")) and not (ROOT / PKG / "tests").is_dir():
        log("note: no minimized regression traces under tests/ yet (required only after a divergence is shrunk)")
    if missing:
        fail("missing artifacts: " + ", ".join(missing))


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
    text = re.sub(r"/-.*?-/", "", Path(ROOT / path).read_text(), flags=re.S)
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


VECTOR_FAMILIES = {"admit", "offset", "fifo", "restore"}


def lean_and_vectors(state):
    verified = PKG / "proofs/Verified.lean"
    names = theorem_names(verified)
    required = {"admission_iff", "mismatch_excluded", "retire_concat", "retained_length", "retire_disjoint",
                "revision_reset_retains_none", "restored_not_retired", "posAux_sorted", "posAux_get", "posAux_within"}
    if not required <= set(names):
        fail(f"Verified.lean lacks required theorems {sorted(required - set(names))}")
    src = (ROOT / verified).resolve()
    env = lean_env(src.parent, OUT / "lean/olean", OUT / "lean/out")
    formal_part.proved(verified, report=log)
    olean = Path(env["LEAN_PATH"])
    run(LEAN, f"--root={ROOT / PKG / 'proofs'}", "-DwarningAsError=true", "-o", olean / "Verified.olean", verified,
        env=env, label="lean olean")
    audit = OUT / "lean/Axioms.lean"
    audit.write_text("import Verified\n" + "".join(f"#print axioms {LEAN_NS}.{n}\n" for n in names))
    out = run(LEAN, audit, env=env, label="lean axioms").stdout
    reports = re.findall(rf"'({re.escape(LEAN_NS)}\.[\w.']+)' (does not depend on any axioms|depends on axioms: \[([^\]]*)\])", out)
    if {r[0].removeprefix(LEAN_NS + ".") for r in reports} != set(names):
        fail("axiom report does not cover exactly the named theorems")
    for name, _, axs in reports:
        used = {a.strip() for a in axs.split(",") if a.strip()}
        if not used <= ALLOWED_AXIOMS:
            fail(f"{name} depends on {sorted(used - ALLOWED_AXIOMS)}")
    log(f"lean: {len(names)} theorems audited")
    state["lean"] = True
    oracle = (ROOT / PKG / "proofs/Oracle.lean").read_text()
    if re.search(r"^import\s+Verified", oracle, re.M):
        fail("Oracle.lean must be independent of Verified.lean")
    vec = run(LEAN, "--run", PKG / "proofs/Oracle.lean", env=env, label="oracle vectors").stdout
    lines = [l for l in vec.splitlines() if l.strip()]
    families = collections.Counter(l.split(" ", 1)[0] for l in lines)
    if set(families) != VECTOR_FAMILIES or any(families[f] < 3 for f in VECTOR_FAMILIES) or len(lines) != len(vec.splitlines()):
        fail(f"vector output malformed or incomplete: {dict(families)}")
    if len(lines) != len(set(lines)):
        fail("duplicate oracle vectors")
    wanted = {"offset": (r"offset \d+ \d+", 2), "fifo": (r"fifo (0|1|2|15|16|17|33) ", 7), "restore": (r"restore 16 \d+ 0 ", 1)}
    for fam, (pattern, minimum) in wanted.items():
        if sum(1 for l in lines if re.match(pattern, l)) < minimum:
            fail(f"vector family {fam} lacks the boundary lines {pattern}")
    path = OUT / "vectors.txt"
    path.write_text("\n".join(lines) + "\n")
    state["vectors"] = path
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
        proc = run(binary, env={"ELEMENT_HOST_VECTORS": str(vectors)}, label=f"tests {mode}")
        finished(proc.stdout, f"tests -o:{mode}", len(names))
        m = re.search(r"element_host vectors: compared admit=(\d+) offset=(\d+) fifo=(\d+) restore=(\d+)", proc.stdout)
        expected = collections.Counter(line.split(" ", 1)[0] for line in vectors.read_text().splitlines())
        if not m or tuple(map(int, m.groups())) != tuple(expected[f] for f in ("admit", "offset", "fifo", "restore")):
            fail(f"tests -o:{mode}: Lean vector counts do not match oracle: {dict(expected)}")
        if "mismatch or malformed line" in proc.stdout:
            fail(f"tests -o:{mode}: a vector line mismatched")
        log(f"tests -o:{mode}: {len(names)} tests; vectors {m.groups()}")


def example():
    for mode, flags in MODES:
        exe = OUT / f"example-{mode}"
        run("odin", "build", PKG / "example", "-vet", COLL, *flags, f"-out:{exe}", label=f"build example {mode}")
        proc = run(exe, label=f"example {mode}")
        if "example: ok" not in proc.stdout or "example: leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"example -o:{mode}: missing success or clean tracking line")
        libs = run("otool", "-L", exe, label="otool example").stdout.splitlines()
        linked = {l.strip().split(" ")[0] for l in libs[1:] if l.strip() and not l.startswith("exit")}
        linked = {d for d in linked if d.startswith("/")}
        if linked != {"/usr/lib/libSystem.B.dylib"}:
            fail(f"example links beyond libSystem: {sorted(linked)}")


def import_audit():
    """Production files import only base/core and the approved owners; no test or Darwin code."""
    for f in sorted((ROOT / PKG).glob("*.odin")):
        if f.name.endswith("_test.odin"):
            continue
        text = f.read_text()
        if "#+build darwin" in text or "foreign " in text:
            fail(f"{f.name}: production must be headless and portable (no #+build darwin or foreign imports)")
        for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', text, re.M):
            if not imp.startswith(("base:", "core:", "../")):
                fail(f"{f.name}: unexpected production import {imp}")
            if imp.startswith("../") and imp.split("/")[1] not in ALLOWED_PRODUCTION_OWNERS:
                fail(f"{f.name}: import {imp} is outside the approved owner set {sorted(ALLOWED_PRODUCTION_OWNERS)}")
        if re.search(r'^import[^\n]*(bukko|core:os\b|core:sys/|core:c/)', text, re.M | re.I):
            fail(f"{f.name}: production must not import Bukko, the filesystem or system frameworks")
    ex = (ROOT / PKG / "example/main.odin").read_text()
    for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', ex, re.M):
        if imp.startswith("emaki:") or imp.startswith(("base:", "core:")):
            continue
        fail(f"example imports {imp}; only emaki: collection packages and core are allowed")
    if "emaki:element_host" not in ex:
        fail("example must import emaki:element_host")
    integ = sorted((ROOT / PKG / "host_integration").glob("*.odin"))
    for f in integ:
        text = f.read_text()
        if "#+build darwin" not in text:
            fail(f"host_integration/{f.name}: every file must carry #+build darwin")
        for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', text, re.M):
            if "vendor" in imp or "gekko" in imp or "metal" in imp.lower():
                fail(f"host_integration/{f.name}: direct vendor or GPU import {imp}")


def deps():
    base = (sys.executable, "-B", DEPS)
    common = ("--collection", "emaki=odin", "--forbid-tests-under", "odin", "--forbid", "vendor/gekko",
              "--forbid", "vendor/raven", "--forbid", "odin/rich_layout", "--forbid", "odin/metalview",
              "--forbid", PKG / "host_integration", "--forbid", PKG / "replay")
    lib = run(*base, PKG, *common, label="deps package")
    ex = run(*base, PKG / "example", *common, "--require", PKG, label="deps example")
    for what, proc in (("package", lib), ("example", ex)):
        dirs = {l.strip() for l in proc.stdout.splitlines() if l.strip() and not l.startswith(("exit ", "$ "))}
        for need in ("odin/page", "odin/page_catalog", "odin/rich", "odin/document", "odin/document_view"):
            if need not in dirs:
                fail(f"deps {what}: expected owner package {need}, closure {sorted(dirs)}")
    integ = run(*base, PKG / "host_integration", "--collection", "emaki=odin", "--forbid-tests-under", "odin",
                "--require", PKG, "--require", "odin/document_view", "--require", "odin/rich_layout",
                label="deps host_integration")
    dirs = {l.strip() for l in integ.stdout.splitlines()}
    if "odin/rich_layout" not in dirs or str(PKG) not in dirs:
        fail(f"host_integration closure lacks the real layout or host packages: {sorted(dirs)}")
    import_audit()


def allocation():
    names = ",".join(f"element_host.{n}" for n in FAULT_TESTS)
    for mode, _ in MODES:
        proc = run(OUT / f"tests-{mode}", f"-tests:{names}", label=f"fault sweeps {mode}")
        finished(proc.stdout, f"fault sweeps -o:{mode}", len(FAULT_TESTS))
        for name in SWEEP_NAMES:
            m = re.search(rf"element_host fault sweep {name}: (\d+) allocation sites", proc.stdout)
            if not m or int(m.group(1)) < 5:
                fail(f"fault sweeps -o:{mode}: sweep {name} exercised too few allocation sites")
            log(f"fault sweep {name} -o:{mode}: {m.group(1)} sites")
        request = re.search(r"element_host fault sweep request: (\d+) allocation sites", proc.stdout)
        if not request or int(request.group(1)) < 1:
            fail(f"fault sweeps -o:{mode}: request allocator sweep did not exercise an allocation")
        log(f"fault sweep request -o:{mode}: {request.group(1)} sites")
        # LEAKS matches the runner's tracking diagnostics only; the bare word "leaks" must not
        # match, because one sweep is named `..._never_leaks_on_cancelled_or_failed_results`.
        if LEAKS.search(proc.stdout):
            fail(f"fault sweeps -o:{mode}: memory tracking reported a leak or bad free")


# ---------------------------------------------------------------------------
# Darwin integration


def host_integration():
    child = PKG / "host_integration"
    pdfs = sorted((ROOT / child).glob("fixtures/*.pdf"))
    for pdf in pdfs:
        head = pdf.read_bytes()[:5]
        if head != b"%PDF-":
            fail(f"{pdf.name} is not a PDF")
    for mode, flags in MODES:
        exe = OUT / f"host-integration-{mode}"
        run("odin", "build", child, "-vet", "-vet-packages:main", COLL, *flags, f"-out:{exe}",
            label=f"build host_integration {mode}")
        proc = run(exe, label=f"host_integration {mode}")
        for marker in INTEGRATION_MARKERS:
            if marker not in proc.stdout:
                fail(f"host_integration -o:{mode}: missing evidence line {marker!r}")
        if "provider: darwin-coregraphics" not in proc.stdout:
            fail("host_integration must name its provider (`provider: darwin-coregraphics`), separate from doubles")
        libs = run("otool", "-L", exe, label="otool host_integration").stdout
        if "CoreGraphics" not in libs:
            fail("host_integration must link CoreGraphics for the real PDF provider")
        log(f"host_integration -o:{mode} links: " + ", ".join(sorted({l.strip().split(' ')[0] for l in libs.splitlines()[1:] if l.strip().startswith('/')})))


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
    """Counts of transitions and operations beyond initialization. Init-only, truncated or traces that do
    not start with op init fail the gate."""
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
            op = st.get("op")
            if not isinstance(op, str) or not isinstance(st.get("s"), dict):
                fail(f"{what}: {p} has a malformed step {op!r}")
            c["steps"] += 1
            c["op:" + op] += 1
    return c


def stream_signature(path):
    return hashlib.sha256(json.dumps([{k: v for k, v in st.items() if k not in ("s", "#meta")}
                                      for st in itf_states(path)], sort_keys=True).encode()).hexdigest()


def declared_actions():
    text = (ROOT / QNT).read_text()
    return set(re.findall(r"^\s*action\s+(\w+)\b", text, re.M)) - {"init", "step"}


def quint_and_replay(enabled=True):
    run(RAVEN, "quint", "check", ROOT / QNT, label="raven quint check")
    run("quint", "typecheck", ROOT / QNT, label="quint typecheck")
    text = (ROOT / QNT).read_text()
    declared = re.findall(r"^\s*run\s+(\w+Test)\b", text, re.M)
    if not set(REQUIRED_DIRECTED) <= set(declared):
        fail(f"host.qnt lacks directed runs {sorted(set(REQUIRED_DIRECTED) - set(declared))}")
    directed = OUT / "itf-directed"
    directed.mkdir()
    proc = run("quint", "test", ROOT / QNT, "--backend", "rust", "--match", "Test$", f"--seed={SEED}",
               "--out-itf", f"{directed}/{{test}}.itf.json", label="quint test (rust)")
    got = sorted(p.name for p in directed.glob("*.itf.json"))
    want = sorted(f"{n}.itf.json" for n in declared)
    if got != want:
        fail(f"directed ITF set differs: got {got}, want {want}")
    if len(re.findall(r"\bok\b|✓|passing", proc.stdout)) == 0 or re.search(r"\bfail(ed|ing)\b", proc.stdout):
        fail("quint test did not report the directed cases as passing")
    dpaths = sorted(directed.glob("*.itf.json"))
    dt = tally(dpaths, "directed")
    # Model actions are named <op>A (openA, renderA, ...); `apply` is the shared transition helper.
    actions = {a[:-1] if a.endswith("A") else a for a in declared_actions()} - {"apply"}
    ops = {k[3:] for k in dt if k.startswith("op:")}
    if len(ops) < 5 or (actions and not actions <= ops):
        fail(f"directed runs exercised only operations {sorted(ops)}; model actions {sorted(actions)}")
    log(f"directed: {dict(sorted(dt.items()))}")
    proc = run(RAVEN, "quint", "simulate", ROOT / QNT, "safe", "100", "40", SEED, cwd=ROOT, label="raven quint simulate")
    try:
        rpaths = reported_traces(proc.stdout, RAVEN_HOME, MANAGED_RUN, SEED, 100)
    except ValueError as exc:
        fail(f"invalid randomized trace inventory: {exc}")
    if len(rpaths) != 100:
        fail(f"expected 100 randomized traces, found {len(rpaths)}")
    rt = tally(rpaths, "randomized", exact_states=41)
    if rt["steps"] != 4000:
        fail(f"randomized traces have {rt['steps']} transitions, expected 4000")
    distinct = len({stream_signature(p) for p in rpaths})
    if distinct < 95:
        fail(f"randomized traces are not diverse: {distinct} distinct of 100")
    rops = {k[3:] for k in rt if k.startswith("op:")}
    if rops != ops:
        fail(f"randomized operations {sorted(rops)} differ from directed {sorted(ops)}: every action must be exercised")
    log(f"randomized: {dict(sorted(rt.items()))}; distinct streams {distinct}")
    trace_coverage(dpaths, rpaths)
    all_paths = [str(p) for p in dpaths + rpaths]
    for mode, flags in MODES:
        exe = OUT / f"replay-{mode}"
        run("odin", "build", PKG / "replay", *REPLAY_FLAGS, *flags, f"-out:{exe}", label=f"build replay {mode}")
        proc = run(exe, *all_paths, label=f"replay {mode}")
        if not re.search(rf"Replayed {len(all_paths)} traces \(element_host\) leaks=0 bad_frees=0", proc.stdout):
            fail(f"replay -o:{mode}: not every trace replayed cleanly")
        steps = re.search(r"steps=(\d+)", proc.stdout)
        if not steps or int(steps.group(1)) != dt["steps"] + rt["steps"]:
            fail(f"replay -o:{mode}: replayed step total does not match the {dt['steps'] + rt['steps']} recorded transitions")
        negative_controls(exe, directed, mode, dpaths)
    if enabled:
        replay_mutation(directed)
    return directed


def trace_coverage(dpaths, rpaths):
    """Meaningful coverage: a trace set that only ever refuses, or never mounts, retires or hides, would
    replay cleanly and prove nothing. Count renderer events, result statuses and queue depth."""
    def scan(paths):
        events, statuses, depth = collections.Counter(), collections.Counter(), 0
        for p in paths:
            for st in itf_states(p)[1:]:
                s = st["s"]
                statuses[(s.get("res") or {}).get("status")] += 1
                for ev in s.get("events") or []:
                    events[ev.get("name")] += 1
                for ps in s.get("pos") or []:
                    depth = max(depth, len(ps.get("fifo") or []))
        return events, statuses, depth

    dev, dst, ddepth = scan(dpaths)
    rev, rst, rdepth = scan(rpaths)
    need_events = {"mount", "draw", "retire", "vis", "document", "release_host"}
    need_status = {"ok", "stale", "hidden", "missing", "callback", "duplicate"}
    if not need_events <= set(dev) | set(rev) or not need_events <= set(rev):
        fail(f"trace coverage: renderer events directed {sorted(dev)} randomized {sorted(rev)}, need {sorted(need_events)} (randomized must hit all)")
    if not need_status <= set(dst) | set(rst) or not {"ok", "stale", "callback"} <= set(rst):
        fail(f"trace coverage: statuses directed {sorted(map(str, dst))} randomized {sorted(map(str, rst))}")
    if ddepth < 16:
        fail(f"trace coverage: directed runs reach a tombstone queue of only {ddepth}, need 16")
    log(f"coverage: directed events {dict(dev)} statuses {dict(dst)} max fifo {ddepth}; "
        f"randomized events {dict(rev)} statuses {dict(rst)} max fifo {rdepth}")


def replay_mutation(directed):
    """One production edit (the tombstone bound 16 -> 15) in a private tree must make the real replay
    reject the 17-deletion trace at exactly the step where the model first holds 16 tombstones."""
    trace = directed / "seventeenDeletionsTest.itf.json"
    if not trace.is_file():
        fail("replay mutation: seventeenDeletionsTest trace is missing")
    idx = next((i for i, st in enumerate(itf_states(trace))
                if any(len(ps.get("fifo") or []) >= 16 for ps in st["s"]["pos"])), None)
    if idx is None:
        fail("replay mutation: the trace never holds 16 tombstones")
    clean = make_tree("replay-clean")
    exe = OUT / "replay-mut-clean"
    run("odin", "build", PKG / "replay", *REPLAY_FLAGS, "-o:none", "-debug", f"-out:{exe}", cwd=clean, label="build clean replay tree")
    run(exe, trace, label="replay clean tree")
    mutant = make_tree("replay-tombstones", [("types.odin", "TOMBSTONES :: 16", "TOMBSTONES :: 15")])
    exe = OUT / "replay-mut-bad"
    run("odin", "build", PKG / "replay", *REPLAY_FLAGS, "-o:none", "-debug", f"-out:{exe}", cwd=mutant, label="build mutant replay tree")
    proc = run(exe, trace, expect=1, label="replay mutant tombstones")
    if f"step {idx}" not in proc.stdout or "fifo" not in proc.stdout:
        fail(f"replay mutation: expected a fifo mismatch at step {idx}, got: {proc.stdout[-400:]}")
    log(f"replay mutation tombstones: rejected at step {idx}")


def find_key(node, name):
    """Path to the first boolean field called `name` in a nested ITF value."""
    if isinstance(node, dict):
        for k, v in node.items():
            if k == name and isinstance(v, bool):
                return [k]
            sub = find_key(v, name)
            if sub:
                return [k] + sub
    elif isinstance(node, list):
        for i, v in enumerate(node):
            sub = find_key(v, name)
            if sub:
                return [i] + sub
    return None


def negative_controls(exe, directed, mode, dpaths):
    """The replay must reject altered expectations, unknown operations and malformed files; each control
    is a copy of a real passing directed trace."""
    ctl = OUT / f"controls-{mode}"
    ctl.mkdir()
    src = next((p for p in dpaths if any(st.get("op") == "open" for st in itf_states(p)[1:])), None)
    if src is None:
        fail("no directed trace contains an open step for the negative controls")
    doc = json.loads(src.read_text())
    idx = next(i for i, st in enumerate(doc["states"]) if i and st.get("op") == "open")
    path = find_key(doc["states"][idx]["s"], "visible")
    if path is None:
        fail("the post-open state records no boolean `visible` field for the visibility control")
    node = doc["states"][idx]["s"]
    for key in path[:-1]:
        node = node[key]
    node[path[-1]] = not node[path[-1]]
    altered = ctl / "flipped-visibility.itf.json"
    altered.write_text(json.dumps(doc))
    proc = run(exe, altered, expect=1, label=f"control visibility {mode}")
    if f"step {idx}" not in proc.stdout or "visible" not in proc.stdout:
        fail("flipped visibility was not rejected at its step and field")
    doc = json.loads(src.read_text())
    doc["states"][1]["op"] = "bogus"
    bogus = ctl / "unknown-op.itf.json"
    bogus.write_text(json.dumps(doc))
    proc = run(exe, bogus, expect=1, label=f"control unknown op {mode}")
    if "step 1" not in proc.stdout or "bogus" not in proc.stdout:
        fail("unknown operation was not rejected at step 1")
    text = src.read_text()
    cut = ctl / "truncated.itf.json"
    cut.write_text(text[: len(text) * 6 // 10])
    proc = run(exe, cut, expect=1, label=f"control truncated {mode}")
    if not re.search(r"(?i)decode|parse|json|truncat|unexpected", proc.stdout):
        fail("truncated JSON was not rejected with a decode diagnostic")
    doc = json.loads(src.read_text())
    doc["states"] = []
    empty = ctl / "empty-states.itf.json"
    empty.write_text(json.dumps(doc))
    proc = run(exe, empty, expect=1, label=f"control empty trace {mode}")
    if not re.search(r"(?i)empty|no states", proc.stdout):
        fail("an empty trace was not rejected with an empty-trace diagnostic")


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
        if text.count(old) != 1:
            fail(f"mutation {name}: expected exactly one site in {fname}, found {text.count(old)}")
        path.write_text(text.replace(old, new))
    return tree


COMPILE_ERROR = re.compile(r"\(\d+:\d+\) (Syntax )?Error:")
CRASH = re.compile(r"(?i)segmentation|panic|sigsegv|timed out|out of memory|illegal instruction")
LEAKS = re.compile(r"(?i)\+\+\+|\bleaked\b|\bleak\b|bad free|not freed")
FAIL_LINE = re.compile(r"([A-Za-z_]+_test\.odin):(\d+):")


def line_of(path, needle):
    for i, l in enumerate((ROOT / path).read_text().splitlines(), 1):
        if needle in l:
            return i
    fail(f"{path}: no line containing {needle!r}")


def line_after(path, anchor, needle):
    seen = False
    for i, l in enumerate((ROOT / path).read_text().splitlines(), 1):
        if not seen and anchor in l:
            seen = True
        elif seen and needle in l:
            return i
    fail(f"{path}: no line containing {needle!r} after {anchor!r}")


# name -> (edits, test, pin file, pin line, whether the mutation may also leak memory)
def mutation_table():
    t = PKG
    return {
        "payload_equality": ([("registry.odin", "return a.id == b.id && a.kind == b.kind && a.payload == b.payload",
                               "return a.id == b.id && a.kind == b.kind")],
                             "admission_needs_every_key_component_byte_for_byte", "lifecycle_test.odin",
                             line_after(t / "lifecycle_test.odin", "for v in variants {", "testing.expect_value(t, err, Error.Stale)"),
                             False),
        "fifo_end": ([("host.odin", "copy(hs.fifo[:], q[excess:])", "copy(hs.fifo[:], q[:retained])")],
                     "seventeen_mounted_deletions_retire_exactly_the_oldest", "lifecycle_test.odin",
                     line_of(t / "lifecycle_test.odin", "expect_ids(t, fifo_ids(&g), want_fifo)"), True),
        "marker_width": ([("markdown.odin", "lit = content_end\n", "lit = min(content_end + 1, len(input))\n")],
                         "markdown_cases_convert_exactly_the_directive_lines", "markdown_test.odin",
                         line_of(t / "markdown_test.odin", "testing.expectf(t, got == c.text"), False),
        "alias_dedup": ([("registry.odin", "for j in 0 ..< i {", "for j in 0 ..< i - i {")],
                        "distinct_tables_notify_separately_and_aliases_collapse", "registry_test.odin",
                        line_of(t / "registry_test.odin", 'testing.expect_value(t, order_string(log[:]), "ABB")'), False),
        "crop_origin": ([("pdf.odin", "from := (int(px.y0) + y) * stride + int(px.x0) * 4",
                          "from := (int(px.y0) + y) * stride")],
                        "crop_copies_the_asymmetric_region_with_its_origin", "pdf_test.odin",
                        line_of(t / "pdf_test.odin", "px(res.pdf.bitmap, 0, 0), [4]u8{u8(c.x0), u8(c.y0), 2, 255}"), False),
        "lease_drop": ([("pdf.odin", "pdf.provider.drop(pdf.provider.user, slot.lease.handle)", "_ = pdf")],
                       "page_embed_renders_the_selected_page_and_keeps_one_lease_until_release", "pdf_test.odin",
                       line_after(t / "pdf_test.odin", "a new revision drops the old lease exactly once",
                                  "testing.expect_value(t, g.fx.drops, 1)"), True),
    }


def single_test(tree, test, vectors, label):
    out = OUT / f"mutbin-{label}"
    return dict(args=("odin", "test", PKG, "-vet", COLL, "-o:none", "-debug", ONE, TRACK, FAIL_BAD,
                      f"-define:ODIN_TEST_NAMES=element_host.{test}", f"-out:{out}"),
                cwd=tree, env={"ELEMENT_HOST_VECTORS": str(vectors)})


def mutations(vectors):
    for name, (edits, test, pin_file, pin_line, may_leak) in mutation_table().items():
        clean = make_tree(f"{name}-clean")
        c = single_test(clean, test, vectors, f"{name}-clean")
        proc = run(*c["args"], cwd=c["cwd"], env=c["env"], label=f"clean {name}")
        finished(proc.stdout, f"clean {name}", 1)
        if LEAKS.search(proc.stdout):
            fail(f"clean {name}: baseline reports leaks")
        mutant = make_tree(name, edits)
        m = single_test(mutant, test, vectors, name)
        proc = run(*m["args"], cwd=m["cwd"], env=m["env"], expect=None, label=f"mutant {name}")
        out = proc.stdout
        if COMPILE_ERROR.search(out):
            fail(f"mutant {name}: compilation error is not a targeted rejection")
        if CRASH.search(out) or (LEAKS.search(out) and not may_leak):
            fail(f"mutant {name}: unrelated failure (memory, crash or timeout)")
        if may_leak and LEAKS.search(out):
            leaks = re.findall(r"\+\+\+ leak\s+\S+\s+@\s+\S+\s+\[([^]]+)\]", out)
            bad_frees = re.findall(r"\+\+\+ bad free\s+@\s+\S+\s+\[([^]]+)\]", out)
            if name == "lease_drop":
                expected = (re.search(r"with 1 leak and 0 bad frees", out) and
                            len(leaks) == 1 and re.fullmatch(r"pdf_test\.odin:\d+:fx_acquire\(\)", leaks[0]) and
                            not bad_frees)
            elif name == "fifo_end":
                # The wrong FIFO prefix retains already-freed keys and loses their replacements.
                expected = (re.search(r"with 34 leaks and 34 bad frees", out) and
                            len(leaks) == 34 and len(bad_frees) == 34 and
                            all(re.fullmatch(r"registry\.odin:\d+:clone_string\(\)", x) for x in leaks) and
                            all(re.fullmatch(r"registry\.odin:\d+:free_string\(\)", x) for x in bad_frees))
            else:
                expected = False
            if not expected:
                fail(f"mutant {name}: unexpected leak or bad free")
        if not re.search(r"Finished 1 tests?", out):
            fail(f"mutant {name}: the single targeted test did not run to completion")
        first = FAIL_LINE.search(out)
        if not first or first.group(1) != pin_file or int(first.group(2)) != pin_line:
            fail(f"mutant {name}: first failure is {first.groups() if first else None}, expected {pin_file}:{pin_line}")
        log(f"mutation {name}: rejected at {pin_file}:{pin_line}")


# ---------------------------------------------------------------------------


def main():
    enabled = fault_controls.wanted("verify:element-host", [
        (f"{name}-{i}", PKG / rel, old)
        for name, (edits, *_) in mutation_table().items()
        for i, (rel, old, _) in enumerate(edits) if old is not None
    ] + [("replay-tombstones", PKG / "types.odin", "TOMBSTONES :: 16")], report=log)
    preflight()
    state = {}
    passed, failed = [], {}
    if not DIAGNOSE:
        artifacts()
    plan = [
        ("lean", lambda: lean_and_vectors(state), ()),
        ("vectors", lambda: odin_tests(state["vectors"]) if state.get("vectors") else fail("no vectors (lean group failed)"), ()),
        ("odin test", lambda: None, ("vectors",)),
        ("example", example, ()),
        ("deps", deps, ()),
        ("quint", lambda: state.setdefault("directed", quint_and_replay(enabled)), ()),
        ("replay", lambda: None, ("quint",)),
        ("mutations", lambda: mutations(state["vectors"]) if state.get("vectors") else fail("no vectors (lean group failed)"), ()),
        ("host_integration", host_integration, ()),
        ("allocation", allocation, ()),
    ]
    if not enabled:
        plan = [row for row in plan if row[0] != "mutations"]
    if DIAGNOSE:
        try:
            artifacts()
        except SystemExit as e:
            failed["artifacts"] = str(e)
    # `vectors` and `odin test` share one run, as do `quint` and `replay`.
    alias = {"odin test": "vectors", "replay": "quint"}
    for name, fn, _ in plan:
        if name in alias:
            if alias[name] in passed:
                passed.append(name)
            continue
        try:
            fn()
            passed.append(name)
        except SystemExit as e:
            if not DIAGNOSE:
                raise
            failed[name] = str(e)
    pending = [name for name, _, _ in plan if name not in passed]
    manifest = {"status": "complete" if not pending and not failed else "incomplete",
                "passed": [g for g in passed],
                "pending": pending, "skipped": [] if enabled else ["mutations"], "seed": SEED, "log": str(LOG), "commands": len(COMMANDS)}
    if failed:
        manifest["failures"] = failed
    (EVIDENCE / "verdict.json").write_text(json.dumps(manifest))
    if manifest["status"] != "complete":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
