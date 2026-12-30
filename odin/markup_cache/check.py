"""Gate for odin/markup_cache.

From the checkout root, with the pinned Raven executable built (`mise run build:port-raven`):

    mise exec -- python -B odin/markup_cache/check.py

Everything runs in the foreground in a fresh markup-cache-<nonce> in the Raven output directory. Each command's
argv, cwd, duration, expected and actual status and complete combined output go to
<out>/commands.log, and a JSON manifest with that absolute path and one status per stage is
printed last.

A stage is PASSED, FAILED or UNEXECUTED. The gate exits 0 only when every stage is PASSED: a
stage that is not implemented, was skipped or could not run is reported UNEXECUTED and fails the
gate, so a partial run can never look like a pass. Every stage runs even when an earlier one
failed, to give complete feedback in one log.

Scratch lives beneath the inherited hashed build root resolved by scripts/odin_paths.py.
If that root is unavailable, the gate fails; only this run's private directory is removed on exit. Controls run on copies inside <out>/controls; no tracked file is
edited.

Two invocations exist.

    check.py                 The exhaustive workflow gate. It runs every stage including `repo_tests`
                             (`mise run test`) and keeps the required evidence and negative controls.
    check.py --package-only  The package gate used by `mise run verify:markup-cache`. It runs every
                             stage except `repo_tests`, which is the enclosing repository run, so
                             `mise run test` can depend on it without recursion. It never writes
                             evidence groups or complete.json, and it refuses EMAKI_CACHE_EVIDENCE.
                             It ends with PACKAGE CHECKS PASSED, never with ALL CHECKS PASSED, and
                             the manifest records mode "package-only" with the excluded stage.

The exhaustive gate sets EMAKI_CACHE_OUTER_GATE for its repository child and removes
EMAKI_CACHE_EVIDENCE from that child's environment only. An unflagged invocation that finds
EMAKI_CACHE_OUTER_GATE refuses to start, which stops any recursive full run.

When a stage fails, the last lines of output name each failed stage, its command and its cause.
"""

import json
import os
from pathlib import Path
import platform
import re
import shutil
import shlex
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import formal_part
import raven_home
import check_modes  # noqa: E402
import lean_tools  # noqa: E402

