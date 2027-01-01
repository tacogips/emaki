"""Gate for odin/typeset.

From the checkout root, with the pinned Raven executable built (`mise run build:port-raven`) and the
separately pinned Typst compiler on PATH:

    mise exec typst@0.15.1 -- bin/raven builds run -- python -B odin/typeset/check.py

or `mise run --jobs 1 verify:typeset`. Everything runs in the foreground in a fresh
typeset-<nonce> in the Raven output directory. Each command's argv, cwd, duration, expected and actual status and
complete combined output go to <out>/commands.log, and a JSON manifest with that absolute path and
one status per stage is printed last.

A stage is PASSED, FAILED or UNEXECUTED. The gate exits 0 only when every stage is PASSED. Every
stage runs even when an earlier one failed, to give complete feedback in one log.

The compiler path is resolved from PATH at run time and checked to report version 0.15.1. It is
written to a configuration file inside the private run directory, never into a source file. Scratch
lives beneath the hashed build root resolved by scripts/odin_paths.py. Controls run on copies inside
<out>/controls. No tracked file is edited.
"""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shlex
import signal
import shutil
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import formal_part
import raven_home
from mise_versions import quint_version
import check_modes  # noqa: E402
import lean_tools  # noqa: E402

ROOT = Path.cwd()
PKG = Path("odin/typeset")
MARKUP = Path("odin/markup")
CACHE = Path("odin/markup_cache")
SPAWN_ATTRS = Path("vendor/gekko/spawn_attrs")  # the only Gekko package the provider imports
RAVEN = None
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TRACK = "-define:ODIN_TEST_TRACK_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
MODES = check_modes.select(("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
NAMESPACE = "Emaki.Typeset"
COMPILER_VERSION = "0.15.1"
SEED = "194"
# The exact number of @(test) procedures per file. The total is the expected count in every mode.
TESTS_PER_FILE = {
    "grammar_test.odin": 15,
    "guard_test.odin": 11,
    "core_test.odin": 12,
    "process_test.odin": 21,
    "cache_test.odin": 6,
    "cache_flight_test.odin": 6,
    "png_format_test.odin": 4,
    "multiline_test.odin": 3,
    "support_test.odin": 0,
    "migration_test.odin": 3,
    "cleanup_test.odin": 3,
    "document_test.odin": 9,
    "document_raster_test.odin": 3,
    "spawn_test.odin": 1,
    "confine_test.odin": 11,
    "reason_test.odin": 8,
    "latex_test.odin": 8,
    "latex_rare_test.odin": 6,
}
EXPECTED_TESTS = sum(TESTS_PER_FILE.values())
REQUIRED_FILES = [
    "budget.odin", "confine.odin", "coverage.odin", "coverage_table.odin", "diagnostic.odin", "latex_symbols.odin",
    "source.odin", "tests/stall/main.odin", "confine_test.odin", "reason_test.odin", "emit.odin", "latex.odin", "layout.odin", "limits.odin", "math.odin", "model.odin", "png.odin",
    "run.odin", "stats.odin", "sys_darwin.odin", "sys_other.odin", "typeset.odin", "typst.odin",
    "inline.odin", "latex_math.odin", "latex_address.odin", "latex_delims.odin", "latex_rare.odin", "latex_rare_test.odin", "latex_float.odin", "latex_refs.odin", "latex_test.odin",
    "grammar_test.odin", "core_test.odin", "process_test.odin", "cache_test.odin", "support_test.odin",
    "cache_flight_test.odin", "png_format_test.odin", "multiline_test.odin",
    "migration_test.odin", "consumer/main.odin", "replay/main.odin", "proofs/Verified.lean", "proofs/Oracle.lean",
    "tests/oracle/oracle_test.odin", "typeset.qnt", "design.md",
    "cleanup_test.odin", "spawn_test.odin", "document.odin", "document_test.odin", "document_raster_test.odin", "document-grammar.md",
    "grammar.qnt", "tests/grammar/grammar_replay_test.odin",
    "collect.odin", "guard.odin", "compiler_darwin.odin", "guard_test.odin", "guard.qnt",
    "tests/guard/guard_replay_test.odin", "tests/orphan/main.odin",
]
MODEL = PKG / "typeset.qnt"
GRAMMAR = PKG / "grammar.qnt"
GUARD = PKG / "guard.qnt"
LAUNCH_TEXT = '''ulimit -t "$1" && ulimit -f "$2" || exit 71
shift 2
( exec 0<&3 3<&-; read -r line; kill -9 -$$ ) >/dev/null 2>&1 &
exec 3<&-
exec "$@"'''

FAMILIES = ("fits", "mul", "scale", "dims", "raw", "alloc", "axis", "fixedh", "page", "fold", "ordinal", "usable",
            "wrap", "pageset", "rerun", "allow")

HOME_ENV = dict(os.environ)
OUT = None
LOG = None
COMMANDS = []
RESULTS = {}
NOTES = {}
RUN_DIR = None
BASE_ENV = dict(HOME_ENV)
FAILURES = {}
LAST = threading.local()
LOG_LOCK = threading.Lock()
CONFIG = {"path": None, "compiler": None}
VECTORS = None


class Gate(Exception):
    """A stage failed. `command` names the failing command when one caused it."""

    command = None


class Unexecuted(Exception):
    """A stage could not or did not run: this also fails the gate."""


def log(text):
    with LOG_LOCK:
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
    command = shlex.join(argv)
    LAST.command = command

    def bad(message):
        error = Gate(message)
        error.command = command
        raise error

    child_env = {**BASE_ENV, **(env or {})}
    started = time.monotonic()
    heading = f"$ {command}\ncwd {cwd}"
    try:
        proc = subprocess.run(argv, cwd=cwd, env=child_env, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired as e:
        out = e.stdout.decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        log(f"{heading}\n{out}\nexit timeout after {timeout}s")
        bad(f"timeout after {timeout}s")
    except OSError as e:
        log(f"{heading}\nexit not started: {e}")
        bad(f"cannot execute {argv[0]}: {e}")
    took = time.monotonic() - started
    output = re.sub(r"(?m)^(\$ |exit |expected |=== stage )", r"| \1", proc.stdout)
    want = "nonzero" if expect is None else str(expect)
    log(f"{heading}\n{output}\nexit {proc.returncode}\nexpected {want}; duration {took:.1f}s [end of command]")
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
    """Every @(test) procedure, checked against the exact per-file enumeration."""
    names = []
    for f in pkg_files(tests=True):
        text = f.read_text()
        if not re.match(r"#\+test\n(#\+build darwin\n)?package typeset\n", text):
            fail(f"{f.name}: a test-only source must begin with #+test (then optionally #+build darwin) and package typeset")
        found = re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", text)
        attrs = len(re.findall(r"@\(test\)", text))
        if attrs != len(found):
            fail(f"{f.name}: {attrs} @(test) attributes but {len(found)} recognized test procedures")
        if f.name not in TESTS_PER_FILE:
            fail(f"{f.name}: test file is not enumerated in TESTS_PER_FILE")
        if len(found) != TESTS_PER_FILE[f.name]:
            fail(f"{f.name}: {len(found)} tests, expected exactly {TESTS_PER_FILE[f.name]}")
        names += found
    if len(names) != EXPECTED_TESTS or len(names) != len(set(names)):
        fail(f"expected {EXPECTED_TESTS} distinct tests, found {len(names)}")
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
    """True only for a clean isolated detector failure: a normal nonzero exit, no [FATAL] abort,
    exactly one finished test and the declared detector named in the failed-test summary."""
    if status == 0 or status < 0:
        return False
    if "[FATAL]" in output:
        return False
    summaries = re.findall(r"(?m)^Finished (\d+) tests? in [^\n]+\. .*$", output)
    if len(summaries) != 1 or summaries[0][0] != "1":
        return False
    return re.search(r"^\s*-\s+typeset\." + re.escape(expected) + r"\s", output, re.M) is not None


def odin_test(target, tag, mode_flags, names=None, expect=0, env=None, real=True):
    flags = [ONE, TRACK, FAIL_BAD]
    if real:
        flags += [f"-define:TYPESET_CONFIG={CONFIG['path']}", f"-define:TYPESET_FIXTURES={ROOT / 'tests/typeset/fixtures'}"]
    exe = OUT / tag
    run("odin", "check", target, "-no-entry-point", "-vet", label=f"check {tag}")
    run("odin", "build", target, "-build-mode:test", "-vet", *mode_flags, *flags, f"-out:{exe}",
        label=f"build {tag}")
    selection = ["-tests:" + ",".join(f"typeset.{n}" for n in names)] if names else []
    return run(exe, *selection, expect=expect, env=env, label=f"odin test {tag}")


def copy_ignore():
    return shutil.ignore_patterns("*.pyc", "__pycache__")


def copy_trees(dest, dirs=(MARKUP, CACHE, PKG, SPAWN_ATTRS)):
    """A byte-checked copy of the production package directories."""
    for d in dirs:
        shutil.copytree(ROOT / d, dest / d, ignore=copy_ignore())
        for f in (ROOT / d).rglob("*"):
            if f.is_file() and "__pycache__" not in f.parts:
                if (dest / f.relative_to(ROOT)).read_bytes() != f.read_bytes():
                    fail(f"copy of {f} differs")


def only_libsystem(exe):
    lines = run("otool", "-L", exe, label="otool").stdout.splitlines()
    libs = [l.strip().split(" ")[0] for l in lines if l.startswith(("\t", " "))]
    libs = [l for l in libs if l and not l.startswith("exit")]
    if set(libs) != {"/usr/lib/libSystem.B.dylib"}:
        fail(f"{exe} links beyond libSystem: {libs}")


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
    if not RAVEN.is_file() or not os.access(RAVEN, os.X_OK):
        fail('missing bin/raven; run `mise run build:port-raven` first')
    quint = run("quint", "--version").stdout.strip()
    if quint != quint_version():
        fail(f"Quint version differs from the mise pin: {quint!r}")
    run(tool("lean"), "--version")
    # The compiler comes from the pinned mise environment, never from a source file.
    typst = shutil.which("typst", path=BASE_ENV.get("PATH"))
    if typst is None:
        fail(f"typst {COMPILER_VERSION} is not on PATH; run through `mise exec typst@{COMPILER_VERSION} -- ...`")
    typst = str(Path(typst).resolve())
    version = run(typst, "--version").stdout
    if f"typst {COMPILER_VERSION}" not in version:
        fail(f"typst {COMPILER_VERSION} is required, found {version.strip()}")
    scratch = RUN_DIR / "scratch"
    scratch.mkdir()
    # The program that the tests run in place of the compiler when they need a child.
    stall = OUT / "stall"
    run("odin", "check", PKG / "tests/stall", "-vet", label="check stall program")
    run("odin", "build", PKG / "tests/stall", "-vet", "-o:none", f"-out:{stall}", label="build stall program")
    cfg = RUN_DIR / "typeset.cfg"
    cfg.write_text(f"{typst}\n{scratch}\n{stall}\n")
    CONFIG.update(path=str(cfg), compiler=typst, stall=stall)
    log(f"output {OUT}")


def stage_structure():
    missing = [f for f in REQUIRED_FILES if not (ROOT / PKG / f).is_file()]
    if missing:
        fail(f"missing required files: {missing}")
    names = test_names()
    log(f"{len(names)} tests: {names}")
    launcher_paths = [f.name for f in pkg_files(tests=False) for _ in re.finditer(r'"/bin/', f.read_text())]
    confine = (PKG / "confine.odin").read_text()
    if launcher_paths != ["confine.odin"] or 'LAUNCHER :: "/bin/dash"' not in confine or (
        f"LAUNCH_TEXT :: `{LAUNCH_TEXT}`" not in confine
    ):
        fail("the fixed launcher path or shell text differs from the reviewed command")
    for f in pkg_files(tests=False):
        for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', f.read_text(), re.M):
            if not (imp.startswith(("base:", "core:")) or imp in ("../markup", "../markup_cache", "../../vendor/gekko/spawn_attrs")):
                fail(f"{f.name}: production import {imp} is not base, core, ../markup, ../markup_cache or spawn_attrs")
        text = f.read_text()
        for banned in ("TODO", "unimplemented", "popen", "/bin/sh", "execve", "core:os/os2", "core:c/libc"):
            if banned in text:
                fail(f"{f.name}: contains {banned}")
    # No absolute local path is encoded anywhere in the package or its fixtures.
    for f in [*(ROOT / PKG).rglob("*"), *(ROOT / "tests/typeset").rglob("*")]:
        if f.is_file() and f.suffix in (".odin", ".py", ".lean", ".qnt", ".md") and "__pycache__" not in f.parts:
            for line in f.read_text(errors="replace").splitlines():
                if re.search(r"/(Users|Volumes|opt/homebrew|home)/", line):
                    fail(f"{f.relative_to(ROOT)}: encodes a local path: {line.strip()}")


def stage_deps():
    base = (sys.executable, "-B", DEPS)
    forbid = ("--forbid", "vendor/raven")
    lib = run(*base, PKG, "--forbid-tests-under", "odin", *forbid, "--forbid", PKG / "consumer", "--forbid",
              PKG / "replay", label="deps library")
    con = run(*base, PKG / "consumer", "--forbid-tests-under", "odin", *forbid, "--require", PKG, "--require",
              CACHE, "--require", MARKUP, label="deps consumer")
    want = {
        "library": (lib, {str(PKG), str(CACHE), str(MARKUP), str(SPAWN_ATTRS)}),
        "consumer": (con, {str(PKG), str(CACHE), str(MARKUP), str(SPAWN_ATTRS), str(PKG / "consumer")}),
    }
    for what, (proc, expected) in want.items():
        dirs = {l.strip() for l in proc.stdout.splitlines() if l.strip() and not l.startswith(("exit ", "$ "))}
        if dirs != expected:
            fail(f"deps {what}: local directories {sorted(dirs)} != exactly {sorted(expected)}")
    rep = run(*base, PKG / "replay", "--require", PKG, label="deps replay")
    dirs = {l.strip() for l in rep.stdout.splitlines() if l.strip() and not l.startswith(("exit ", "$ "))}
    if {d for d in dirs if d.startswith("vendor/gekko")} != {str(SPAWN_ATTRS)}:
        fail(f"deps replay: Gekko closure {sorted(dirs)} is not exactly {SPAWN_ATTRS}")
    if not {str(PKG), str(CACHE), str(MARKUP), str(PKG / "replay")} <= dirs:
        fail(f"deps replay: closure {sorted(dirs)} lacks the typeset, markup_cache, markup or replay directory")


def stage_tests():
    names = test_names()
    for tgt in (PKG, PKG / "consumer", PKG / "replay"):
        extra = ("-no-entry-point",) if tgt == PKG else ()
        run("odin", "check", tgt, "-vet", *extra, label=f"check {tgt.name}")
    for target in ("linux_amd64", "windows_amd64"):
        run("odin", "check", PKG, "-vet", "-no-entry-point", f"-target:{target}", label=f"check {target}")
    counts = {}
    for mode, flags in MODES:
        proc = odin_test(PKG, f"tests-{mode}", flags)
        counts[mode] = finished(proc.stdout, f"tests -o:{mode}", EXPECTED_TESTS)
    NOTES["tests"] = counts
    NOTES["test_names"] = names
    for required in ("original_standalone_typst_renders_one_page", "deadline_kills_and_reaps_the_child_then_a_retry_succeeds",
                     "an_attached_duplicate_joins_the_single_flight", "every_reachable_state_keeps_the_publication_invariants",
                     "allocation_failures_leave_nothing_behind"):
        if required not in names:
            fail(f"required test {required} is missing")


def stage_consumer():
    for mode, flags in MODES:
        exe = OUT / f"consumer-{mode}"
        run("odin", "build", PKG / "consumer", "-vet", *flags, f"-out:{exe}", label=f"build consumer {mode}")
        proc = run(exe, CONFIG["compiler"], RUN_DIR / "scratch", label=f"consumer {mode}")
        if "consumer: ok" not in proc.stdout or "consumer: leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"consumer -o:{mode}: no success line with a clean tracking allocator report")
        only_libsystem(exe)
    # Private identifiers are not reachable from another package, public ones are.
    probe_root = OUT / "stage/probe"
    shutil.rmtree(probe_root, ignore_errors=True)
    copy_trees(probe_root)
    for ident, ok in (("render", True), ("render_cached", True), ("flight_step", True), ("run_request", False),
                      ("Hooks", False), ("translate", False), ("png_validate", False), ("Frame", False),
                      ("compiler_admit", False), ("Stops", True), ("COMPILER_PIN", True)):
        d = probe_root / PKG / f"probe_{ident}"
        d.mkdir()
        (d / "main.odin").write_text(f'package main\n\nimport typeset ".."\n\nmain :: proc() {{\n\t_ = typeset.{ident}\n}}\n')
        proc = run("odin", "check", d, "-vet", expect=0 if ok else None, label=f"probe typeset.{ident}")
        if not ok and ident not in proc.stdout:
            fail(f"private probe for {ident} failed without naming the identifier")
        shutil.rmtree(d)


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


REQUIRED_THEOREMS = (
    "fits_iff", "fits_no_wrap", "mulCapped_eq", "scalePx_eq", "scalePx_bound", "rawSize_spec", "rawSize_le",
    "foldCap_sum", "foldCap_cap", "foldCap_complete", "admitPage_spec", "admitPage_inv", "admitPages_inv",
    "axisMatches_fixed", "axisMatches_auto", "useFixedHeight_mono", "useFixedHeight_boundary", "consume_progress",
    "depthRun_bound", "itemOrdinal_range", "usableWidth_pos", "wrapLines_sufficient",
    "pageSet_complete", "pageSet_missing", "reruns_cost", "allowance_fits",
)


def stage_lean(enabled=True):
    global VECTORS
    verified = PKG / "proofs/Verified.lean"
    names = theorem_names(verified)
    for required in REQUIRED_THEOREMS:
        if required not in names:
            fail(f"required theorem {required} is missing")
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
    lines = [l for l in vec.splitlines() if l.split(" ", 1)[0] in FAMILIES]
    families = {l.split(" ", 1)[0] for l in lines}
    if families != set(FAMILIES) or len(lines) != len(set(lines)):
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
    copy.write_text(src + f"\ntheorem {NAMESPACE}.false_boundary : {NAMESPACE}.fits 10 10 1 = true := by decide\n")
    proc, _ = lean_prove(copy, "controls/lean-false", expect=None)
    if f"Verified.lean:{false_line}" not in proc.stdout and "false_boundary" not in proc.stdout:
        fail("false theorem control failed without naming the appended theorem")
    if re.search(r"unknown (identifier|constant)|unexpected token|expected '", proc.stdout):
        fail("false theorem control failed to elaborate instead of failing to prove")


def stage_oracle():
    if VECTORS is None or not VECTORS.is_file():
        fail("no oracle vectors (the lean stage did not produce them)")
    names = ["typeset_oracle"]
    lines = [l for l in VECTORS.read_text().splitlines() if l]
    for fam in FAMILIES:
        n = sum(l.split(" ", 1)[0] == fam for l in lines)
        if n < 10:
            fail(f"too few {fam} vectors: {n}")
    maxima = sum("18446744073709551615" in l for l in lines)
    zeros = sum(re.search(r" 0( |$)", l) is not None for l in lines)
    if maxima < 40 or zeros < 40:
        fail(f"boundary coverage is thin: maxima={maxima} zeros={zeros}")
    for mode, flags in MODES:
        stage = OUT / f"stage/oracle-{mode}"
        shutil.rmtree(stage, ignore_errors=True)
        stage.mkdir(parents=True)
        for d in (MARKUP, CACHE, SPAWN_ATTRS):
            shutil.copytree(ROOT / d, stage / d, ignore=copy_ignore())
        pkg = stage / PKG
        pkg.mkdir(parents=True)
        for f in pkg_files(tests=False):
            shutil.copy(f, pkg / f.name)
        shutil.copy(ROOT / PKG / "tests/oracle/oracle_test.odin", pkg / "oracle_test.odin")
        (pkg / "oracle_path_test.odin").write_text(f'#+test\npackage typeset\n\nVECTORS_PATH :: "{VECTORS}"\n')
        proc = odin_test(pkg, f"oracle-{mode}", flags, names=names, real=False)
        finished(proc.stdout, f"oracle -o:{mode}", 1)
        # A tampered vector must be detected by the same harness.
        if mode == "none":
            bad = OUT / "controls/oracle-bad.txt"
            bad.parent.mkdir(parents=True, exist_ok=True)
            tampered = list(lines)
            i = next(i for i, l in enumerate(tampered) if l.startswith("mul ") and l.split()[-1] != "x" and l.split()[-1] != "0")
            parts = tampered[i].split()
            parts[-1] = str(int(parts[-1]) + 1)
            tampered[i] = " ".join(parts)
            bad.write_text("\n".join(tampered) + "\n")
            (pkg / "oracle_path_test.odin").write_text(f'#+test\npackage typeset\n\nVECTORS_PATH :: "{bad}"\n')
            proc = odin_test(pkg, "oracle-tampered", flags, names=names, expect=None, real=False)
            if proc.returncode == 0 or "expected bad to be 0" not in proc.stdout:
                fail("tampered oracle vector was not reported against typeset_oracle")


# ---------------------------------------------------------------------------------------------
def replay_tree(name, mutant=None):
    """A staged tree with byte-checked production copies, the replay package and quint-odin."""
    tree = OUT / "stage" / name
    shutil.rmtree(tree, ignore_errors=True)
    for d in (MARKUP, CACHE, SPAWN_ATTRS):
        shutil.copytree(ROOT / d, tree / d, ignore=copy_ignore())
    pkg = tree / PKG
    shutil.copytree(ROOT / PKG, pkg, ignore=shutil.ignore_patterns("*.pyc", "__pycache__", "*_test.odin", "proofs", "tests", "consumer"))
    shutil.copytree(ROOT / "vendor/raven/quint-odin", tree / "vendor/raven/quint-odin", ignore=copy_ignore())
    for f in pkg_files(tests=False):
        if mutant is not None and f.name == Path(mutant[1]).name:
            continue
        if (pkg / f.name).read_bytes() != f.read_bytes():
            fail(f"staged copy of {f.name} differs from the checkout")
    if mutant is not None:
        mid, rel, old, new = mutant
        path = tree / rel
        text = path.read_text()
        if text.count(old) != 1:
            fail(f"mutant {mid}: target occurs {text.count(old)} times in {rel}, expected exactly once")
        path.write_text(text.replace(old, new))
    return tree


def build_replay(tree, tag, flags):
    binary = OUT / tag
    run("odin", "check", tree / PKG / "replay", "-vet", label=f"check replay {tag}")
    run("odin", "build", tree / PKG / "replay", "-vet", "-vet-packages:main,typeset", *flags, f"-out:{binary}",
        label=f"build replay {tag}")
    return binary


def itf_states(path):
    return json.loads(Path(path).read_text())["states"]


def num(v):
    return int(v["#bigint"]) if isinstance(v, dict) else int(v)


def with_num(v, n):
    return {"#bigint": str(n)} if isinstance(v, dict) else n


def first_diag(proc):
    return next((l for l in proc.stdout.splitlines() if " step " in l and " action " in l), "")


def expect_replay_mismatch(binary, trace, step_min, kind, field=None):
    proc = run(binary, trace, expect=1, label=f"replay control {Path(trace).name}")
    head = first_diag(proc)
    m = re.match(rf"{re.escape(str(trace))} step (\d+) action (\S+) kind {kind}$", head)
    if not m or int(m.group(1)) < step_min:
        fail(f"{Path(trace).name}: first diagnostic {head!r} is not a {kind} at step >= {step_min}")
    if field and not re.search(rf"field {re.escape(field)}: expected \S+ actual \S+", proc.stdout):
        fail(f"{Path(trace).name}: no field diagnostic for {field}")
    return proc


COVERAGE = re.compile(r"typeset_replay: states=(\d+) inits=(\d+) steps=(\d+) published=(\d+) cancelled=(\d+) "
                      r"worker_failed=(\d+) invalid=(\d+) temporary=(\d+) retries=(\d+) refused_pages=(\d+) "
                      r"admitted_pages=(\d+) max_pages=(\d+) prepare=(\d+) launch=(\d+) exit=(\d+) abort=(\d+) "
                      r"reap=(\d+) page=(\d+) validate=(\d+) cleanup=(\d+) publish=(\d+) retry=(\d+)")
COV_FIELDS = ("states", "inits", "steps", "published", "cancelled", "worker_failed", "invalid", "temporary", "retries",
              "refused_pages", "admitted_pages", "max_pages", "prepare", "launch", "exit", "abort", "reap", "page",
              "validate", "cleanup", "publish", "retry")


def replay_trace(binary, trace, what):
    proc = run(binary, trace, label=f"replay {Path(trace).name}")
    finished_tracker = re.search(r"replay: tracker leaks=0 bad_frees=0", proc.stdout)
    m = COVERAGE.search(proc.stdout)
    if not m or not finished_tracker:
        fail(f"{what}: no coverage line or a dirty tracking allocator")
    return dict(zip(COV_FIELDS, map(int, m.groups())))


def stage_quint_replay(enabled=True):
    model = (ROOT / MODEL).resolve()
    base_tree = replay_tree("replay")
    binaries = {mode: build_replay(base_tree, f"replay-{mode}", flags) for mode, flags in MODES}
    formal_part.modelled(MODEL)
    directed = OUT / "directed"
    directed.mkdir()
    run("quint", "test", model, "--match", "Test$", "--backend", "rust", f"--seed={SEED}",
        "--out-itf", directed / "{test}.itf.json", label="quint test")
    declared = re.findall(r"^\s*run (\w+Test)\s*=", (ROOT / MODEL).read_text(), re.M)
    dtraces = sorted(directed.glob("*.itf.json"))
    got = {p.name.removesuffix(".itf.json") for p in dtraces}
    if len(declared) < 15 or got != set(declared):
        fail(f"directed trace set {sorted(got)} != declared runs {sorted(declared)}")
    rand = OUT / "random"
    rand.mkdir()
    run("quint", "run", model, "--backend", "rust", "--max-samples=40", "--n-traces=40", "--max-steps=80",
        f"--seed={SEED}", f"--out-itf={rand / '{seq}.itf.json'}", "--verbosity=1", label="quint random traces")
    rtraces = sorted(rand.glob("*.itf.json"))
    if len(rtraces) != 40:
        fail(f"expected 40 random traces, found {len(rtraces)}")
    shapes = {json.dumps([[s["op"], s["aok"], num(s["akind"]), num(s["aw"]), num(s["ah"]), num(s["an"])]
                          for s in itf_states(t)]) for t in rtraces}
    if len(shapes) < 30:
        fail(f"random traces are not diverse: {len(shapes)} distinct of {len(rtraces)}, "
             f"state counts {sorted(len(itf_states(t)) for t in rtraces)}")
    all_traces = dtraces + rtraces
    total_states = sum(len(itf_states(t)) for t in all_traces)
    need_ops = {"init", "prepare", "launch", "exit", "abort", "reap", "page", "validate", "cleanup", "publish", "retry"}
    seen_ops = {s["op"] for t in dtraces for s in itf_states(t)}
    if not need_ops <= seen_ops:
        fail(f"directed traces do not cover operations {sorted(need_ops - seen_ops)}")
    for mode, _flags in MODES:
        totals = {k: 0 for k in COV_FIELDS}
        for t in all_traces:
            cov = replay_trace(binaries[mode], t, f"replay {t.name} -o:{mode}")
            for k in COV_FIELDS:
                totals[k] += cov[k] if k != "max_pages" else 0
                if k == "max_pages":
                    totals[k] = max(totals[k], cov[k])
        if totals["states"] != total_states:
            fail(f"replay -o:{mode}: consumed {totals['states']} states, ITF traces hold {total_states}")
        for k in ("published", "cancelled", "worker_failed", "invalid", "temporary", "retries", "refused_pages",
                  "admitted_pages", "prepare", "launch", "exit", "abort", "reap", "page", "validate", "cleanup",
                  "publish", "retry"):
            if totals[k] <= 0:
                fail(f"replay -o:{mode}: coverage {k} is zero")
        if totals["max_pages"] < 32:
            fail(f"replay -o:{mode}: the 32 page cap was never reached (max {totals['max_pages']})")
        log(f"replay -o:{mode}: {len(all_traces)} traces, {total_states} states, coverage {totals}")
    witnesses = re.findall(r"^\s*val (no_\w+)\s*(?::[^=\n]+)?=", (ROOT / MODEL).read_text(), re.M)
    if len(witnesses) < 5:
        fail("no reachability witnesses in the model")
    # The directed count-cap trace reaches 32 pages. Reuse this deterministic
    # witness instead of searching thousands of random traces for two pages.
    count_cap = next(t for t in dtraces if t.name == "pageCountCapTest.itf.json")
    if "no_second_page" not in witnesses or not any(num(s["f"]["pages"]) >= 2 for s in itf_states(count_cap)):
        fail("the directed trace did not witness two admitted pages")
    witnesses.remove("no_second_page")
    for name in witnesses:
        w = run("quint", "run", model, "--backend", "rust", f"--invariant={name}", "--max-samples=10000",
                "--max-steps=40", f"--seed={SEED}", "--verbosity=1", expect=1, label=f"witness {name}")
        if "[violation]" not in w.stdout:
            fail(f"witness {name} was not reached")
    # Altered expected observables in directed traces must be reported as state mismatches.
    ctl = OUT / "controls/itf"
    ctl.mkdir(parents=True, exist_ok=True)
    publish = next(t for t in dtraces if t.name == "publishTest.itf.json")
    last = len(itf_states(publish)) - 1
    for field in ("pixels", "phase", "published", "verdict", "reaps"):
        data = json.loads(publish.read_text())
        rec = data["states"][last]["f"]
        if isinstance(rec[field], bool):
            rec[field] = not rec[field]
        else:
            # the final phase is 8, the last valid one, so the phase is lowered and every other field raised
            rec[field] = with_num(rec[field], num(rec[field]) + (-1 if field == "phase" else 1))
        path = ctl / f"altered-{field}.itf.json"
        path.write_text(json.dumps(data))
        for mode, _flags in MODES:
            expect_replay_mismatch(binaries[mode], path, last, "STATE_MISMATCH", field)
    data = json.loads(publish.read_text())
    data["states"][2]["op"] = "bogus"
    bogus = ctl / "unknown-op.itf.json"
    bogus.write_text(json.dumps(data))
    proc = run(binaries["none"], bogus, expect=1, label="replay control unknown-op")
    if not re.match(rf"{re.escape(str(bogus))} step 2 action \S+ kind DECODE$", first_diag(proc)):
        fail(f"unknown-op control: first diagnostic {first_diag(proc)!r} is not DECODE at step 2")
    data = json.loads(publish.read_text())
    # state 1 is prepare, which does not use kind
    data["states"][1]["akind"] = with_num(data["states"][1]["akind"], 1)
    unused = ctl / "unused-input.itf.json"
    unused.write_text(json.dumps(data))
    proc = run(binaries["none"], unused, expect=1, label="replay control unused-input")
    if " kind DECODE" not in first_diag(proc):
        fail("an operation carrying an unused input was not rejected at decoding")
    # The checked in minimized regression pair: the valid trace replays and its altered twin diverges.
    traces = ROOT / "tests/typeset/traces"
    for mode, _flags in MODES:
        replay_trace(binaries[mode], traces / "missing-last-page.itf.json", f"missing last page -o:{mode}")
        replay_trace(binaries[mode], traces / "prepare.itf.json", f"minimized valid trace -o:{mode}")
        expect_replay_mismatch(binaries[mode], traces / "prepare-altered-phase.itf.json", 1, "STATE_MISMATCH", "phase")
    if not enabled:
        return
    # Production mutants that only the replay can see.
    by_name = {t.name: t for t in dtraces}
    for mid, rel, old, new, trace_name, field in REPLAY_MUTANTS:
        mtree = replay_tree(f"mutant-{mid}", mutant=(mid, rel, old, new))
        mbinary = build_replay(mtree, f"replay-mutant-{mid}", ("-o:none", "-debug"))
        expect_replay_mismatch(mbinary, by_name[f"{trace_name}.itf.json"], 0, "STATE_MISMATCH", field)
        log(f"replay mutant {mid}: detected by {trace_name} field {field}")
    # A model that admits an oversized aggregate must violate its own safe invariant.
    qdir = OUT / "controls/quint"
    qdir.mkdir(parents=True, exist_ok=True)
    qsrc = (ROOT / MODEL).read_text()
    needle = PIXEL_GUARD
    if qsrc.count(needle) != 1:
        fail("cannot locate the aggregate pixel guard for the Quint control")
    qcopy = qdir / "typeset.qnt"
    qcopy.write_text(qsrc.replace(needle, "true,"))
    run("quint", "typecheck", qcopy, cwd=qdir, label="control quint typecheck")
    w = run("quint", "test", qcopy, "--match", "^aggregatePixelsTest$", "--backend", "rust",
            f"--seed={SEED}", expect=1, cwd=qdir, label="control quint dropped aggregate violation")
    if ("aggregatePixelsTest failed after 1 test(s)" not in w.stdout
            or not re.search(r"(?m)^\s*1 failed\s*$", w.stdout)
            or "Error [QNT508]: Expect condition does not hold true" not in w.stdout
            or ".expect(safe)" not in w.stdout):
        fail("the dropped aggregate Quint control did not fail the directed invariant assertion")


# ---------------------------------------------------------------------------------------------
REPLAY_MUTANTS = [
    ("undeclared-total", PKG / "model.odin", " && a.n == s.totals.pages", "",
     "missingLastPageTest", "verdict"),
    # (id, file, old, new, directed trace, mismatch field)
    ("signal-as-exit", PKG / "model.odin", "n.verdict = Verdict.Temporary if a.kind == 1 else Verdict.Worker_Failed",
     "n.verdict = Verdict.Worker_Failed", "signalDeathTest", "verdict"),
    ("cancel-as-timeout", PKG / "model.odin", "n.verdict = Verdict.Cancelled if a.kind == ABORT_CANCEL else Verdict.Temporary",
     "n.verdict = Verdict.Temporary", "cancelTest", "verdict"),
    ("skipped-reap", PKG / "model.odin", "n.phase, n.owned = .Reaped, false", "n.phase = .Reaped",
     "timeoutAbortTest", "owned"),
    ("dropped-aggregate-charge", PKG / "model.odin", "!fits(t.pixels, MAX_PIXELS, area) ||", "false ||",
     "aggregatePixelsTest", "pixels"),
]
NATIVE_MUTANTS = [
    ("incomplete-set", PKG / "limits.odin", " || u64(len(pages)) != total", "", "page_sets_must_be_complete"),
    ("silent-kill", PKG / "confine.odin", "kill -9 -$$", "kill -9 -- -$$", "closing_the_lifeline_ends_the_compiler"),
    ("no-cpu-limit", PKG / "confine.odin", 'ulimit -t "$1" && ', "", "a_loop_ends_without_polling"),
    ("forgotten-stop", PKG / "guard.odin", "s.count = stops_record(s.items[:], s.count, record)", "_ = record",
     "a_stopped_source_runs_once"),
    ("remembered-cancel", PKG / "guard.odin", "if cancelled(cfg) do return", "", "a_cancelled_run_is_not_remembered"),
    ("any-compiler", PKG / "compiler_darwin.odin", "if actual == expected else", "if true else",
     "the_compiler_is_checked"),
    # (id, file, old, new, test expected to fail)
    ("skipped-reap", PKG / "model.odin", "n.phase, n.owned = .Reaped, false", "n.phase = .Reaped",
     "no_path_publishes_early_or_with_a_live_child"),
    ("early-commit", PKG / "model.odin",
     "if s.phase != .Cleaned || s.verdict != .Pages || s.owned || s.scratch || s.totals.pages < 1 {",
     "if s.phase != .Validated || s.verdict != .Pages {", "no_path_publishes_early_or_with_a_live_child"),
    ("dropped-aggregate-charge", PKG / "model.odin", "!fits(t.pixels, MAX_PIXELS, area) ||", "false ||",
     "page_set_admission_is_atomic_per_page"),
    ("retained-temporary-failure", PKG / "model.odin", "attempts = s.attempts + 1,",
     "attempts = s.attempts + 1,\n\t\t\t\tverdict  = s.verdict,", "refused_pages_and_failures_map_to_their_verdicts"),
    ("wrapping-capacity-check", PKG / "limits.odin", "return used <= cap && amount <= cap - used", "return amount <= cap",
     "fits_and_mul_never_wrap"),
    ("unguarded-product-bound", PKG / "limits.odin", "if a > cap / b {", "if a >= cap / b {", "fits_and_mul_never_wrap"),
]


GRAMMAR_MUTANTS = [
    # (id, old, new, directed trace that must diverge), all in document.odin
    ("dropped-depth-guard", "if st.depth + st.base >= MAX_NEST {", "if false {", "depthGuardTest"),
    ("dash-priority", 'if at(s, i, "---") {', 'if at(s, i, "---") && false {', "dashPriorityTest"),
    ("unblanked-continuation", "if g.kind != .None && (indented || !g.blank) {",
     "if g.kind != .None && indented {", "continuationTest"),
]


def grammar_replay(tag, flags, traces, full, expect=0, mutant=None):
    """Stages the production package with the replay test and runs it over the given traces."""
    stage = OUT / "stage" / tag
    shutil.rmtree(stage, ignore_errors=True)
    stage.mkdir(parents=True)
    for d in (MARKUP, CACHE, SPAWN_ATTRS):
        shutil.copytree(ROOT / d, stage / d, ignore=copy_ignore())
    pkg = stage / PKG
    pkg.mkdir(parents=True)
    for f in pkg_files(tests=False):
        shutil.copy(f, pkg / f.name)
    shutil.copy(ROOT / PKG / "tests/grammar/grammar_replay_test.odin", pkg / "grammar_replay_test.odin")
    listing = stage / "traces.txt"
    listing.write_text("".join(f"{t}\n" for t in traces))
    states = sum(len(itf_states(t)) for t in traces)
    (pkg / "grammar_path_test.odin").write_text(
        f'#+test\npackage typeset\n\nGRAMMAR_TRACE_LIST :: "{listing}"\nGRAMMAR_STATES :: {states}\n'
        f'GRAMMAR_FULL :: {"true" if full else "false"}\n')
    if mutant is not None:
        mid, old, new = mutant
        path = pkg / "document.odin"
        text = path.read_text()
        if text.count(old) != 1:
            fail(f"grammar mutant {mid}: target occurs {text.count(old)} times, expected exactly once")
        path.write_text(text.replace(old, new))
    return odin_test(pkg, tag, flags, names=["typeset_grammar_replay"], expect=expect, real=False)


def expect_grammar_mismatch(proc, what):
    if "grammar mismatch" not in proc.stdout or not clean_detection(proc.stdout, proc.returncode,
                                                                    "typeset_grammar_replay"):
        fail(f"{what}: the replay did not report a clean grammar mismatch")


def stage_grammar_replay(enabled=True):
    model = (ROOT / GRAMMAR).resolve()
    formal_part.modelled(GRAMMAR)
    directed = OUT / "grammar-directed"
    directed.mkdir()
    run("quint", "test", model, "--match", "Test$", "--backend", "rust", f"--seed={SEED}",
        "--out-itf", directed / "{test}.itf.json", label="quint grammar test")
    declared = re.findall(r"^\s*run (\w+Test)\s*=", model.read_text(), re.M)
    dtraces = sorted(directed.glob("*.itf.json"))
    got = {p.name.removesuffix(".itf.json") for p in dtraces}
    if len(declared) < 17 or got != set(declared):
        fail(f"grammar trace set {sorted(got)} != declared runs {sorted(declared)}")
    rand = OUT / "grammar-random"
    rand.mkdir()
    run("quint", "run", model, "--backend", "rust", "--max-samples=40", "--n-traces=40", "--max-steps=80",
        f"--seed={SEED}", f"--out-itf={rand / '{seq}.itf.json'}", "--verbosity=1", label="quint grammar traces")
    rtraces = sorted(rand.glob("*.itf.json"))
    if len(rtraces) != 40:
        fail(f"expected 40 random grammar traces, found {len(rtraces)}")
    witnesses = re.findall(r"^\s*val (no_\w+)\s*(?::[^=\n]+)?=", model.read_text(), re.M)
    if not witnesses:
        fail("no reachability witnesses in the grammar model")
    for name in witnesses:
        w = run("quint", "run", model, "--backend", "rust", f"--invariant={name}", "--max-samples=10000",
                "--max-steps=40", f"--seed={SEED}", "--verbosity=1", expect=1, label=f"grammar witness {name}")
        if "[violation]" not in w.stdout:
            fail(f"grammar witness {name} was not reached")
    traces = ROOT / "tests/typeset/traces"
    for mode, flags in MODES:
        proc = grammar_replay(f"grammar-{mode}", flags, dtraces + rtraces, True)
        finished(proc.stdout, f"grammar replay -o:{mode}", 1)
        proc = grammar_replay(f"grammar-minimized-{mode}", flags, [traces / "grammar-depth.itf.json"], False)
        finished(proc.stdout, f"minimized grammar trace -o:{mode}", 1)
        proc = grammar_replay(f"grammar-altered-{mode}", flags, [traces / "grammar-depth-altered.itf.json"], False,
                              expect=None)
        expect_grammar_mismatch(proc, f"altered grammar trace -o:{mode}")
    if not enabled:
        return
    by_name = {t.name: t for t in dtraces}
    for mid, old, new, trace_name in GRAMMAR_MUTANTS:
        proc = grammar_replay(f"grammar-mutant-{mid}", ("-o:none", "-debug"), [by_name[f"{trace_name}.itf.json"]],
                              False, expect=None, mutant=(mid, old, new))
        expect_grammar_mismatch(proc, f"grammar mutant {mid}")
        log(f"grammar mutant {mid}: detected by {trace_name}")


def stage_guard_replay():
    model = (ROOT / GUARD).resolve()
    formal_part.modelled(GUARD)
    directory = OUT / "guard-traces"
    directory.mkdir()
    run("quint", "test", model, "--match", "Test$", "--backend", "rust", f"--seed={SEED}",
        "--out-itf", directory / "{test}.itf.json", label="guard directed traces")
    traces = sorted(directory.glob("*.itf.json"))
    if len(traces) != 5:
        fail("expected all five directed guard traces")
    run("quint", "run", model, "--backend", "rust", "--invariant=safe", "--max-samples=3000",
        "--max-steps=40", "--n-traces=40", f"--seed={SEED}", "--verbosity=1",
        f"--out-itf={directory / 'random-{seq}.itf.json'}", label="guard invariant and random traces")
    random = sorted(directory.glob("random-*.itf.json"))
    if len(random) != 40:
        fail("expected 40 random guard traces")
    traces += random
    # The directed model tests assert all four reachability witnesses.
    stage = OUT / "stage" / "guard"
    for d in (MARKUP, CACHE, SPAWN_ATTRS):
        shutil.copytree(ROOT / d, stage / d, ignore=copy_ignore())
    pkg = stage / PKG
    pkg.mkdir(parents=True)
    for f in pkg_files(tests=False):
        shutil.copy(f, pkg / f.name)
    shutil.copy(PKG / "tests/guard/guard_replay_test.odin", pkg)
    listing = stage / "traces.txt"
    listing.write_text("".join(f"{trace}\n" for trace in traces))
    states = sum(len(itf_states(t)) for t in traces)
    (pkg / "guard_path_test.odin").write_text(
        f'#+test\npackage typeset\n\nGUARD_TRACE_LIST :: "{listing}"\nGUARD_STATES :: {states}\n')
    staged_tests = [pkg / "guard_path_test.odin", pkg / "guard_replay_test.odin"]
    sources = [path.read_text() for path in staged_tests]
    try:
        for path, source in zip(staged_tests, sources):
            path.write_text(source.removeprefix("#+test\n"))
        run("odin", "check", pkg, "-no-entry-point", "-vet", label="type check staged guard replay")
    finally:
        for path, source in zip(staged_tests, sources):
            path.write_text(source)
    for mode, flags in MODES:
        proc = odin_test(pkg, f"guard-replay-{mode}", flags, names=["typeset_guard_replay"], real=False)
        finished(proc.stdout, f"guard replay -o:{mode}", 1)
    NOTES["guard_replay"] = {"directed": 5, "random": 40, "states": states}


def stage_orphan():
    target = PKG / "tests/orphan"
    exe = OUT / "orphan-parent"
    run("odin", "check", target, "-vet", label="check orphan parent")
    run("odin", "build", target, "-vet", "-o:none", f"-out:{exe}", label="build orphan parent")
    scratch = RUN_DIR / "orphan"
    scratch.mkdir()
    argv = [exe, CONFIG["stall"], scratch]

    def processes():
        result = subprocess.run(["ps", "-wwaxo", "pid=,ppid=,pgid=,comm="], capture_output=True,
                                text=True, check=True, timeout=1800, env=BASE_ENV)
        for row in result.stdout.splitlines():
            pid, ppid, pgid, comm = row.strip().split(None, 3)
            yield int(pid), int(ppid), int(pgid), comm

    group = None
    parent = None
    trace = OUT / "orphan-parent.log"
    try:
        with trace.open("w") as output:
            log(f"$ {shlex.join(map(str, argv))}\noutput {trace}")
            # Own and join the parent in this foreground check. Only the compiler
            # gets a separate group, through the public production render path.
            parent = subprocess.Popen(argv, stdout=output, stderr=subprocess.STDOUT, env=BASE_ENV)
            started = time.monotonic()
            while group is None and parent.poll() is None and time.monotonic() - started < 8:
                group = next((pid for pid, ppid, pgid, comm in processes()
                              if ppid == parent.pid and pid == pgid and comm == str(CONFIG["stall"])), None)
                if group is None:
                    time.sleep(0.01)
            if group is None:
                fail("stand-in did not enter its compiler process group")
            parent.kill()
            status = parent.wait(timeout=1800)
            log(f"exit {status} (intentional parent SIGKILL)")
            if status != -signal.SIGKILL:
                fail(f"unexpected orphan parent status {status}")
            until = time.monotonic() + 3
            while any(pgid == group for _, _, pgid, _ in processes()):
                if time.monotonic() >= until:
                    fail("the compiler group survived its parent")
                time.sleep(0.02)
            log(f"orphan compiler process group {group} ended")
    finally:
        try:
            if parent is not None:
                try:
                    if group is not None and any(pgid == group for _, _, pgid, _ in processes()):
                        try:
                            os.killpg(group, signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                finally:
                    if parent.poll() is None:
                        parent.kill()
                    log(f"orphan parent final exit {parent.wait(timeout=1800)}; log {trace}")
        finally:
            shutil.rmtree(scratch)

def control_tree(name):
    tree = OUT / "controls" / name
    shutil.rmtree(tree, ignore_errors=True)
    copy_trees(tree)
    return tree


def stage_controls():
    detectors = sorted({expected for _, _, _, _, expected in NATIVE_MUTANTS})
    original = control_tree("original")
    first = odin_test(original / PKG, "control-original-1", ("-o:none", "-debug"), names=detectors)
    finished(first.stdout, "unmodified control detectors", len(detectors))
    real_detectors = {"silent-kill", "no-cpu-limit", "forgotten-stop", "remembered-cancel", "any-compiler"}
    for mid, rel, old, new, expected in NATIVE_MUTANTS:
        tree = control_tree(mid)
        path = tree / rel
        text = path.read_text()
        if text.count(old) != 1:
            fail(f"control {mid}: target expression occurs {text.count(old)} times in {rel}, expected exactly once")
        path.write_text(text.replace(old, new))
        # The declared detector runs in isolation so one mutant cannot abort the whole runner.
        proc = odin_test(tree / PKG, f"control-{mid}", ("-o:none", "-debug"), names=[expected], expect=None, real=mid in real_detectors)
        if "Finished" not in proc.stdout:
            fail(f"control {mid}: the mutant did not build or the runner did not finish ({rel})")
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
    proc = run(exe, CONFIG["compiler"], RUN_DIR / "scratch", expect=1, label="leaky consumer")
    if "consumer: leaked" not in proc.stdout or "consumer: leaks=0" in proc.stdout:
        fail("the consumer leak was not reported by the tracking allocator")
    # Restoration: the unmodified copy passes again.
    selection = "-tests:" + ",".join(f"typeset.{name}" for name in detectors)
    again = run(OUT / "control-original-1", selection, label="restored baseline test binary")
    finished(again.stdout, "restored control detectors", len(detectors))


STAGES = [
    ("preflight", stage_preflight),
    ("structure", stage_structure),
    ("deps", stage_deps),
    ("tests", stage_tests),
    ("consumer", stage_consumer),
    ("lean", stage_lean),
    ("oracle", stage_oracle),
    ("quint_replay", stage_quint_replay),
    ("grammar_replay", stage_grammar_replay),
    ("guard_replay", stage_guard_replay),
    ("orphan", stage_orphan),
    ("controls", stage_controls),
]


def write_manifest(status):
    manifest = {"status": status, "log": str(LOG), "out": str(OUT), "commands": len(COMMANDS), "stages": RESULTS,
                "notes": NOTES}
    (OUT / "manifest.json").write_text(json.dumps({**manifest, "detail": COMMANDS}, indent=1))
    return manifest


PIXEL_GUARD = "s.pixels + w * h <= MAX_PIXELS,"
CONSUMER_ANCHOR = "markup.result_destroy(&first) // CONTROL: first result"


def main():
    global OUT, LOG, RAVEN
    anchors = [("replay-" + name, path, old) for name, path, old, *_ in REPLAY_MUTANTS]
    anchors += [("native-" + name, path, old) for name, path, old, *_ in NATIVE_MUTANTS]
    anchors += [(name, PKG / "document.odin", old) for name, old, *_ in GRAMMAR_MUTANTS]
    anchors += [
        ("aggregate-pixels", MODEL, PIXEL_GUARD),
        ("false-boundary", PKG / "proofs/Verified.lean", "def fits "),
        ("consumer-leak", PKG / "consumer/main.odin", CONSUMER_ANCHOR),
    ]
    enabled = fault_controls.wanted("verify:typeset", anchors)
    stages = [(name, (lambda fn=fn: fn(enabled)) if name in ("lean", "quint_replay", "grammar_replay") else fn)
              for name, fn in STAGES if name != "controls" or enabled]
    if not enabled:
        RESULTS["controls"] = "LEFT OUT"
    OUT = Path(tempfile.mkdtemp(prefix="typeset-", dir=raven_home.output_dir())).resolve()
    RAVEN = raven_home.raven()
    LOG = OUT / "commands.log"
    log(f"artifacts {OUT}")
    log(f"checkout {ROOT}")
    exit_code = 1
    try:
        try:
            setup_scratch()
        except (OSError, subprocess.SubprocessError) as e:
            log(f"SETUP FAILED: {type(e).__name__}: {e}")
            for name, _ in stages:
                RESULTS[name] = "UNEXECUTED: scratch setup failed"
            write_manifest("FAILED")
            raise SystemExit(1)
        log(f"run dir {RUN_DIR}")
        def execute(name, fn):
            log(f"=== stage {name} ===")
            LAST.command = None
            try:
                fn()
                RESULTS[name] = "PASSED"
            except Gate as e:
                RESULTS[name] = f"FAILED: {e}"
                FAILURES[name] = {"command": e.command or f"gate assertion (last command: {LAST.command})", "cause": str(e)}
            except Unexecuted as e:
                RESULTS[name] = f"UNEXECUTED: {e}"
                FAILURES[name] = {"command": f"not run (last command: {LAST.command})", "cause": str(e)}
            except Exception as e:  # a harness defect is a failure, never a pass
                RESULTS[name] = f"FAILED: harness error {type(e).__name__}: {e}"
                FAILURES[name] = {"command": f"harness (last command: {LAST.command})", "cause": f"{type(e).__name__}: {e}"}
            log(f"=== stage {name}: {RESULTS[name]} ===")
        by_name = dict(stages)
        for name in ("preflight", "structure"):
            execute(name, by_name[name])
        # The native stages share the fixture scratch root. Keep that group
        # sequential while proofs and model replays work in separate trees.
        groups = (
            ("deps", "tests", "consumer", "orphan", "controls"),
            ("lean", "oracle"),
            ("quint_replay", "grammar_replay", "guard_replay"),
        )

        def execute_group(names):
            for name in names:
                if name in by_name:
                    execute(name, by_name[name])

        with ThreadPoolExecutor(max_workers=3) as workers:
            for result in workers.map(execute_group, groups):
                pass
        write_manifest("RUNNING")
        bad = {k: v for k, v in RESULTS.items() if v not in ("PASSED", "LEFT OUT")}
        if not bad:
            exit_code = 0
        manifest = write_manifest("PASSED" if exit_code == 0 else "FAILED")
        log("manifest " + json.dumps(manifest, indent=1))
        for name in bad:
            info = FAILURES.get(name, {})
            log(f"FAILED STAGE {name}\n  command: {info.get('command')}\n  cause: {info.get('cause')}")
        log("ALL CHECKS PASSED" if exit_code == 0 else f"GATE FAILED ({len(bad)} stage(s) not passed); log {LOG}")
    finally:
        if RUN_DIR is not None:
            shutil.rmtree(RUN_DIR, ignore_errors=True)
    raise SystemExit(exit_code)


if __name__ == "__main__":
    main()
