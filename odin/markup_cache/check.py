"""Gate for odin/markup_cache.

From the checkout root, with the pinned Raven executable built (`mise run build:port-raven`):

    mise exec -- python -B odin/markup_cache/check.py

Everything runs in the foreground in a fresh .raven/markup-cache-<nonce> directory. Each command's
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

ROOT = Path.cwd()
PKG = Path("odin/markup_cache")
MARKUP = Path("odin/markup")
RAVEN = ROOT / ".raven/raven"
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TRACK = "-define:ODIN_TEST_TRACK_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
MODES = (("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
NAMESPACE = "Emaki.MarkupCache"
REQUIRED_FILES = [
    "budget.odin", "cache.odin", "index.odin", "render.odin", "cache_test.odin", "concurrency_test.odin",
    "fixtures_test.odin", "fault_test.odin", "support_test.odin", "consumer/main.odin",
    "tsan_control/main.odin", "proofs/Verified.lean", "proofs/Oracle.lean", "tests/oracle/oracle_test.odin",
    "design.md", "design-review.md", "implementation.md", "tests.md", "review.md",
]

HOME_ENV = dict(os.environ)
(ROOT / ".raven").mkdir(exist_ok=True)
OUT = Path(tempfile.mkdtemp(prefix="markup-cache-", dir=ROOT / ".raven")).resolve()
LOG = OUT / "commands.log"
COMMANDS = []
RESULTS = {}
NOTES = {}
RUN_DIR = None
BASE_ENV = dict(HOME_ENV)


class Gate(Exception):
    """A stage failed."""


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


def run(*args, expect=0, cwd=None, timeout=3600, env=None, label=None):
    """Runs one foreground command. `expect` is an exact status, or None for any nonzero."""
    argv = [str(a) for a in args]
    cwd = Path(cwd) if cwd else ROOT
    log(f"$ {shlex.join(argv)}")
    log(f"cwd {cwd}")
    started = time.time()
    try:
        proc = subprocess.run(argv, cwd=cwd, env={**BASE_ENV, **(env or {})}, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired as e:
        out = e.stdout.decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        log(out)
        log(f"exit timeout after {timeout}s")
        fail(f"timeout after {timeout}s: {' '.join(argv)}")
    except OSError as e:
        log(f"exit not started: {e}")
        fail(f"cannot execute {argv[0]}: {e}")
    took = time.time() - started
    log(proc.stdout)
    want = "nonzero" if expect is None else str(expect)
    log(f"exit {proc.returncode}")
    log(f"expected {want}; duration {took:.1f}s [end of command]")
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


def pin_mise_lean():
    """Puts the mise-pinned Lean ahead of any elan or brew shim on PATH."""
    found = shutil.which("lean", path=BASE_ENV.get("PATH"))
    if found and "/mise/" in found:
        return
    try:
        where = subprocess.run(["mise", "where", "github:leanprover/lean4"], cwd=ROOT, env=BASE_ENV, text=True,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return
    prefix = Path(where.stdout.strip()) if where.returncode == 0 and where.stdout.strip() else None
    for sub in ("bin", "."):
        if prefix and (prefix / sub / "lean").is_file():
            BASE_ENV["PATH"] = f"{(prefix / sub).resolve()}{os.pathsep}{BASE_ENV.get('PATH', '')}"
            return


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
    m = re.search(r"Finished (\d+) tests?", output)
    if not m or int(m.group(1)) == 0:
        fail(f"{what}: no tests ran")
    n = int(m.group(1))
    success = "The test was successful" if n == 1 else "All tests were successful"
    if success not in output or re.search(r"\d+ tests? failed", output):
        fail(f"{what}: failures reported")
    if want is not None and n != want:
        fail(f"{what}: ran {n} tests, expected {want}")
    if re.search(r"skipp", output, re.I):
        fail(f"{what}: skipped tests reported")
    if re.search(r"^\[(ERROR|WARNING|FATAL)\s*\]", output, re.M):
        fail(f"{what}: error or warning records in the runner output")
    return n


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
    pin_mise_lean()
    for t in ("odin", "quint", "lean", "otool", "mise"):
        log(f"tool {t}: {tool(t)}")
    ver = run("odin", "version").stdout
    if "dev-2026-12" not in ver:
        fail(f"Odin dev-2026-12 is required, found {ver.strip()}")
    if not RAVEN.is_file() or not os.access(RAVEN, os.X_OK):
        fail("missing .raven/raven; run `mise run build:port-raven` first")
    if "0.35.0" not in run("quint", "--version").stdout:
        fail("Quint 0.35.0 is required")
    lean = subprocess.run([tool("lean"), "--version"], cwd=ROOT, env=BASE_ENV, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=60)
    if lean.returncode != 0 or "Lean" not in lean.stdout:
        fail(f"lean at {tool('lean')} does not run ({lean.stdout.strip()!r})")
    run("lean", "--version")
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


def stage_lean():
    global VECTORS
    verified = PKG / "proofs/Verified.lean"
    names = theorem_names(verified)
    _, env = lean_prove(verified, "lean")
    olean = Path(env["LEAN_PATH"])
    run("lean", f"--root={ROOT / PKG / 'proofs'}", "-DwarningAsError=true", "-o", olean / "Verified.olean", verified,
        env=env, label="lean olean (warnings are errors)")
    audit = OUT / "lean/Axioms.lean"
    audit.write_text("import Verified\n" + "".join(f"#print axioms {NAMESPACE}.{n}\n" for n in names))
    out = run("lean", audit, env=env, label="lean axioms").stdout
    reports = re.findall(rf"'({re.escape(NAMESPACE)}\.[\w.']+)' (does not depend on any axioms|depends on axioms: \[([^\]]*)\])", out)
    if {r[0].removeprefix(NAMESPACE + ".") for r in reports} != set(names):
        fail("axiom report does not cover exactly the named theorems")
    for name, _, axs in reports:
        used = {a.strip() for a in axs.split(",") if a.strip()}
        if not used <= ALLOWED_AXIOMS:
            fail(f"{name} depends on {sorted(used - ALLOWED_AXIOMS)}")
    log(f"lean: {len(names)} theorems audited: {names}")
    vec = run("lean", "--run", PKG / "proofs/Oracle.lean", env=env, label="oracle vectors").stdout
    lines = [l for l in vec.splitlines() if l.split(" ", 1)[0] in ("plan", "fold")]
    families = {l.split(" ", 1)[0] for l in lines}
    if families != {"plan", "fold"} or len(lines) != len(set(lines)):
        fail(f"vector families incomplete or duplicated: {sorted(families)}")
    if len(lines) != len([l for l in vec.splitlines() if l.strip()]):
        fail("unexpected non-vector output from Oracle.lean")
    VECTORS = OUT / "vectors.txt"
    VECTORS.write_text("\n".join(lines) + "\n")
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


def stage_quint_replay():
    raise Unexecuted(
        "cache.qnt, the Rust-backend directed and random ITF traces, strict production replay "
        "(tests/replay), raven quint shrink and the ITF corruption controls are not implemented; "
        "no claim is made about concurrent protocol replay beyond the native thread tests")


def stage_tsan():
    if sys.platform != "darwin" or platform.machine() != "arm64":
        raise Unexecuted("the ThreadSanitizer gate is defined for macOS arm64 only")
    # Lean also ships a clang without the macOS sanitizer runtime. Only
    # change tool resolution for Odin commands that link the TSan runtime.
    clang = Path(run("/usr/bin/xcrun", "--find", "clang", label="Apple Clang").stdout.strip())
    if not clang.is_absolute() or not clang.is_file():
        fail("xcrun did not return an installed Clang")
    env = {"PATH": str(clang.parent) + os.pathsep + BASE_ENV["PATH"]}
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
    ("hit-promotion", PKG / "render.odin", "if !pin(st, e) {",
     "if st.count > 1 && st.fifo[st.head] == e {\n\t\t\t\tst.fifo[st.head] = nil\n\t\t\t\tst.head = (st.head + 1) % MAX_ENTRIES\n"
     "\t\t\t\tst.fifo[(st.head + st.count - 1) % MAX_ENTRIES] = e\n\t\t\t}\n\t\t\tif !pin(st, e) {",
     "fifo_has_no_hit_promotion"),
    ("joined-retry", PKG / "render.odin", "&& key_equal(f.key, key) {", "&& key_equal(f.key, key) && false {",
     "duplicate_cold_misses_coalesce_into_one_host_call"),
    ("can-commit", PKG / "render.odin", "can_commit := !st.closed && f.epoch == st.epoch && f.decision == .Pending",
     "can_commit := true", "stale_success_after_recheck_is_not_published"),
    ("temporary-cached", PKG / "render.odin", "transient := ctx.outcome == .Temporary", "transient := false",
     "rejected_is_cached_and_temporary_is_not"),
    ("negative-as-text", PKG / "render.odin", "return m.Reply{status = e.status}",
     'return m.Reply{status = .Text, text = "x"}', "rejected_is_cached_and_temporary_is_not"),
]
UNEXECUTED_CONTROLS = [
    "omit a reader pin at acquisition (needs the replay per-step reference count)",
    "corrupt one ITF observable and an unknown ITF operation tag (needs the replay)",
    "admit oversized in Quint while keeping safe unchanged (needs cache.qnt)",
]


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
        proc = control_test(tree, f"control-{mid}", None)
        if re.search(r"\bError:", proc.stdout) and "Finished" not in proc.stdout:
            fail(f"control {mid}: the mutant did not build ({rel})")
        # A test name can also appear in a successful run or in compiler output.
        # Require the runner's failed-test summary to identify the detector.
        if proc.returncode == 0 or not re.search(r"^\s*-\s+markup_cache\." + re.escape(expected) + r"\s", proc.stdout, re.M):
            fail(f"control {mid}: runner did not report {expected} as a failed test")
        log(f"control {mid}: detected by {expected}")
    # The consumer leak control: skipping one result_destroy must be reported by the tracker.
    tree = control_tree("consumer-leak")
    path = tree / PKG / "consumer/main.odin"
    text = path.read_text()
    old = "markup.result_destroy(&first) // CONTROL: first result"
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
    if UNEXECUTED_CONTROLS:
        raise Unexecuted("controls not executed: " + "; ".join(UNEXECUTED_CONTROLS))


# ---------------------------------------------------------------------------------------------
def stage_markup_gate():
    proc = run(sys.executable, "-B", MARKUP / "check.py", label="existing markup gate")
    if "ALL CHECKS PASSED" not in proc.stdout:
        fail("the existing markup gate did not report ALL CHECKS PASSED")


def stage_repo_tests():
    run("mise", "run", "test", timeout=10800, label="mise run test")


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
    manifest = {"status": status, "log": str(LOG), "out": str(OUT), "commands": len(COMMANDS), "stages": RESULTS,
                "notes": NOTES}
    (OUT / "manifest.json").write_text(json.dumps({**manifest, "detail": COMMANDS}, indent=1))
    return manifest


EVIDENCE_GROUPS = {
    "debug": ("preflight", "structure", "tests"),
    "speed": ("tests",),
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
        return
    dest = Path(requested)
    if not dest.is_absolute() or not dest.is_dir():
        raise Gate("EMAKI_CACHE_EVIDENCE must be an existing absolute directory")
    complete = dest / "complete.json"
    complete.unlink(missing_ok=True)
    contents = LOG.read_text()
    all_passed = True
    for group, stages in EVIDENCE_GROUPS.items():
        sections = []
        complete_sections = True
        for stage in stages:
            start = contents.find(f"=== stage {stage} ===")
            end_marker = f"=== stage {stage}: "
            end = contents.find(end_marker, start + 1) if start >= 0 else -1
            if end >= 0:
                end = contents.find("\n", end)
            if start >= 0 and end >= 0:
                section = contents[start:end + 1]
                sections.append(section)
                if (not section.endswith(f"=== stage {stage}: PASSED ===\n")
                        or not re.search(r"^\$ .+", section, re.MULTILINE)
                        or not re.search(r"^exit 0$", section, re.MULTILINE)):
                    complete_sections = False
            else:
                complete_sections = False
                sections.append(f"UNEXECUTED: {stage} has no complete log section\n")
        passed = complete_sections and all(RESULTS.get(stage) == "PASSED" for stage in stages)
        all_passed = all_passed and passed
        (dest / f"{group}.log").write_text("".join(sections) + (f"PASS {group}\n" if passed else f"INCOMPLETE {group}\n"))
    if all_passed:
        complete.write_text(json.dumps({"passed": True, "skipped": []}) + "\n")


def main():
    log(f"artifacts {OUT}")
    log(f"checkout {ROOT}")
    exit_code = 1
    # Remove a previous success before any setup that can fail. A reused evidence
    # directory must never retain a completion marker from an earlier run.
    requested = os.environ.get("EMAKI_CACHE_EVIDENCE")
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
            for name, _ in STAGES:
                RESULTS[name] = "UNEXECUTED: scratch setup failed"
            write_evidence()
            write_manifest("FAILED")
            log(f"GATE FAILED: scratch setup failed; log {LOG}")
            raise SystemExit(1)
        log(f"run dir {RUN_DIR}")
        for name, fn in STAGES:
            log(f"=== stage {name} ===")
            try:
                fn()
                RESULTS[name] = "PASSED"
            except Gate as e:
                RESULTS[name] = f"FAILED: {e}"
            except Unexecuted as e:
                RESULTS[name] = f"UNEXECUTED: {e}"
            except Exception as e:  # a harness defect is a failure, never a pass
                RESULTS[name] = f"FAILED: harness error {type(e).__name__}: {e}"
            log(f"=== stage {name}: {RESULTS[name]} ===")
            write_manifest("RUNNING")
            write_evidence()
        bad = {k: v for k, v in RESULTS.items() if v != "PASSED"}
        if bad:
            log("GATE FAILED: " + json.dumps(bad, indent=1))
        else:
            exit_code = 0
        try:
            write_evidence()
        except (Gate, OSError) as e:
            exit_code = 1
            bad["evidence"] = str(e)
            log("EVIDENCE FAILED: " + str(e))
        manifest = write_manifest("PASSED" if exit_code == 0 else "FAILED")
        log("manifest " + json.dumps(manifest, indent=1))
        log("ALL CHECKS PASSED" if exit_code == 0 else f"GATE FAILED ({len(bad)} stage(s) not passed); log {LOG}")
    finally:
        if RUN_DIR is not None:
            shutil.rmtree(RUN_DIR, ignore_errors=True)
    raise SystemExit(exit_code)


if __name__ == "__main__":
    main()