ROOT = Path.cwd()
PKG = Path("odin/markup_cache")
MARKUP = Path("odin/markup")
RAVEN = None
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TRACK = "-define:ODIN_TEST_TRACK_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
MODES = check_modes.select(("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
NAMESPACE = "Emaki.MarkupCache"
REQUIRED_FILES = [
    "budget.odin", "cache.odin", "index.odin", "render.odin", "cache_test.odin", "concurrency_test.odin",
    "fixtures_test.odin", "fault_test.odin", "support_test.odin", "consumer/main.odin",
    "tsan_control/main.odin", "proofs/Verified.lean", "proofs/Oracle.lean", "tests/oracle/oracle_test.odin",
    "cache.qnt", "tests/replay/replay_test.odin",
    "design.md", "design-review.md", "implementation.md", "tests.md", "review.md",
]
MODEL = PKG / "cache.qnt"
SEED = "194"
DIRECTED = [
    "warmHitTest", "countEvictionPinTest", "byteEvictionTest", "oversizedJoinTest",
    "stalePublicationTest", "cancelledWaiterTest", "closeDrainTest", "differentKeyRetryTest",
    "workerFailedCachedTest", "temporaryRetryTest", "copyFailureTest", "prepareFailureTest",
]
# Replay-dependent mutants: (id, file, old, new, directed trace, mismatch field).
REPLAY_MUTANTS = [
    ("reader-pin", PKG / "index.odin", "if !pin(st, e) {return .Error, nil, nil, .Busy}",
     "if false {return .Error, nil, nil, .Busy}", "warmHitTest", "pins"),
    ("can-commit", PKG / "index.odin",
     "can_commit := !st.closed && f.epoch == st.epoch && f.decision == .Pending",
     "can_commit := true", "stalePublicationTest", "queue/len"),
]

HOME_ENV = dict(os.environ)
OUT = None
LOG = None
COMMANDS = []
RESULTS = {}
NOTES = {}
RUN_DIR = None
PACKAGE_ONLY = False
BASE_ENV = dict(HOME_ENV)


OUTER_GUARD = "EMAKI_CACHE_OUTER_GATE"
EVIDENCE_VAR = "EMAKI_CACHE_EVIDENCE"
EXCLUDED_BY_PACKAGE_ONLY = ("repo_tests",)
FAILURES = {}
LAST = {"command": None}


class Gate(Exception):
    """A stage failed. `command` names the failing command when one caused it."""

    command = None


class Unexecuted(Exception):
    """A stage could not or did not run: this also fails the gate."""


def log(text):
    print(text, flush=True)
    with LOG.open("a") as f:
        f.write(text + "\n")


def fail(message):
    raise Gate(message)


def setup_scratch():
    """Creates this run's private directory under the inherited hashed build root."""
    global RUN_DIR
    root = subprocess.run([sys.executable, "-B", "scripts/odin_paths.py"], check=True, text=True,
                          stdout=subprocess.PIPE, env=HOME_ENV).stdout.strip()
    Path(root).mkdir(parents=True, exist_ok=True)
    RUN_DIR = Path(tempfile.mkdtemp(prefix="run.", dir=root)).resolve()
    BASE_ENV.update({"TMPDIR": str(RUN_DIR), "TMP": str(RUN_DIR), "TEMP": str(RUN_DIR)})
    NOTES["build_root"] = root
    NOTES["run_dir"] = str(RUN_DIR)


def run(*args, expect=0, cwd=None, timeout=3600, env=None, label=None, unset=()):
    """Runs one foreground command. `expect` is an exact status, or None for any nonzero.

    `unset` names variables removed from this child's environment only.
    """
    argv = [str(a) for a in args]
    cwd = Path(cwd) if cwd else ROOT
    command = shlex.join(argv)
    LAST["command"] = command

    def bad(message):
        error = Gate(message)
        error.command = command
        raise error

    child_env = {**BASE_ENV, **(env or {})}
    for name in unset:
        child_env.pop(name, None)
    log(f"$ {command}")
    log(f"cwd {cwd}")
    started = time.time()
    try:
        proc = subprocess.run(argv, cwd=cwd, env=child_env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired as e:
        out = e.stdout.decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        log(out)
        log(f"exit timeout after {timeout}s")
        bad(f"timeout after {timeout}s")
    except OSError as e:
        log(f"exit not started: {e}")
        bad(f"cannot execute {argv[0]}: {e}")
    took = time.time() - started
    # Nested tools may print their own shell transcripts. Keep those lines
    # distinguishable from commands owned and checked by this gate.
    log(re.sub(r"(?m)^(\$ |exit |expected |=== stage )", r"| \1", proc.stdout))
    want = "nonzero" if expect is None else str(expect)
    log(f"exit {proc.returncode}")
    log(f"expected {want}; duration {took:.1f}s [end of command]")
    if proc.returncode < 0:
        bad(f"terminated by signal {-proc.returncode}")
    if (expect is None and proc.returncode == 0) or (expect is not None and proc.returncode != expect):
        bad(f"unexpected status {proc.returncode} (expected {want})")
    COMMANDS.append({"label": label or argv[0], "argv": argv, "status": proc.returncode, "seconds": round(took, 1)})
    return proc


def tool(name):
    if name == "lean":
        return BASE_ENV["RAVEN_TOOL_LEAN"]
    path = shutil.which(name, path=BASE_ENV.get("PATH"))
    if path is None:
        fail(f"missing required tool: {name}")
    return path


# ---------------------------------------------------------------------------------------------
def pkg_files(suffix=".odin", tests=None):
    out = sorted((ROOT / PKG).glob(f"*{suffix}"))
    if tests is True:
        out = [f for f in out if f.name.endswith("_test.odin")]
    elif tests is False:
        out = [f for f in out if not f.name.endswith("_test.odin")]
    return out


def test_names():
    names = []
    attrs = 0
    for f in pkg_files(tests=True):
        text = f.read_text()
        if not text.startswith("#+test\npackage markup_cache"):
            fail(f"{f.name}: a test-only source must begin with #+test then package markup_cache")
        names += re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", text)
        attrs += len(re.findall(r"@\(test\)", text))
    if not names or len(names) != len(set(names)):
        fail("test names missing or duplicated")
    if attrs != len(names):
        fail(f"{attrs} @(test) attributes but {len(names)} recognized test procedures")
    return names


def finished(output, what, want):
    summaries = re.findall(r"(?m)^Finished (\d+) (test|tests) in [^\n]+\. (The test was successful|All tests were successful)\.$", output)
    if len(summaries) != 1:
        fail(f"{what}: expected exactly one complete successful test summary")
    count, noun, success = summaries[0]
    n = int(count)
    if n == 0:
        fail(f"{what}: no tests ran")
    if ((n == 1 and (noun, success) != ("test", "The test was successful"))
            or (n != 1 and (noun, success) != ("tests", "All tests were successful"))
            or re.search(r"\d+ tests? failed", output)):
        fail(f"{what}: failures reported")
    if want is not None and n != want:
        fail(f"{what}: ran {n} tests, expected {want}")
    if re.search(r"skipp", output, re.I):
        fail(f"{what}: skipped tests reported")
    if re.search(r"^\[(ERROR|WARNING|FATAL)\s*\]", output, re.M):
        fail(f"{what}: error or warning records in the runner output")
    return n


def clean_detection(output, status, expected):
    """True only for a clean isolated detector failure.

    A mutant counts as detected only when the runner exits normally with a
    nonzero status, prints no [FATAL] assertion abort, finishes exactly one
    test, and lists the declared detector in its failed-test summary. A
    crash (including the production assertion abort seen for the reader-pin
    mutant), a missing summary, or a full-suite run is not detection.
    """
    if status == 0 or status < 0:
        return False
    if "[FATAL]" in output:
        return False
    summaries = re.findall(r"(?m)^Finished (\d+) tests? in [^\n]+\. .*$", output)
    if len(summaries) != 1 or summaries[0][0] != "1":
        return False
    return re.search(r"^\s*-\s+markup_cache\." + re.escape(expected) + r"\s", output, re.M) is not None


def test_flags(names=None):
    flags = [ONE, TRACK, FAIL_BAD]
    if names:
        flags.append("-define:ODIN_TEST_NAMES=" + ",".join(f"markup_cache.{n}" for n in names))
    return flags


def odin_test(target, tag, mode_flags, names=None, expect=0, env=None, extra=()):
    return run("odin", "test", target, "-vet", *mode_flags, *extra, *test_flags(names), f"-out:{RUN_DIR}/{tag}",
               expect=expect, env=env, label=f"odin test {tag}")


# ---------------------------------------------------------------------------------------------
def stage_preflight():
    if sys.platform != "darwin":
        fail("macOS is required")
    try:
        lean_tools.pin(BASE_ENV, lean_tools.from_mise(ROOT, BASE_ENV, 60))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        fail(f"cannot pin Lean: {error}")
    for t in ("odin", "quint", "lean", "otool", "mise"):
        log(f"tool {t}: {tool(t)}")
    ver = run("odin", "version").stdout
    if "dev-2026-12" not in ver:
        fail(f"Odin dev-2026-12 is required, found {ver.strip()}")
    if RAVEN is None or not RAVEN.is_file() or not os.access(RAVEN, os.X_OK):
        fail('missing bin/raven; run `mise run build:port-raven` first')
    if "0.35.0" not in run("quint", "--version").stdout:
        fail("Quint 0.35.0 is required")
    lean = subprocess.run([tool("lean"), "--version"], cwd=ROOT, env=BASE_ENV, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=60)
    if lean.returncode != 0 or "Lean" not in lean.stdout:
        fail(f"lean at {tool('lean')} does not run ({lean.stdout.strip()!r})")
    run(tool("lean"), "--version")
    log(f"output {OUT}")


def stage_structure():
    run(sys.executable, "-B", PKG / "tests/test_evidence.py", label="evidence bookkeeping regression")
    missing = [f for f in REQUIRED_FILES if not (ROOT / PKG / f).is_file()]
    if missing:
        fail(f"missing required files: {missing}")
    names = test_names()
    log(f"{len(names)} tests: {names}")
    # Production sources import only base, core and the sibling markup package.
    for f in pkg_files(tests=False):
        for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', f.read_text(), re.M):
            if not (imp.startswith(("base:", "core:")) or imp == "../markup"):
                fail(f"{f.name}: production import {imp} is not base, core or ../markup")
    for banned in ("TODO", "unimplemented"):
        for f in pkg_files(tests=False):
            if banned in f.read_text():
                fail(f"{f.name}: contains {banned}")


def stage_deps():
    base = (sys.executable, "-B", DEPS)
    forbid = ("--forbid", "vendor/gekko", "--forbid", "vendor/raven")
    lib = run(*base, PKG, "--forbid-tests-under", "odin", *forbid, "--forbid", PKG / "consumer", "--forbid",
              PKG / "tsan_control", label="deps library")
    con = run(*base, PKG / "consumer", "--forbid-tests-under", "odin", *forbid, "--require", PKG, "--require",
              MARKUP, label="deps consumer")
    want = {
        "library": (lib, {str(PKG), str(MARKUP)}),
        "consumer": (con, {str(PKG), str(MARKUP), str(PKG / "consumer")}),
    }
    for what, (proc, expected) in want.items():
        dirs = {l.strip() for l in proc.stdout.splitlines() if l.strip() and not l.startswith(("exit ", "$ "))}
        if dirs != expected:
            fail(f"deps {what}: local directories {sorted(dirs)} != exactly {sorted(expected)}")


def stage_tests():
    names = test_names()
    for tgt in (PKG, PKG / "consumer", PKG / "tsan_control"):
        extra = ("-no-entry-point",) if tgt == PKG else ()
        run("odin", "check", tgt, "-vet", *extra, label=f"check {tgt.name}")
    counts = {}
    for mode, flags in MODES:
        proc = odin_test(PKG, f"tests-{mode}", flags, names=names if mode == "none" else None)
        counts[mode] = finished(proc.stdout, f"tests -o:{mode}", len(names))
    NOTES["tests"] = counts
    for required in ("fault_sweep_cold_single_page", "fault_sweep_warm_hit", "duplicate_cold_misses_coalesce_into_one_host_call",
                     "stale_success_after_recheck_is_not_published", "integrated_budgets_match_rust_cache_test"):
        if required not in names:
            fail(f"required test {required} is missing")


def only_libsystem(exe):
    lines = run("otool", "-L", exe, label="otool").stdout.splitlines()
    libs = [l.strip().split(" ")[0] for l in lines if l.startswith(("\t", " "))]
    libs = [l for l in libs if l and not l.startswith("exit")]
    if set(libs) != {"/usr/lib/libSystem.B.dylib"}:
        fail(f"{exe} links beyond libSystem: {libs}")


def stage_consumer():
    for mode, flags in MODES:
        exe = OUT / f"consumer-{mode}"
        run("odin", "build", PKG / "consumer", "-vet", *flags, f"-out:{exe}", label=f"build consumer {mode}")
        proc = run(exe, label=f"consumer {mode}")
        if "consumer: ok" not in proc.stdout or "consumer: leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"consumer -o:{mode}: no success line with a clean tracking allocator report")
        only_libsystem(exe)


# ---------------------------------------------------------------------------------------------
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
    return {"RAVEN_TOOL_LEAN": tool("lean"), "RAVEN_LEAN_SRC": str(src_dir), "RAVEN_LEAN_OLEAN": str(olean),
            "RAVEN_LEAN_OUT": str(outdir), "LEAN_PATH": str(olean)}


def lean_prove(lean_file, tag, expect=0):
    src = Path(lean_file).resolve()
    env = lean_env(src.parent, OUT / tag / "olean", OUT / tag / "out")
    return run(RAVEN, "lean", "prove", lean_file, expect=expect, env=env, label=f"raven lean prove {tag}"), env


VECTORS = None


def stage_lean(enabled=True):
    global VECTORS
    verified = PKG / "proofs/Verified.lean"
    names = theorem_names(verified)
    formal_part.proved(verified)
    env = lean_env((ROOT / verified).parent, OUT / "lean/olean", OUT / "lean/out")
    olean = Path(env["LEAN_PATH"])
    run(tool("lean"), f"--root={ROOT / PKG / 'proofs'}", "-DwarningAsError=true", "-o", olean / "Verified.olean", verified,
        env=env, label="lean olean (warnings are errors)")
    audit = OUT / "lean/Axioms.lean"
    audit.write_text("import Verified\n" + "".join(f"#print axioms {NAMESPACE}.{n}\n" for n in names))
    out = run(tool("lean"), audit, env=env, label="lean axioms").stdout
    reports = re.findall(rf"'({re.escape(NAMESPACE)}\.[\w.']+)' (does not depend on any axioms|depends on axioms: \[([^\]]*)\])", out)
    if {r[0].removeprefix(NAMESPACE + ".") for r in reports} != set(names):
        fail("axiom report does not cover exactly the named theorems")
    for name, _, axs in reports:
        used = {a.strip() for a in axs.split(",") if a.strip()}
        if not used <= ALLOWED_AXIOMS:
            fail(f"{name} depends on {sorted(used - ALLOWED_AXIOMS)}")
    log(f"lean: {len(names)} theorems audited: {names}")
    vec = run(tool("lean"), "--run", PKG / "proofs/Oracle.lean", env=env, label="oracle vectors").stdout
    lines = [l for l in vec.splitlines() if l.split(" ", 1)[0] in ("plan", "fold")]
    families = {l.split(" ", 1)[0] for l in lines}
    if families != {"plan", "fold"} or len(lines) != len(set(lines)):
        fail(f"vector families incomplete or duplicated: {sorted(families)}")
    if len(lines) != len([l for l in vec.splitlines() if l.strip()]):
        fail("unexpected non-vector output from Oracle.lean")
    VECTORS = OUT / "vectors.txt"
    VECTORS.write_text("\n".join(lines) + "\n")
    if not enabled:
        return
    # False theorem control: the audited file plus one false boundary statement must fail to prove.
    src = (ROOT / verified).read_text()
    ctl = OUT / "controls/lean"
    ctl.mkdir(parents=True)
    copy = ctl / "Verified.lean"
    copy.write_text(src)
    lean_prove(copy, "controls/lean-baseline")
    false_line = src.count("\n") + 2
    copy.write_text(src + f"\ntheorem {NAMESPACE}.false_boundary : {NAMESPACE}.chargeOf 18 [18] 0 = none := by decide\n")
    proc, _ = lean_prove(copy, "controls/lean-false", expect=None)
    if f"Verified.lean:{false_line}" not in proc.stdout and "false_boundary" not in proc.stdout:
        fail("false theorem control failed without naming the appended theorem")
    if re.search(r"unknown (identifier|constant)|unexpected token|expected '", proc.stdout):
        fail("false theorem control failed to elaborate instead of failing to prove")


def copy_package_tree(dest):
    """A byte-checked copy of the production markup and markup_cache directories."""
    for d in (MARKUP, PKG):
        shutil.copytree(ROOT / d, dest / d, ignore=shutil.ignore_patterns("*.pyc", "__pycache__"))
        for f in (ROOT / d).rglob("*"):
            if f.is_file() and "__pycache__" not in f.parts:
                if (dest / f.relative_to(ROOT)).read_bytes() != f.read_bytes():
                    fail(f"copy of {f} differs")


def stage_oracle():
    if VECTORS is None or not VECTORS.is_file():
        fail("no oracle vectors (the lean stage did not produce them)")
    names = ["cache_oracle"]
    lines = [l for l in VECTORS.read_text().splitlines() if l]
    plans = sum(l.startswith("plan ") for l in lines)
    folds = sum(l.startswith("fold ") for l in lines)
    if plans < 50 or folds < 20:
        fail(f"too few vectors: plan={plans} fold={folds}")
    for mode, flags in MODES:
        stage = OUT / f"stage/oracle-{mode}"
        shutil.rmtree(stage, ignore_errors=True)
        stage.mkdir(parents=True)
        shutil.copytree(ROOT / MARKUP, stage / MARKUP, ignore=shutil.ignore_patterns("*.pyc", "__pycache__"))
        pkg = stage / PKG
        pkg.mkdir(parents=True)
        for f in pkg_files(tests=False):
            shutil.copy(f, pkg / f.name)
        shutil.copy(ROOT / PKG / "tests/oracle/oracle_test.odin", pkg / "oracle_test.odin")
        (pkg / "oracle_path_test.odin").write_text(f'#+test\npackage markup_cache\n\nVECTORS_PATH :: "{VECTORS}"\n')
        proc = odin_test(pkg, f"oracle-{mode}", flags, names=names)
        finished(proc.stdout, f"oracle -o:{mode}", 1)
        # A tampered vector must be detected by the same harness.
        if mode == "none":
            bad = OUT / "controls/oracle-bad.txt"
            bad.parent.mkdir(parents=True, exist_ok=True)
            tampered = list(lines)
            i = next(i for i, l in enumerate(tampered) if l.startswith("plan ") and l.split()[7] != "x")
            parts = tampered[i].split()
            parts[7] = str(int(parts[7]) + 1)
            tampered[i] = " ".join(parts)
            bad.write_text("\n".join(tampered) + "\n")
            (pkg / "oracle_path_test.odin").write_text(f'#+test\npackage markup_cache\n\nVECTORS_PATH :: "{bad}"\n')
            proc = odin_test(pkg, "oracle-tampered", flags, names=names, expect=None)
            if proc.returncode == 0 or "expected bad to be 0" not in proc.stdout:
                fail("tampered oracle vector was not reported against cache_oracle")


def replay_tree(name, mutant=None):
    """A staged R/odin tree: byte-checked production copies plus the replay fragment."""
    tree = OUT / "stage" / name
    shutil.rmtree(tree, ignore_errors=True)
    shutil.copytree(ROOT / MARKUP, tree / MARKUP, ignore=shutil.ignore_patterns("*.pyc", "__pycache__"))
    pkg = tree / PKG
    pkg.mkdir(parents=True)
    for f in pkg_files(tests=False):
        shutil.copy(f, pkg / f.name)
    shutil.copy(ROOT / PKG / "tests/replay/replay_test.odin", pkg / "replay_test.odin")
    for f in pkg_files(tests=False):
        if mutant is not None and f.name == Path(mutant[1]).name:
            continue
        if (pkg / f.name).read_bytes() != f.read_bytes():
            fail(f"staged copy of {f.name} differs from the checkout")
    if mutant is not None:
        _mid, rel, old, new = mutant
        path = tree / rel
        text = path.read_text()
        if text.count(old) != 1:
            fail(f"replay mutant {_mid}: target occurs {text.count(old)} times in {rel}, expected exactly once")
        path.write_text(text.replace(old, new))
    return tree


def build_replay(tree, tag, flags):
    binary = OUT / tag
    vendor = (ROOT / "vendor/raven").resolve()
    run("odin", "build", tree / PKG, "-build-mode:test", "-vet", *flags, ONE, TRACK, FAIL_BAD,
        f"-collection:emaki={tree / 'odin'}", f"-collection:raven={vendor}", f"-out:{binary}",
        label=f"build replay {tag}")
    return binary


def replay_one(binary, trace, expect=0):
    return run(binary, expect=expect, env={"CACHE_ITF": str(trace)}, label=f"replay {trace.name}")


def replay_states_of(proc, what):
    finished(proc.stdout, what, 1)
    m = re.search(r"cache_replay: states=(\d+) hosts=(\d+)", proc.stdout)
    if not m:
        fail(f"{what}: no cache_replay coverage line")
    return int(m.group(1)), int(m.group(2))


def itf_states(path):
    return json.loads(Path(path).read_text())["states"]


def num(v):
    return int(v["#bigint"]) if isinstance(v, dict) else int(v)


def with_num(v, n):
    return {"#bigint": str(n)} if isinstance(v, dict) else n


def expect_replay_mismatch(binary, trace, step_min, kind, field=None):
    proc = run(binary, expect=1, env={"CACHE_ITF": str(trace)}, label=f"replay control {trace.name}")
    head = next((l for l in proc.stdout.splitlines() if " step " in l and " action " in l), "")
    m = re.match(rf"{re.escape(str(trace))} step (\d+) action (\S+) kind {kind}$", head)
    if not m or int(m.group(1)) < step_min:
        fail(f"{trace.name}: first diagnostic {head!r} is not a {kind} at step >= {step_min}")
    if field and not re.search(rf"field {re.escape(field)}: expected \S+ actual \S+", proc.stdout):
        fail(f"{trace.name}: no field diagnostic for {field}")
    return proc, int(m.group(1)), head


def stage_quint_replay(enabled=True):
    model = (ROOT / MODEL).resolve()
    base_tree = replay_tree("replay")
    # deps.py resolves every directory and requires it inside the resolved
    # checkout. The evidence tree lives under the Raven output directory, which may be a symlink
    # to a directory outside the checkout, so directory resolution escapes
    # the root and deps.py rejects the staged tree. Run the staged check on
    # a physical copy inside the checkout (removed here) whose resolved
    # paths stay under the resolved root.
    deps_root = Path(tempfile.mkdtemp(prefix=".markup-cache-deps.", dir=ROOT))
    try:
        deps_tree = deps_root / "replay"
        shutil.copytree(base_tree, deps_tree)
        # The replay fragment is a *_test.odin source, which deps.py's
        # object build excludes, so vendor/raven can never appear in this
        # closure: forbid it in production sources instead of requiring it.
        # The fragment's raven import is exercised by build_replay below.
        deps_proc = run(sys.executable, "-B", DEPS, deps_tree / PKG,
                        "--collection", f"emaki={deps_tree / 'odin'}",
                        "--forbid-tests-under", str(deps_tree / "odin"),
                        "--require", str(deps_tree / MARKUP),
                        "--forbid", "vendor/gekko", "--forbid", "vendor/raven",
                        label="deps replay staged")
        dirs = {l.strip() for l in deps_proc.stdout.splitlines()
                if l.strip() and not l.startswith(("exit ", "$ "))}
        resolved_root = ROOT.resolve()
        want_dirs = {str((deps_tree / MARKUP).resolve().relative_to(resolved_root)),
                     str((deps_tree / PKG).resolve().relative_to(resolved_root))}
        if dirs != want_dirs:
            fail(f"deps replay staged: local directories {sorted(dirs)} != exactly {sorted(want_dirs)}")
    finally:
        shutil.rmtree(deps_root, ignore_errors=True)
    binaries = {}
    for mode, flags in MODES:
        binaries[mode] = build_replay(base_tree, f"replay-{mode}", flags)
    run(RAVEN, "quint", "check", MODEL, label="raven quint check")
    run("quint", "typecheck", model, label="quint typecheck")
    proc = run("quint", "run", model, "--backend", "rust", "--invariant=safe",
               "--max-samples=2000", "--max-steps=40", f"--seed={SEED}", "--verbosity=1",
               label="quint safe")
    if "[ok] No violation found" not in proc.stdout:
        fail("Quint did not confirm safe")
    directed = OUT / "directed"
    directed.mkdir()
    run("quint", "test", model, "--match", "Test$", "--backend", "rust", f"--seed={SEED}",
        "--out-itf", directed / "{test}.itf.json", label="quint test")
    dtraces = sorted(directed.glob("*.itf.json"))
    got = {p.name.removesuffix(".itf.json") for p in dtraces}
    if got != set(DIRECTED):
        fail(f"directed trace set {sorted(got)} != {sorted(DIRECTED)}")
    sim = OUT / "sim"
    # Raven keeps and reports a trace inventory only inside a managed run, so
    # run the simulation through `raven builds run` and copy the traces out.
    run(RAVEN, "builds", "run", "--", sys.executable, "-B", PKG / "tests/simulate.py", ROOT, model, SEED, sim,
        label="raven quint simulate")
    rtraces = sorted(sim.glob("*.itf.json"))
    if len(rtraces) != 100 or any(len(itf_states(t)) != 41 for t in rtraces):
        fail(f"expected 100 random traces of 41 states, found {len(rtraces)} "
             f"with lengths {sorted({len(itf_states(t)) for t in rtraces})}")
    shapes = {tuple((s["op"], num(s["act"]), num(s["key"]), num(s["outc"]), num(s["sz"]), num(s["ev"]))
                     for s in itf_states(t)) for t in rtraces}
    if len(shapes) < 90:
        fail(f"random traces are not diverse: {len(shapes)} distinct of {len(rtraces)}")
    all_traces = dtraces + rtraces
    total_states = sum(len(itf_states(t)) for t in all_traces)
    need_ops = {"register", "probe", "prepare", "hostret", "resolve", "wake", "deliver",
                "release", "invalidate", "close", "destroy_and_reinit", "assert"}
    seen_ops = {s["op"] for t in dtraces for s in itf_states(t)}
    if not need_ops <= seen_ops:
        fail(f"directed traces do not cover operations {sorted(need_ops - seen_ops)}")
    for mode, _flags in MODES:
        consumed = 0
        hosts = 0
        for t in all_traces:
            p = replay_one(binaries[mode], t)
            n, h = replay_states_of(p, f"replay {t.name} -o:{mode}")
            consumed += n
            hosts += h
        if consumed != total_states:
            fail(f"replay -o:{mode}: consumed {consumed} states, ITF traces hold {total_states}")
        if hosts <= 0:
            fail(f"replay -o:{mode}: no hostret steps consumed")
        log(f"replay -o:{mode}: {len(all_traces)} traces, {consumed} states, hosts={hosts}")
    witnesses = re.findall(r"^\s*val (no_\w+)\s*(?::[^=\n]+)?=", (ROOT / MODEL).read_text(), re.M)
    if not witnesses:
        fail("no reachability witnesses in the model")
    for name in witnesses:
        w = run("quint", "run", model, "--backend", "rust", "--step=drive", f"--invariant={name}",
                "--max-samples=3000", "--max-steps=40", f"--seed={SEED}", "--verbosity=1",
                expect=1, label=f"witness {name}")
        if "[violation]" not in w.stdout:
            fail(f"witness {name} was not reached")
    # Corrupt one observable and one operation tag in directed ITF traces.
    ctl = OUT / "controls/itf"
    ctl.mkdir(parents=True, exist_ok=True)
    bad_trace, bad_step = None, None
    for t in dtraces:
        for i, s in enumerate(itf_states(t)):
            if s["st"]["queue"] and num(s["st"]["queue"][0]["charge"]) == 18:
                bad_trace, bad_step = t, i
                break
        if bad_trace is not None:
            break
    if bad_trace is None:
        fail("no directed trace state with a charge-18 queue head for the corruption control")

    def corrupt_charge(states):
        q0 = states[bad_step]["st"]["queue"][0]
        q0["charge"] = with_num(q0["charge"], num(q0["charge"]) + 1)

    corrupt_path = ctl / "corrupt-charge.itf.json"
    _data = json.loads(bad_trace.read_text())
    corrupt_charge(_data["states"])
    corrupt_path.write_text(json.dumps(_data))
    for binary in binaries.values():
        expect_replay_mismatch(binary, corrupt_path, bad_step, "STATE_MISMATCH", "queue[0]/charge")
    _good = next(t for t in dtraces if t.name == "warmHitTest.itf.json")
    _op_step = next(i for i, s in enumerate(itf_states(_good)) if s["op"] == "probe")
    _data = json.loads(_good.read_text())
    _data["states"][_op_step]["op"] = "bogus"
    bogus_path = ctl / "unknown-op.itf.json"
    bogus_path.write_text(json.dumps(_data))
    _proc = run(binaries["none"], expect=1, env={"CACHE_ITF": str(bogus_path)}, label="replay control unknown-op")
    _head = next((l for l in _proc.stdout.splitlines() if " step " in l and " action " in l), "")
    if not re.match(rf"{re.escape(str(bogus_path))} step {_op_step} action \S+ kind DECODE$", _head):
        fail(f"unknown-op control: first diagnostic {_head!r} is not DECODE at step {_op_step}")
    # Shrink wiring: verify green once and the mismatch twice, then shrink.
    wrapper = ctl / "shrink-runner"
    wrapper.write_text(f'#!/bin/sh\nCACHE_ITF="$1" exec "{binaries["none"]}"\n')
    os.chmod(wrapper, 0o755)
    run(wrapper, _good, label="shrink runner green")
    _heads = []
    for _rep in range(2):
        _p = run(wrapper, corrupt_path, expect=1, label="shrink runner mismatch")
        _heads.append(next((l for l in _p.stdout.splitlines() if " step " in l and " action " in l), ""))
    if _heads[0] != _heads[1] or "STATE_MISMATCH" not in _heads[0]:
        fail(f"shrink runner mismatch is not deterministic: {_heads}")
    shrunk = ctl / "corrupt-charge-shrunk.itf.json"
    run(RAVEN, "quint", "shrink", corrupt_path, shrunk, "--runner", wrapper, label="raven quint shrink")
    if len(itf_states(shrunk)) != bad_step + 1:
        fail("shrink did not keep the shortest failing prefix")
    expect_replay_mismatch(binaries["none"], shrunk, bad_step, "STATE_MISMATCH", "queue[0]/charge")
    if not enabled:
        return
    # Admit oversized in a Quint copy while keeping safe unchanged.
    qdir = OUT / "controls/quint"
    qdir.mkdir(parents=True, exist_ok=True)
    qsrc = (ROOT / MODEL).read_text()
    needle = PLAN_RULE
    if qsrc.count(needle) != 1:
        fail("cannot locate plan_ok for the oversized Quint control")
    qcopy = qdir / "cache.qnt"
    qcopy.write_text(qsrc.replace(needle, "pure def plan_ok(charge: int): bool = charge >= 0 and charge <= 27"))
    run("quint", "typecheck", qcopy, cwd=qdir, label="control quint oversized typecheck")
    # The plain random step rarely reaches the 19 byte charge, so drive the
    # model with the same step the reachability witnesses use.
    w = run("quint", "run", qcopy, "--backend", "rust", "--step=drive", "--invariant=safe",
            "--max-samples=3000", "--max-steps=40", f"--seed={SEED}", "--verbosity=1",
            expect=1, cwd=qdir, label="control quint oversized violation")
    if "[violation]" not in w.stdout:
        fail("oversized Quint control did not report an invariant violation")
    # Replay-dependent production mutants against their directed traces.
    by_name = {t.name: t for t in dtraces}
    for mid, rel, old, new, trace_name, field in REPLAY_MUTANTS:
        mtree = replay_tree(f"mutant-{mid}", mutant=(mid, rel, old, new))
        mbinary = build_replay(mtree, f"replay-mutant-{mid}", ("-o:none", "-debug"))
        expect_replay_mismatch(mbinary, by_name[f"{trace_name}.itf.json"], 0, "STATE_MISMATCH", field)
        log(f"replay mutant {mid}: detected by {trace_name} field {field}")


def stage_tsan(enabled=True):
    if sys.platform != "darwin" or platform.machine() != "arm64":
        raise Unexecuted("the ThreadSanitizer gate is defined for macOS arm64 only")
    # Lean also ships a clang without the macOS sanitizer runtime. Only
    # change tool resolution for Odin commands that link the TSan runtime.
    clang = Path(run("/usr/bin/xcrun", "--find", "clang", label="Apple Clang").stdout.strip())
    if not clang.is_absolute() or not clang.is_file():
        fail("xcrun did not return an installed Clang")
    env = {"PATH": str(clang.parent) + os.pathsep + BASE_ENV["PATH"]}
    if enabled:
        exe = OUT / "tsan-control"
        run("odin", "build", PKG / "tsan_control", "-vet", "-debug", "-sanitize:thread", f"-out:{exe}", env=env, label="build tsan control")
        # Darwin can abort on a sanitizer finding. Require a distinct normal
        # exit status plus the actual race report, never an arbitrary crash.
        race_env = {"TSAN_OPTIONS": "abort_on_error=0:halt_on_error=1:exitcode=66"}
        racy = run(exe, "race", expect=66, env=race_env, label="tsan racing control")
        if "WARNING: ThreadSanitizer: data race" not in racy.stdout:
            fail("the intentionally racing control was not reported as ThreadSanitizer: data race")
        twin = run(exe, "sync", label="tsan synchronized twin")
        if "ThreadSanitizer" in twin.stdout or "tsan_control: sync counter=2" not in twin.stdout:
            fail("the synchronized twin was reported or did not finish")
    names = test_names()
    proc = odin_test(PKG, "tests-tsan", ("-o:none", "-debug"), names=names, env=env, extra=("-sanitize:thread",))
    finished(proc.stdout, "suite under -sanitize:thread", len(names))
    if "ThreadSanitizer" in proc.stdout:
        fail("the synchronized suite triggered ThreadSanitizer warnings")


# ---------------------------------------------------------------------------------------------
MUTANTS = [
    # (id, file, old, new, test expected to fail)
    ("entry-bound", PKG / "budget.odin", "charge < 0 || charge > l.entry ||", "charge < 0 || charge >= l.entry ||",
     "budget_rejects_oversized_without_eviction"),
    ("head-subtraction", PKG / "budget.odin", "bytes -= head", "bytes -= 0", "budget_total_eviction_matches_rust_fixture"),
    ("placement-equality", PKG / "index.odin", "a.placement == b.placement &&", "true &&", "key_fields_select_distinct_entries"),
    ("generation-equality", PKG / "index.odin", "a.generation == b.generation &&", "true &&", "key_fields_select_distinct_entries"),
    ("hit-promotion", PKG / "index.odin", "if !pin(st, e) {",
     "if st.count > 1 && st.fifo[st.head] == e {\n\t\t\t\tst.fifo[st.head] = nil\n\t\t\t\tst.head = (st.head + 1) % MAX_ENTRIES\n"
     "\t\t\t\tst.fifo[(st.head + st.count - 1) % MAX_ENTRIES] = e\n\t\t\t}\n\t\t\tif !pin(st, e) {",
     "fifo_has_no_hit_promotion"),
    ("joined-retry", PKG / "index.odin", "&& key_equal(f.key, key) {", "&& key_equal(f.key, key) && false {",
     "probe_rechecks_waiters_and_reserves_references"),
    ("reader-pin", PKG / "index.odin", "if !pin(st, e) {return .Error, nil, nil, .Busy}",
     "if false {return .Error, nil, nil, .Busy}", "probe_hit_reserves_and_releases_reader_pin"),
    ("can-commit", PKG / "index.odin", "can_commit := !st.closed && f.epoch == st.epoch && f.decision == .Pending",
     "can_commit := true", "stale_success_after_recheck_is_not_published"),
    ("temporary-cached", PKG / "render.odin", "transient := ctx.outcome == .Temporary", "transient := false",
     "rejected_is_cached_and_temporary_is_not"),
    ("negative-as-text", PKG / "render.odin", "return m.Reply{status = e.status}",
     'return m.Reply{status = .Text, text = "x"}', "rejected_is_cached_and_temporary_is_not"),
]
# The former UNEXECUTED_CONTROLS (reader-pin replay count, ITF corruption and
# Quint oversized admission) are executed by stage_quint_replay above.


def control_tree(name):
    tree = OUT / "controls" / name
    shutil.rmtree(tree, ignore_errors=True)
    copy_package_tree(tree)
    return tree


def control_test(tree, tag, expect, names=None):
    return odin_test(tree / PKG, tag, ("-o:none", "-debug"), names=names, expect=expect)


def stage_controls():
    names = test_names()
    original = control_tree("original")
    first = control_test(original, "control-original-1", 0, names)
    finished(first.stdout, "unmodified copy", len(names))
    for mid, rel, old, new, expected in MUTANTS:
        tree = control_tree(mid)
        path = tree / rel
        text = path.read_text()
        if text.count(old) != 1:
            fail(f"control {mid}: target expression occurs {text.count(old)} times in {rel}, expected exactly once")
        path.write_text(text.replace(old, new))
        # Run the declared detector in isolation. Other tests may exercise a
        # broken invariant before the detector and abort the entire runner.
        proc = control_test(tree, f"control-{mid}", None, [expected])
        if "Finished" not in proc.stdout:
            fail(f"control {mid}: the mutant did not build or the runner did not finish ({rel})")
        # A test name can also appear in a successful run or in compiler output.
        # Require a clean isolated failure: normal nonzero exit, no [FATAL]
        # abort, exactly one finished test, and the detector named in the
        # runner's failed-test summary. A crash is never detection.
        if not clean_detection(proc.stdout, proc.returncode, expected):
            fail(f"control {mid}: runner did not cleanly report {expected} as the only failed test (status {proc.returncode})")
        log(f"control {mid}: detected by {expected}")
    # The consumer leak control: skipping one result_destroy must be reported by the tracker.
    tree = control_tree("consumer-leak")
    path = tree / PKG / "consumer/main.odin"
    text = path.read_text()
    old = CONSUMER_ANCHOR
    if text.count(old) != 1:
        fail("consumer control target is not unique")
    path.write_text(text.replace(old, "_ = first"))
    exe = OUT / "controls/consumer-leak.bin"
    run("odin", "build", tree / PKG / "consumer", "-vet", "-o:none", "-debug", f"-out:{exe}", label="build leaky consumer")
    proc = run(exe, expect=1, label="leaky consumer")
    if "consumer: leaked" not in proc.stdout or "consumer: leaks=0" in proc.stdout:
        fail("the consumer leak was not reported by the tracking allocator")
    # Restoration: the unmodified copy passes again.
    again = control_test(original, "control-original-2", 0, names)
    finished(again.stdout, "restored copy", len(names))


# ---------------------------------------------------------------------------------------------
def stage_markup_gate():
    proc = run(sys.executable, "-B", MARKUP / "check.py", label="existing markup gate")
    if "ALL CHECKS PASSED" not in proc.stdout:
        fail("the existing markup gate did not report ALL CHECKS PASSED")


def stage_repo_tests():
    # `mise run test` depends on verify:markup-cache, which runs this file with --package-only.
    # The child must not see the external evidence directory, and the guard stops any unflagged
    # nested invocation from starting another exhaustive run.
    run("mise", "run", "test", timeout=10800, label="mise run test", env={OUTER_GUARD: "1"},
        unset=(EVIDENCE_VAR,))


STAGES = [
    ("preflight", stage_preflight),
    ("structure", stage_structure),
    ("deps", stage_deps),
    ("tests", stage_tests),
    ("consumer", stage_consumer),
    ("lean", stage_lean),
    ("oracle", stage_oracle),
    ("quint_replay", stage_quint_replay),
    ("tsan", stage_tsan),
    ("controls", stage_controls),
    ("markup_gate", stage_markup_gate),
    ("repo_tests", stage_repo_tests),
]


def write_manifest(status):
    manifest = {"status": status, "mode": "package-only" if PACKAGE_ONLY else "exhaustive",
                "log": str(LOG), "out": str(OUT), "commands": len(COMMANDS), "stages": RESULTS,
                "notes": NOTES}
    if PACKAGE_ONLY:
        manifest["excluded_stages"] = list(EXCLUDED_BY_PACKAGE_ONLY)
    (OUT / "manifest.json").write_text(json.dumps({**manifest, "detail": COMMANDS}, indent=1))
    return manifest


EVIDENCE_GROUPS = {
    "debug": ("preflight", "structure", "tests"),
    **({"speed": ("tests",)} if check_modes.release() else {}),
    "consumer": ("consumer",),
    "deps": ("deps",),
    "allocation": ("tests",),
    "concurrency": ("tests",),
    "tsan": ("tsan",),
    "lean": ("lean",),
    "oracle": ("oracle",),
    "quint": ("quint_replay",),
    "replay": ("quint_replay",),
    "mutations": ("controls",),
    "markup": ("markup_gate",),
    "repository": ("repo_tests",),
}


def write_evidence():
    requested = os.environ.get("EMAKI_CACHE_EVIDENCE")
    if not requested:
        return True
    dest = Path(requested)
    if not dest.is_absolute() or not dest.is_dir():
        raise Gate("EMAKI_CACHE_EVIDENCE must be an existing absolute directory")
    complete = dest / "complete.json"
    complete.unlink(missing_ok=True)
    contents = LOG.read_text()
    all_passed = True
    for group, stages in EVIDENCE_GROUPS.items():
        if group == "mutations" and RESULTS.get("controls") == "LEFT OUT":
            (dest / f"{group}.log").write_text("LEFT OUT: fault controls disabled\n")
            continue
        sections = []
        complete_sections = True
        for stage in stages:
            # Only the gate writes unprefixed markers. Subprocess output is
            # prefixed with "| ", and may itself contain nested gate markers.
            start_match = re.search(rf"(?m)^=== stage {re.escape(stage)} ===\n", contents)
            end_match = (re.search(rf"(?m)^=== stage {re.escape(stage)}: [^\n]* ===\n",
                                   contents[start_match.end():])
                         if start_match else None)
            # A closing marker from a later section cannot finish this one.
            # This matters when a run was interrupted and logs were combined.
            next_start = (re.search(r"(?m)^=== stage [^\n:]+ ===\n",
                                    contents[start_match.end():])
                          if start_match else None)
            if end_match and next_start and next_start.start() < end_match.start():
                end_match = None
            # Duplicate stage boundaries make the transcript ambiguous: never
            # certify an earlier successful run from a concatenated or corrupted log.
            starts = re.findall(rf"(?m)^=== stage {re.escape(stage)} ===$", contents)
            ends = re.findall(rf"(?m)^=== stage {re.escape(stage)}: [^\n]* ===$", contents)
            if len(starts) != 1 or len(ends) != 1:
                end_match = None
            if start_match and end_match:
                end = start_match.end() + end_match.end()
                section = contents[start_match.start():end]
                sections.append(section)
                commands = re.split(r"(?m)^\$ .+\n", section)[1:]
                def command_complete(command):
                    statuses = list(re.finditer(r"(?m)^exit (-?\d+)$", command))
                    expected = list(re.finditer(r"(?m)^expected (nonzero|\d+); duration [^\n]+ \[end of command\]$", command))
                    if len(statuses) != 1 or len(expected) != 1:
                        return False
                    if statuses[0].end() >= expected[0].start():
                        return False
                    status = int(statuses[0].group(1))
                    want = expected[0].group(1)
                    return status > 0 if want == "nonzero" else status == int(want)

                if (not section.endswith(f"=== stage {stage}: PASSED ===\n")
                        or not commands
                        or not any(re.search(r"(?m)^exit 0$", command) for command in commands)
                        or not all(command_complete(command) for command in commands)):
                    complete_sections = False
            else:
                complete_sections = False
                sections.append(f"UNEXECUTED: {stage} has no complete log section\n")
        passed = complete_sections and all(RESULTS.get(stage) == "PASSED" for stage in stages)
        all_passed = all_passed and passed
        (dest / f"{group}.log").write_text("".join(sections) + (f"PASS {group}\n" if passed else f"INCOMPLETE {group}\n"))
    if all_passed:
        complete.write_text(json.dumps({"passed": True, "skipped": ["mutations"] if RESULTS.get("controls") == "LEFT OUT" else []}) + "\n")
    return all_passed


def parse_args(argv):
    """Returns True for --package-only. Anything else is a usage error."""
    args = list(argv)
    if args == []:
        return False
    if args == ["--package-only"]:
        return True
    print("usage: check.py [--package-only]", file=sys.stderr)
    raise SystemExit(2)


def selected_stages(package_only):
    if not package_only:
        return list(STAGES)
    names = [name for name, _ in STAGES]
    for excluded in EXCLUDED_BY_PACKAGE_ONLY:
        if excluded not in names:
            raise SystemExit(f"internal error: excluded stage {excluded} does not exist")
    return [(name, fn) for name, fn in STAGES if name not in EXCLUDED_BY_PACKAGE_ONLY]


def refuse_start(package_only):
    """Returns the reason this invocation must not start, or None."""
    if package_only and EVIDENCE_VAR in os.environ:
        return (f"--package-only refuses {EVIDENCE_VAR}: a partial run must never write evidence "
                "groups or a completion marker")
    if not package_only and os.environ.get(OUTER_GUARD):
        return (f"{OUTER_GUARD} is set: this is a nested unflagged run inside the exhaustive gate, "
                "use --package-only")
    return None


def failure_tail(bad):
    lines = []
    for name, result in bad.items():
        info = FAILURES.get(name, {})
        lines.append(f"FAILED STAGE {name}")
        lines.append(f"  command: {info.get('command') or '(none recorded)'}")
        lines.append(f"  cause: {info.get('cause') or result}")
    return lines


PLAN_RULE = "pure def plan_ok(charge: int): bool = charge >= 0 and charge <= NENTRY"
CONSUMER_ANCHOR = "markup.result_destroy(&first) // CONTROL: first result"


def main(argv=()):
    global OUT, LOG, RAVEN
    try:
        RAVEN = raven_home.raven()
    except ValueError:
        RAVEN = None
    if OUT is None:
        if RAVEN is None:
            raise SystemExit('missing bin/raven; run `mise run build:port-raven` first')
        OUT = Path(tempfile.mkdtemp(prefix="markup-cache-", dir=raven_home.output_dir())).resolve()
        LOG = OUT / "commands.log"
    global PACKAGE_ONLY
    PACKAGE_ONLY = parse_args(argv)
    refusal = refuse_start(PACKAGE_ONLY)
    if refusal:
        log(f"REFUSED: {refusal}")
        raise SystemExit(2)
    anchors = [("replay-" + name, path, old) for name, path, old, *_ in REPLAY_MUTANTS]
    anchors += [("native-" + name, path, old) for name, path, old, *_ in MUTANTS]
    anchors += [
        ("quint-plan", MODEL, PLAN_RULE),
        ("consumer-leak", PKG / "consumer/main.odin", CONSUMER_ANCHOR),
        ("false-boundary", PKG / "proofs/Verified.lean", "def chargeOf "),
        ("thread-race", PKG / "tsan_control/main.odin", 'atomic = os.args[1] == "sync"'),
    ]
    enabled = fault_controls.wanted("verify:markup-cache", anchors)
    plan = selected_stages(PACKAGE_ONLY)
    stages = [(name, (lambda fn=fn: fn(enabled=enabled)) if name in ("lean", "quint_replay", "tsan") else fn)
              for name, fn in plan if name != "controls" or enabled]
    if not enabled and any(name == "controls" for name, _ in plan):
        RESULTS["controls"] = "LEFT OUT"
    emit_evidence = not PACKAGE_ONLY
    log(f"artifacts {OUT}")
    log(f"checkout {ROOT}")
    if PACKAGE_ONLY:
        log("mode package-only, stages " + " ".join(n for n, _ in stages)
            + ", excluded " + " ".join(EXCLUDED_BY_PACKAGE_ONLY))
    else:
        log("mode exhaustive")
    exit_code = 1
    # Remove a previous success before any setup that can fail. A reused evidence
    # directory must never retain a completion marker from an earlier run.
    requested = os.environ.get(EVIDENCE_VAR) if emit_evidence else None
    if requested:
        dest = Path(requested)
        if not dest.is_absolute() or not dest.is_dir():
            log("EVIDENCE FAILED: EMAKI_CACHE_EVIDENCE must be an existing absolute directory")
            raise SystemExit(1)
        (dest / "complete.json").unlink(missing_ok=True)
        for group in EVIDENCE_GROUPS:
            (dest / f"{group}.log").write_text(f"UNEXECUTED: gate did not complete setup\nINCOMPLETE {group}\n")
    try:
        try:
            setup_scratch()
        except (OSError, subprocess.SubprocessError) as e:
            log(f"SETUP FAILED: {type(e).__name__}: {e}")
            for name, _ in stages:
                RESULTS[name] = "UNEXECUTED: scratch setup failed"
                FAILURES[name] = {"command": "python -B scripts/odin_paths.py", "cause": f"{type(e).__name__}: {e}"}
            if emit_evidence:
                write_evidence()
            write_manifest("FAILED")
            log("\n".join(failure_tail(RESULTS)))
            log(f"GATE FAILED: scratch setup failed; log {LOG}")
            raise SystemExit(1)
        log(f"run dir {RUN_DIR}")
        for name, fn in stages:
            log(f"=== stage {name} ===")
            LAST["command"] = None
            try:
                fn()
                RESULTS[name] = "PASSED"
            except Gate as e:
                RESULTS[name] = f"FAILED: {e}"
                FAILURES[name] = {"command": e.command or f"gate assertion (last command: {LAST['command']})",
                                  "cause": str(e)}
            except Unexecuted as e:
                RESULTS[name] = f"UNEXECUTED: {e}"
                FAILURES[name] = {"command": f"not run (last command: {LAST['command']})", "cause": str(e)}
            except Exception as e:  # a harness defect is a failure, never a pass
                RESULTS[name] = f"FAILED: harness error {type(e).__name__}: {e}"
                FAILURES[name] = {"command": f"harness (last command: {LAST['command']})",
                                  "cause": f"{type(e).__name__}: {e}"}
            log(f"=== stage {name}: {RESULTS[name]} ===")
            write_manifest("RUNNING")
            if emit_evidence:
                write_evidence()
        bad = {k: v for k, v in RESULTS.items() if v not in ("PASSED", "LEFT OUT")}
        if bad:
            log("GATE FAILED: " + json.dumps(bad, indent=1))
        else:
            exit_code = 0
        if emit_evidence:
            try:
                if not write_evidence():
                    exit_code = 1
                    bad["evidence"] = "one or more evidence groups are incomplete"
                    FAILURES["evidence"] = {"command": "write_evidence", "cause": bad["evidence"]}
                    log("EVIDENCE FAILED: one or more evidence groups are incomplete")
            except (Gate, OSError) as e:
                exit_code = 1
                bad["evidence"] = str(e)
                FAILURES["evidence"] = {"command": "write_evidence", "cause": str(e)}
                log("EVIDENCE FAILED: " + str(e))
        manifest = write_manifest("PASSED" if exit_code == 0 else "FAILED")
        log("manifest " + json.dumps(manifest, indent=1))
        if bad:
            log("\n".join(failure_tail(bad)))
        if exit_code == 0:
            log("PACKAGE CHECKS PASSED (repo_tests excluded by --package-only)" if PACKAGE_ONLY
                else "ALL CHECKS PASSED")
        else:
            log(f"GATE FAILED ({len(bad)} stage(s) not passed); log {LOG}")
    finally:
        if RUN_DIR is not None:
            shutil.rmtree(RUN_DIR, ignore_errors=True)
    raise SystemExit(exit_code)


if __name__ == "__main__":
    main(sys.argv[1:])
