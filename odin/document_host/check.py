"""Package-scoped gate for odin/document_host.

From the checkout root, with the pinned Raven executable already built (`mise run build:port-raven`):

    mise exec -- python -B odin/document_host/check.py

It never rebuilds Raven and never runs the repository-wide `mise run test`. Everything runs in the
foreground in a fresh document-host-<nonce> in the Raven output directory. Each command's argv, cwd, duration,
expected and actual status and complete combined output go to <out>/commands.log, mirrored to
stdout, and a JSON manifest naming that absolute path is printed last.

Groups credited in `passed` only after every check of the group succeeded:
  lean         Raven Lean proofs, olean compile, axiom audit
  vectors      Oracle.lean vectors compared with the production helpers by `odin test`
  odin test    headless `odin test` in debug, plus speed in the release check, with -vet and memory tracking
  example      the external consumer in every selected mode, leaks=0, otool -L
  deps         production dependency closure of package and example, GPU boundary scan

  quint        checked model traces with exact directed and random inventories
  replay       Vim reducer and witness replay
  publication_replay  version, geometry, delivery and lasso transitions
  interaction_replay  native Host input actions and clipboard payloads
  mutations    isolated negative controls with required diagnostics
  allocation   deterministic fault sweep over every recoverable allocation ordinal (alloc_test.odin)
  native_render offscreen 1x/2x readbacks plus the finite real Gekko window smoke (native/smoke)

Groups not credited are listed in `pending`; any pending group makes the status `incomplete` and
the process exits 1. With none pending the status is `complete` and the exit code is 0.
"""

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
PKG = Path("odin/document_host")
RAVEN = raven_home.raven()
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TRACK = "-define:ODIN_TEST_TRACK_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
COLL = "-collection:emaki=odin"
MODES = check_modes.select(("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
NS = "Emaki.DocumentHost"
# Requirements of design.md and review.md that no code or evidence yet satisfies. The gate must
# not report "complete" while any remain; remove an entry only together with the check that proves it.
# native_render is credited only after every selected mode pass all native tests (Host-derived
# surface geometry, typed providers, client adapter, independent/bidi probes, block
# owner, replacement refusal), the two
# tracked 1x/2x readbacks, the settlement replay marker, and the ordered window-smoke
# evidence with submission counters; see native_render() below.
PENDING = []

sys.path.insert(0, str(ROOT / "scripts"))
from checkout_simulation import append_capped_log, clip_output, managed_entry, prepared_home, reported_traces

# Keep every simulation and its synchronous consumers in one Raven-owned run.
if os.environ.get("EMAKI_GATE_MANAGED") != "1":
    raise SystemExit(managed_entry(ROOT, [sys.executable, "-B", __file__, *sys.argv[1:]], "document-host-", emit_verdict=True))
RAVEN_HOME = prepared_home(ROOT)
MANAGED_RUN = Path(os.environ["RAVEN_RUN_DIR"])

HOME_ENV = dict(os.environ)
if not RAVEN.is_file():
    raise SystemExit("run mise run build:port-raven before document host verification")
EVIDENCE = Path(os.environ["EMAKI_GATE_EVIDENCE"])
(EVIDENCE / "run-path").write_text(str(MANAGED_RUN))
OUT = Path(tempfile.mkdtemp(prefix="document-host-", dir=MANAGED_RUN)).resolve()
RUN_DIR = Path(tempfile.mkdtemp(prefix="run.", dir=OUT)).resolve()
BASE_ENV = {**HOME_ENV, "TMPDIR": str(RUN_DIR), "TMP": str(RUN_DIR), "TEMP": str(RUN_DIR)}
LOG = EVIDENCE / "commands.log"
COMMANDS = []
PASSED = []
SKIPPED = []


def log_output(text):
    log(clip_output(text))


def log(text):
    append_capped_log(LOG, text)


def fail(message):
    log(f"GATE FAILED: {message}")
    manifest = {"status": "incomplete", "passed": PASSED, "pending": PENDING,
                "skipped": SKIPPED, "log": str(LOG), "commands": len(COMMANDS)}
    (EVIDENCE / "verdict.json").write_text(json.dumps(manifest))
    raise SystemExit(1)


def run(*args, expect=0, cwd=None, timeout=1800, env=None, label=None):
    argv = [str(a) for a in args]
    cwd = Path(cwd) if cwd else ROOT
    log(f"$ {' '.join(argv)}  (cwd {cwd})")
    started = time.time()
    try:
        proc = subprocess.run(argv, cwd=cwd, env={**BASE_ENV, **(env or {})}, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        # subprocess.run has killed and reaped the child at this point. Preserve its
        # partial output and account for the completed process before failing.
        output = exc.stdout or ""
        if isinstance(output, bytes):
            output = output.decode(errors="replace")
        log_output(output)
        log(f"exit -1 (timeout after {timeout}s) in {time.time() - started:.1f}s [end of command]")
        COMMANDS.append({"label": label or argv[0], "argv": argv, "status": -1})
        fail(f"timeout after {timeout}s: {' '.join(argv)}")
    took = time.time() - started
    log_output(proc.stdout)
    want = "nonzero" if expect is None else str(expect)
    log(f"exit {proc.returncode} (expected {want}) in {took:.1f}s [end of command]")
    COMMANDS.append({"label": label or argv[0], "argv": argv, "status": proc.returncode})
    if proc.returncode < 0:
        fail(f"terminated by signal {-proc.returncode}: {' '.join(argv)}")
    if (expect is None and proc.returncode == 0) or (expect is not None and proc.returncode != expect):
        fail(f"unexpected status {proc.returncode} (expected {want}): {' '.join(argv)}")
    return proc


def resolve_lean():
    mise = shutil.which("mise", path=BASE_ENV.get("PATH"))
    candidates = []
    if mise:
        p = subprocess.run([mise, "which", "lean"], cwd=ROOT, env=BASE_ENV, text=True, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL)
        if p.returncode == 0 and p.stdout.strip():
            candidates.append(p.stdout.strip())
    for d in BASE_ENV.get("PATH", "").split(os.pathsep):
        c = Path(d) / "lean"
        if d and c.is_file() and os.access(c, os.X_OK):
            candidates.append(str(c))
    for c in dict.fromkeys(candidates):
        if subprocess.run([c, "--version"], cwd=ROOT, env=BASE_ENV, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL).returncode == 0:
            return c
    fail("no working lean (install the mise pin: `mise install`)")


LEAN = "lean"


def preflight():
    global LEAN
    if sys.platform != "darwin":
        fail("macOS is required")
    LEAN = resolve_lean()
    for t in ("odin", "otool", "quint"):
        if shutil.which(t, path=BASE_ENV.get("PATH")) is None:
            fail(f"missing required tool: {t}")
    if "dev-2026-12" not in run("odin", "version").stdout:
        fail("Odin dev-2026-12 is required")
    if not RAVEN.is_file() or not os.access(RAVEN, os.X_OK):
        fail('missing bin/raven; build Raven first')
    run(LEAN, "--version")
    log(f"output {OUT}")


# A compiled test binary is reused only while it and the sources it was built from are
# unchanged; tests are selected when it runs.
SUITES = {}  # mode -> record of the complete package suite, reused by the allocation sweep
CLEAN = {}  # package -> record of its one clean control binary


def source_digest(directory):
    h = hashlib.sha256()
    for path in sorted(Path(directory).rglob("*.odin")):
        h.update(str(path.relative_to(directory)).encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()


def binary_record(exe, sources):
    if not Path(exe).is_file():
        fail(f"{exe}: no test binary was produced")
    return Path(exe), hashlib.sha256(Path(exe).read_bytes()).hexdigest(), Path(sources), source_digest(sources)


def build_test(package, exe, sources, flags, label):
    exe.unlink(missing_ok=True)
    run("odin", "build", package, "-build-mode:test", *flags, f"-out:{exe}", label=label)
    return binary_record(exe, sources)


def run_test(record, test, label, expect=0, env=None):
    exe, digest, sources, tree = record
    if (not exe.is_file() or hashlib.sha256(exe.read_bytes()).hexdigest() != digest
            or source_digest(sources) != tree):
        fail(f"{label}: the test binary or its source drifted")
    return run(exe, f"-tests:{test}", expect=expect, env=env, label=label)


def test_names():
    names = []
    files = sorted((ROOT / PKG).glob("*_test.odin"))
    for f in files:
        text = f.read_text()
        if not text.startswith("#+test\n"):
            fail(f"{f.name}: test sources must start with #+test")
        names += re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", text)
    attrs = sum(f.read_text().count("@(test)") for f in files)
    if not names or len(names) != len(set(names)) or attrs != len(names):
        fail("test names missing, duplicated or unrecognized")
    return names


def native_test_count():
    """Declared tests of the native package, so a new test never needs a second edit here."""
    return sum(len(re.findall(r"^@\(test\)", f.read_text(), re.M)) for f in sorted((ROOT / NATIVE).glob("*_test.odin")))


def theorem_names(path):
    text = re.sub(r"/-.*?-/", "", Path(path).read_text(), flags=re.S)
    text = re.sub(r"--[^\n]*", "", text)
    if re.search(r"\bsorry\b|\badmit\b|^\s*axiom\s|native_decide", text, re.M):
        fail(f"{path}: sorry, admit, axiom or native_decide")
    names = re.findall(r"^\s*theorem\s+([A-Za-z_][\w.']*)", text, re.M)
    if not names or len(names) != len(set(names)):
        fail(f"{path}: no theorems or duplicates")
    return names


# Independent integer references for the Oracle families. They share no code with Lean or Odin.
def ref_checked(s, l, lim):
    return (1, s + l) if s <= lim and l <= lim - s else (0, 0)


def ref_fit(w, h, a, f):
    if w < 1 or h < 1 or a < 1:
        return (0, 0, 0)
    fw = min(w, a) if f else w
    fh = h if fw == w else max(1, h * fw // w)
    return (1, fw, fh)


def ref_stack(t, h, lim):
    return (1, t + h) if h >= 1 and t + h <= lim else (0, 0)


def ref_floor(r):
    units = [0, 1, 2, 4, 5, 6, 8]
    want = min(r, 8)
    return max(i for i, u in enumerate(units) if u <= want)


def ref_window(top, bottom):
    bands = [(0, 10), (10, 10), (25, 10), (40, 5)]
    if not top < bottom:
        return (0, 0)
    first = next((i for i, (y, h) in enumerate(bands) if top < y + h), len(bands))
    last = next((i for i, (y, h) in enumerate(bands) if bottom <= y), len(bands))
    return (first, last)


STOP_CASES = [
    [(5, 10, 0, 0), (3, 20, 0, 1), (3, 15, 1, 2)],
    [(2, 10, 1, 0), (2, 10, 0, 5), (2, 10, 0, 3)],
    [(0, 5, 0, 0)],
    [(7, 1, 0, 2), (7, 1, 0, 1), (9, 0, 0, 0)],
]


def ref_stop(case):
    stops = STOP_CASES[case]
    return min(range(len(stops)), key=lambda i: stops[i])


def cross_check(lines):
    """Every Lean vector must agree with the Python reference before Odin sees it."""
    for l in lines:
        f = l.split()
        arities = {"checked": 5, "fit": 7, "stack": 5, "floor": 2, "count": 3, "admission": 4, "window": 4, "inter": 13, "stop": 2}
        if f and f[0] not in arities:
            fail(f"unknown vector family {f[0]}")
        if not f or len(f) != arities[f[0]] + 1:
            fail(f"malformed vector: {l!r}")
        if any(not x.isascii() or not x.removeprefix("-").isdecimal() for x in f[1:]):
            fail(f"malformed vector: {l!r}")
        try:
            n = [int(x) for x in f[1:]]
        except ValueError:
            fail(f"malformed vector: {l!r}")
        if any(x < 0 or x > (1 << 64) - 1 for x in n):
            fail(f"vector value outside u64: {l!r}")
        if f[0] == "checked":
            got = tuple(n[3:5])
            want = ref_checked(*n[:3])
        elif f[0] == "fit":
            if any(x > (1 << 63) - 1 for x in n[:3]):
                fail(f"fit input outside i64: {l!r}")
            if n[3] not in (0, 1):
                fail(f"invalid fit flag in vector: {l!r}")
            got = tuple(n[4:7])
            want = ref_fit(n[0], n[1], n[2], n[3] == 1)
        elif f[0] == "stack":
            if any(x > (1 << 63) - 1 for x in n[:2]):
                fail(f"stack input outside i64: {l!r}")
            got = tuple(n[3:5])
            want = ref_stack(n[0], n[1], n[2])
        elif f[0] == "floor":
            got = (n[1],)
            want = (ref_floor(n[0]),)
        elif f[0] == "count":
            if n[0] > 10000 or n[1] > 9 or (n[0] == 0 and n[1] == 0):
                fail(f"invalid count vector: {l!r}")
            got = (n[2],)
            want = (min(10000, n[0] * 10 + n[1]),)
        elif f[0] == "window":
            got = tuple(n[2:4])
            want = ref_window(n[0] - 1000, n[1] - 1000)
        elif f[0] == "inter":
            ax0, ay0, ax1, ay1, bx0, by0, bx1, by1 = (x - 1000 for x in n[:8])
            x0, y0, x1, y1 = max(ax0, bx0), max(ay0, by0), min(ax1, bx1), min(ay1, by1)
            got = tuple(n[8:13])
            want = (1, x0 + 1000, y0 + 1000, x1 + 1000, y1 + 1000) if x0 < x1 and y0 < y1 else (0, 0, 0, 0, 0)
        elif f[0] == "stop":
            if n[0] >= len(STOP_CASES):
                fail(f"invalid stop vector: {l!r}")
            got = (n[1],)
            want = (ref_stop(n[0]),)
        elif f[0] == "admission":
            changed, latest, used, result = n
            if changed > 7 or used not in (0, 1) or result not in (0, 1):
                fail(f"invalid admission vector: {l!r}")
            got = (result,)
            want = (int(changed == 0 and latest == 6 and used == 0),)
        else:
            fail(f"unknown vector family {f[0]}")
        if got != want:
            fail(f"Lean vector disagrees with the Python reference: {l!r} expected {want}")


def lean_and_vectors():
    verified = PKG / "proofs/Verified.lean"
    names = theorem_names(verified)
    src = (ROOT / verified).resolve()
    olean, outdir = OUT / "lean/olean", OUT / "lean/out"
    olean.mkdir(parents=True)
    outdir.mkdir(parents=True)
    env = {"RAVEN_TOOL_LEAN": LEAN, "RAVEN_LEAN_SRC": str(src.parent), "RAVEN_LEAN_OLEAN": str(olean),
           "RAVEN_LEAN_OUT": str(outdir), "LEAN_PATH": str(olean)}
    formal_part.proved(verified, report=log)
    run(LEAN, f"--root={ROOT / PKG / 'proofs'}", "-DwarningAsError=true", "-o", olean / "Verified.olean", verified,
        env=env, label="lean olean")
    audit = OUT / "lean/Axioms.lean"
    audit.write_text("import Verified\n" + "".join(f"#print axioms {NS}.{n}\n" for n in names))
    out = run(LEAN, audit, env=env, label="lean axioms").stdout
    reports = re.findall(rf"'({re.escape(NS)}\.[\w.']+)' (does not depend on any axioms|depends on axioms: \[([^\]]*)\])", out)
    if {r[0].removeprefix(NS + ".") for r in reports} != set(names):
        fail("axiom report does not cover exactly the named theorems")
    for name, _, axs in reports:
        used = {a.strip() for a in axs.split(",") if a.strip()}
        if not used <= ALLOWED_AXIOMS:
            fail(f"{name} depends on {sorted(used - ALLOWED_AXIOMS)}")
    log(f"lean: {len(names)} theorems audited")
    PASSED.append("lean")
    vec = run(LEAN, "--run", PKG / "proofs/Oracle.lean", env=env, label="oracle vectors").stdout
    lines = [l for l in vec.splitlines() if l.split(" ", 1)[0] in ("checked", "fit", "stack", "floor", "count", "admission", "window", "inter", "stop")]
    families = {l.split(" ", 1)[0] for l in lines}
    if families != {"checked", "fit", "stack", "floor", "count", "admission", "window", "inter", "stop"} or len(lines) != len(vec.splitlines()):
        fail(f"vector output malformed or incomplete: {sorted(families)}")
    if len(lines) != len(set(lines)):
        fail("duplicate oracle vectors")
    cross_check(lines)
    path = OUT / "vectors.txt"
    path.write_text("\n".join(lines) + "\n")
    return path


def finished(output, what, want):
    summaries = re.findall(r"Finished (\d+) tests?", output)
    if len(summaries) != 1 or int(summaries[0]) != want:
        fail(f"{what}: ran {summaries[0] if len(summaries) == 1 else 0} tests, expected {want}")
    success = (r"The test was successful\." if want == 1 else r"All tests were successful\.")
    if (re.search(r"\b[1-9]\d* tests? failed\b", output) or
            re.search(r"^\s*FAIL(?:ED)?\s*:", output, re.MULTILINE | re.IGNORECASE) or
            not re.search(r"^Finished \d+ tests?[^\n]*\b" + success, output, re.MULTILINE)):
        fail(f"{what}: failures reported")
    if re.search(r"skipp", output, re.I):
        fail(f"{what}: skipped tests reported")


def odin_tests(vectors):
    names = test_names()
    expected = tuple(sum(line.startswith(family + " ") for line in vectors.read_text().splitlines())
                     for family in ("checked", "fit", "stack", "floor", "count", "admission", "window", "inter", "stop"))
    run("odin", "check", PKG, "-vet", "-no-entry-point", label="check package")
    run("odin", "check", PKG / "example", "-vet", COLL, label="check example")
    for mode, flags in MODES:
        proc = run("odin", "test", PKG, "-vet", COLL, *flags, ONE, TRACK, FAIL_BAD, "-keep-executable",
                   f"-out:{OUT}/tests-{mode}", env={"DOCUMENT_HOST_VECTORS": str(vectors)}, label=f"tests {mode}")
        finished(proc.stdout, f"tests -o:{mode}", len(names))
        summaries = re.findall(r"document_host vectors: compared checked=(\d+) fit=(\d+) stack=(\d+) floor=(\d+)", proc.stdout)
        counts = re.findall(r"document_host vectors: compared count=(\d+) admission=(\d+) window=(\d+) inter=(\d+) stop=(\d+)", proc.stdout)
        actual = tuple(map(int, summaries[0])) + tuple(map(int, counts[0])) if len(summaries) == 1 and len(counts) == 1 else ()
        if actual != expected or not all(expected):
            fail(f"tests -o:{mode}: vector counts do not match oracle {expected}: "
                 f"{actual}")
        SUITES[mode] = binary_record(OUT / f"tests-{mode}", ROOT / PKG)
        log(f"tests -o:{mode}: {len(names)} tests; vectors {actual}")
    PASSED.extend(["vectors", "odin test"])


def check_example_links(lines):
    # otool reports the canonical install name, including framework versions.
    # Preserve spaces and @rpath entries so non-system imports cannot disappear.
    allowed = {"/usr/lib/libSystem.B.dylib", "/usr/lib/libobjc.A.dylib"}
    versions = {"Metal": "A", "AppKit": "C", "CoreText": "A", "CoreGraphics": "A",
                "QuartzCore": "A", "Foundation": "C", "CoreFoundation": "A"}
    for name, version in versions.items():
        base = f"/System/Library/Frameworks/{name}.framework"
        allowed.update((f"{base}/{name}", f"{base}/Versions/{version}/{name}"))
    found = {line.strip().split(" (compatibility version ", 1)[0] for line in lines[1:] if line.strip()}
    if not found <= allowed or "/usr/lib/libSystem.B.dylib" not in found:
        fail(f"example links beyond the allowlist: {sorted(found)}")


def example():
    for mode, flags in MODES:
        exe = OUT / f"example-{mode}"
        run("odin", "build", PKG / "example", "-vet", COLL, *flags, f"-out:{exe}", label=f"build example {mode}")
        proc = run(exe, label=f"example {mode}")
        if "example: ok" not in proc.stdout or "example: leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"example -o:{mode}: missing success or clean tracking line")
        libs = run("otool", "-L", exe, label="otool").stdout.splitlines()
        check_example_links(libs)
    PASSED.append("example")


OWNERS = {"decor", "document", "document_view", "editor", "heightmap", "highlight", "lasso", "rich", "stream", "vim"}


def cleaned_common(common):
    cleaned, i = [], 0
    while i < len(common):
        if common[i] == "--forbid" and common[i + 1] in ("vendor/gekko", "odin/rich_layout", "odin/rich_paint"):
            i += 2
            continue
        cleaned.append(common[i])
        i += 1
    return tuple(cleaned)


def deps():
    base = (sys.executable, "-B", DEPS)
    common = ("--collection", "emaki=odin", "--forbid-tests-under", "odin", "--forbid", "vendor/gekko",
              "--forbid", "vendor/raven", "--forbid", "odin/rich_layout", "--forbid", "odin/rich_paint",
              "--forbid", "odin/mac", "--forbid", "odin/terminal", "--forbid", "odin/metalview",
              "--forbid", "vendor/gekko/gputest", "--forbid", PKG / "native" / "smoke",
              "--forbid", "odin/hop", "--forbid", PKG / "../document_view/darwin_oracle")
    lib = run(*base, PKG, *common, "--require", "odin/document_view", "--require", "odin/lasso",
              "--forbid", PKG / "example", "--forbid", PKG / "replay", "--forbid", PKG / "native",
              "--forbid", "odin/silent_policy", label="deps package")
    ex = run(*base, PKG / "example", *cleaned_common(common), "--require", PKG, "--require", "odin/document_view",
             "--require", "odin/lasso", "--require", PKG / "native", "--require", "odin/rich_layout",
             "--require", "odin/rich_paint", "--require", "vendor/gekko/window",
             "--require", "vendor/gekko/gpu", "--require", "vendor/gekko/text",
             "--require", "vendor/gekko/pasteboard", "--require", "odin/silent_policy",
             "--forbid", PKG / "replay", label="deps example")
    # Replay is the headless closure: no native package and no rich layout/paint or Gekko. It must
    # not import vendor/raven (ITF is decoded with core facilities), which `common` forbids.
    rp = run(*base, PKG / "replay", *common, "--require", PKG, "--require", "odin/document_view",
             "--require", "odin/lasso", "--forbid", PKG / "native", "--forbid", PKG / "example",
             "--forbid", "odin/silent_policy", label="deps replay")
    # The native package is the only closure that may reach rich_layout, rich_paint and Gekko.
    # Drop the paired "--forbid" flags that preceded the removed values.
    ncommon = cleaned_common(common)
    nat = run(*base, PKG / "native", *ncommon, "--require", PKG, "--require", "odin/rich_layout",
              "--require", "odin/rich_paint", "--require", "vendor/gekko/window",
              "--require", "vendor/gekko/gpu", "--require", "vendor/gekko/text",
              "--require", "vendor/gekko/pasteboard", "--require", "odin/silent_policy",
              "--forbid", PKG / "replay", "--forbid", PKG / "example", label="deps native")
    for what, proc in (("package", lib), ("example", ex), ("replay", rp), ("native", nat)):
        dirs = {l.strip() for l in proc.stdout.splitlines() if l.strip() and not l.startswith(("exit ", "$ "))}
        for need in ("odin/document_view", "odin/lasso", "odin/vim"):
            if need not in dirs:
                fail(f"deps {what}: expected owner package {need}, closure {sorted(dirs)}")
        if "odin/document_host" not in dirs:
            fail(f"deps {what}: closure lacks odin/document_host itself: {sorted(dirs)}")
        if what in ("example", "native") and "odin/document_host/native" not in dirs:
            fail(f"deps {what}: closure lacks odin/document_host/native: {sorted(dirs)}")
        if what in ("package", "replay") and "odin/document_host/native" in dirs:
            fail(f"deps {what}: closure must not contain odin/document_host/native: {sorted(dirs)}")
    # Exact printed-directory membership: --require matches descendants, so
    # verify the closure directories themselves against allowlists. The
    # headless closures have an exact directory set; the native closures
    # must stay inside their allowlist with every required directory
    # present exactly.
    headless = {str(PKG)} | {f"odin/{o}" for o in sorted(OWNERS)}
    # rich_layout imports rich_commands, whose persistence layer uses
    # rich_codec and drawing. Drawing uses history_cursor for undo and redo.
    # Keep all three outside the headless host.
    # Shared control measurements are native-only, like the viewer's caret and IME paths.
    native_controls = {"odin/controls", "odin/controls/measure"}
    native_extra = native_controls | {"odin/caret_follow", "odin/font_catalog", "odin/key_rules", "odin/markup", "odin/markup_view", "odin/media_layout", "odin/page", "odin/page_images",
                    "odin/rich_images", "odin/viewer_blocks", "odin/viewer_source", "vendor/gekko/image_codec",
                    "vendor/gekko/image_codec/container", "vendor/gekko/images", "vendor/gekko/ime",
                    "odin/rich_codec", "odin/drawing", "odin/history_cursor", "odin/rich_layout", "odin/rich_paint", "odin/rich_commands", "odin/justify",
                    "odin/text_cache", "odin/typography", "odin/silent_policy", "vendor/gekko/window", "vendor/gekko/gpu",
                    # Gekko window imports these for AppKit transparency and frame lifetime.
                    "vendor/gekko/window/backdrop", "vendor/gekko/window/retirement",
                    "vendor/gekko/text", "vendor/gekko/text_index", "vendor/gekko/pasteboard", "vendor/gekko/atlas",
                    "vendor/gekko/metal", "vendor/gekko/paths", "vendor/gekko/ui"}
    exact_dirs = {"package": headless,
                  "replay": headless | {str(PKG / "replay")},
                  "native": headless | native_extra | {str(PKG / "native")},
                  "example": headless | native_extra | {str(PKG / "native"), str(PKG / "example")}}
    closures = {what: {l.strip() for l in proc.stdout.splitlines()
                       if l.strip() and not l.startswith(("exit ", "$ ")) and not l.startswith(("missing", "forbidden"))}
                for what, proc in (("package", lib), ("example", ex), ("replay", rp), ("native", nat))}
    for what in ("package", "replay"):
        if closures[what] != exact_dirs[what]:
            fail(f"deps {what}: directory closure {sorted(closures[what])} != exact {sorted(exact_dirs[what])}")
    for what in ("native", "example"):
        extra = closures[what] - exact_dirs[what]
        if extra:
            fail(f"deps {what}: directories outside allowlist {sorted(extra)} (closure {sorted(closures[what])})")
        missing_exact = exact_dirs[what] - closures[what]
        # Transitive Gekko/RL helpers may legitimately be absent on a
        # given entry; the entry-point directories themselves must not be.
        must_exact = native_controls | {str(PKG), "odin/document_view", "odin/lasso", str(PKG / "native"),
                      "odin/rich_layout", "odin/rich_paint", "vendor/gekko/window",
                      "vendor/gekko/gpu", "vendor/gekko/text", "vendor/gekko/pasteboard"}
        if what == "example":
            must_exact.add(str(PKG / "example"))
        if must_exact - closures[what]:
            fail(f"deps {what}: missing exact directories {sorted(must_exact - closures[what])}; absent-optional {sorted(missing_exact)}")
    for f in sorted((ROOT / PKG).glob("*.odin")):
        if f.name.endswith("_test.odin"):
            continue
        for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', f.read_text(), re.M):
            if not imp.startswith(("base:", "core:", "../")):
                fail(f"{f.name}: unexpected production import {imp}")
            if imp.startswith("../") and imp.split("/")[1] not in OWNERS:
                fail(f"{f.name}: import {imp} is outside the approved owner set")
    # Direct-import scans for the subpackages the compiler closure cannot
    # distinguish by directory alone (test files and smoke are excluded;
    # the smoke consumer is scanned only for oracle/replay leakage).
    forbidden_tokens = ("darwin_oracle", "gputest", "vendor/raven", "fixtures",
                        "odin/mac", "odin/terminal", "odin/metalview", "odin/hop")
    for sub, banned in (("replay", forbidden_tokens + ("rich_layout", "rich_paint", "gekko", "/native", "/example")),
                        ("native", forbidden_tokens + ("/replay", "/example", "/rich_codec", "/drawing", "emaki:drawing", "emaki:rich_codec")),
                        ("example", forbidden_tokens + ("/replay", "smoke")),
                        ("native/smoke", ("darwin_oracle", "gputest", "vendor/raven", "/replay"))):
        subdir = ROOT / PKG / sub
        if not subdir.is_dir():
            continue
        for f in sorted(subdir.rglob("*.odin")):
            if f.name.endswith("_test.odin") or "smoke" in f.parts and sub == "native":
                continue
            for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', f.read_text(), re.M):
                for tok in banned:
                    if tok in imp:
                        fail(f"{sub}/{f.name}: forbidden direct import {imp} ({tok})")
    run(sys.executable, "-B", "tests/gpu_boundary.py", label="gpu boundary")
    # Reproduce both API limitations through public imports on the pinned
    # dependencies. This test-only package stays outside the host closure.
    for mode, flags in MODES:
        probe = run("odin", "test", PKG / "upstream", "-vet", COLL, *flags, ONE, TRACK, FAIL_BAD,
                    f"-out:{OUT}/upstream-{mode}", label=f"upstream contracts {mode}")
        finished(probe.stdout, f"upstream -o:{mode}", 2)
        if "Memory tracking is enabled" not in probe.stdout:
            fail(f"upstream -o:{mode}: missing allocation tracking")
    PASSED.append("deps")


# ---------------------------------------------------------------------------
# Single-change native mutants. Each needs a clean baseline pass in an identical isolated tree.
MUTANTS = [
    ("floor_inclusive", "ranges.odin", "if idx.units[mid] <= want {", "if idx.units[mid] < want {",
     "floor mismatch:", "lean_vectors_match_production_helpers"),
    ("stack_off_by_one", "geometry.odin", "total > i64(max(i32)) - h", "total >= i64(max(i32)) - h",
     "stack mismatch:", "lean_vectors_match_production_helpers"),
    ("admit_stale_serial", "geometry.odin", " && candidate.serial == latest_serial", "",
     "admission_rejects_every_stale_field", "admission_rejects_every_stale_field"),
    ("operator_yank_allowed", "vim.odin", "case 'd', 'c', 'y':", "case 'd', 'c':",
     "pending_operators_swallow_motions", "pending_operators_swallow_motions"),
    ("fit_no_min_one", "geometry.odin", "fh = max(1, i64(q))", "fh = i64(q)",
     "fit mismatch:", "lean_vectors_match_production_helpers"),
    ("window_touching_bottom_included", "geometry.odin", "if bands[mid].y >= clip_bottom {",
     "if bands[mid].y > clip_bottom {", "window mismatch:", "lean_vectors_match_production_helpers"),
    ("inter_touching_visible", "geometry.odin", "return r, r.x0 < r.x1 && r.y0 < r.y1",
     "return r, r.x0 <= r.x1 && r.y0 < r.y1", "inter mismatch:", "lean_vectors_match_production_helpers"),
    ("checked_end_boundary_strict", "ranges.odin", "length > limit - start", "length >= limit - start",
     "checked mismatch:", "lean_vectors_match_production_helpers"),
    ("fit_upscale_allowed", "geometry.odin", "fw = min(w, avail) if fit else w", "fw = avail if fit else w",
     "fit mismatch:", "lean_vectors_match_production_helpers"),
    ("window_touching_top_included", "geometry.odin", "if bands[mid].y + bands[mid].h > clip_top {",
     "if bands[mid].y + bands[mid].h >= clip_top {", "window mismatch:", "lean_vectors_match_production_helpers"),
    ("stop_byte_tie_inverted", "geometry.odin", "return s.byte < b.byte", "return s.byte > b.byte",
     "stop mismatch:", "lean_vectors_match_production_helpers"),
    ("row_window_rows_touching_top", "geometry.odin", "if bands[mid].y + bands[mid].h > clip_top {",
     "if bands[mid].y + bands[mid].h >= clip_top {", "row window mismatch:",
     "publication_window_rows_counterexamples"),
    ("slot_window_rows_touching_bottom", "publication.odin",
     "if snapped_slot_doc(slots[mid], scroll) >= clip_bottom {",
     "if snapped_slot_doc(slots[mid], scroll) > clip_bottom {", "slot window mismatch:",
     "publication_window_rows_counterexamples"),
    ("row_window_rows_touching_bottom", "geometry.odin", "if bands[mid].y >= clip_bottom {",
     "if bands[mid].y > clip_bottom {", "row window mismatch:",
     "publication_window_rows_counterexamples"),
    ("slot_window_rows_touching_top", "publication.odin",
     "if snapped_slot_doc(slots[mid], scroll) + slots[mid].h > clip_top {",
     "if snapped_slot_doc(slots[mid], scroll) + slots[mid].h >= clip_top {", "slot window mismatch:",
     "publication_window_rows_counterexamples"),
    ("count_plus_one", "vim.odin", "min(st.count * 10 + u32(key - '0'), COUNT_MAX)",
     "min(st.count * 10 + u32(key - '0') + 1, COUNT_MAX)", "count mismatch:",
     "lean_vectors_match_production_helpers"),
]


def mutation_failure(output, marker, test):
    # The invocation selects only this test; require the runner to confirm that
    # exactly one test ran and failed, as well as the predicted diagnostic.
    # Contradictory summaries or extra failed-test entries cannot establish
    # which test detected the mutation.
    summaries = re.findall(r"^Finished [^\n]*$", output, re.MULTILINE)
    failures = re.findall(r"^[ \t]*- document_host\.([^\s]+)[ \t]+[^\n]*$", output, re.MULTILINE)
    # Vector diagnostics are emitted as standalone lines; test-name markers
    # occur in Odin's error/failed-test records. An incidental mention in an
    # informational line cannot establish the predicted failure.
    marker_line = (re.search(r"^" + re.escape(marker), output, re.MULTILINE) if marker.endswith(":") else
                   re.search(r"^.*(?:\[ERROR\]| - document_host\.)[^\n]*" + re.escape(marker), output, re.MULTILINE))
    return (bool(marker_line) and len(summaries) == 1 and
            bool(re.fullmatch(r"Finished 1 test in [^\n]+\. (?:1 test failed|The test failed)\.", summaries[0])) and
            failures == [test])


def mutations_native(vectors):
    env = {"DOCUMENT_HOST_VECTORS": str(vectors)}

    def control(name, which, rel=None, text=None):
        tree = OUT / "mutants" / name / which
        shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True,
                        ignore=shutil.ignore_patterns("*.md", "darwin_oracle", "proofs", "replay"))
        if rel is not None:
            (tree / "odin/document_host" / rel).write_text(text)
        flags = ("-vet", COLL.replace("=odin", f"={tree / 'odin'}"), "-o:none", "-debug", ONE, TRACK, FAIL_BAD)
        return build_test(tree / PKG, tree / "t", tree / "odin", flags, f"build {name} {which}")

    for name, rel, old, new, want, test in MUTANTS:
        src = (ROOT / PKG / rel).read_text()
        if src.count(old) != 1:
            fail(f"mutant {name}: expected exactly one occurrence of {old!r} in {rel}")
        if "package" not in CLEAN:
            CLEAN["package"] = control("package-clean", "clean")
        proc = run_test(CLEAN["package"], f"document_host.{test}", f"mutant {name} clean", env=env)
        finished(proc.stdout, f"mutant {name} clean", 1)
        mutant = control(name, "mutant", rel, src.replace(old, new))
        proc = run_test(mutant, f"document_host.{test}", f"mutant {name} mutant", expect=None, env=env)
        if not mutation_failure(proc.stdout, want, test):
            fail(f"mutant {name}: failure did not name {want!r} and failed test {test!r}")
        log(f"mutation {name}: rejected with {want!r}")


QNT = PKG / "input.qnt"
FOCUSED = ["countedMoveTest", "ggTest", "operatorDeniedTest", "operatorArgumentTest", "ctrlRedoTest", "countCapTest"]


def witness_violation(output, invariant):
    # Quint prints the violated invariant on its own line after the violation marker.
    # A diagnostic that merely mentions the requested invariant is not a witness.
    return bool(re.search(r"\[violation\][^\n]*\n[ \t]*❌[ \t]*" + re.escape(invariant) + r"[ \t]*(?:\n|$)", output))


def replay_field_mismatch(output, field):
    # Match the replay diagnostic itself, not a field name in a path or another
    # diagnostic. The exact field matters for single-change negative controls.
    matches = re.findall(r"^.*: STATE_MISMATCH step=[0-9]+ field=" + re.escape(field) +
                         r" expected (\S+) actual (\S+)$", output, re.MULTILINE)
    return any(expected != actual for expected, actual in matches)


def replay_rejected(proc, field):
    # A diagnostic is evidence of rejection only when the process also failed.
    return proc.returncode != 0 and replay_field_mismatch(proc.stdout, field)


def build_replay(tree, tag, mode="none"):
    exe = OUT / f"replay-{tag}-{mode}"
    coll = COLL.replace("=odin", "=" + str(tree / "odin"))
    flags = ("-o:none", "-debug") if mode == "none" else ("-o:speed",)  # check-modes: flags of a mode chosen by the helper
    run("odin", "build", tree / PKG / "replay", "-vet", coll, *flags, f"-out:{exe}",
        label=f"build replay {tag} -o:{mode}")
    return exe


def model_traces(model, itf, names, seed):
    itf.mkdir()
    spec = (ROOT / model).resolve()
    formal_part.modelled(model)
    run("quint", "test", spec, "--backend", "rust", "--match", "Test$", f"--seed={seed}",
        "--out-itf", "{test}.itf.json", cwd=itf, label=f"{model} focused")
    focused = [itf / (name + ".itf.json") for name in names]
    if set(itf.glob("*.itf.json")) != set(focused) or len(set(focused)) != len(names):
        fail(f"{model}: directed trace names differ from {names}")
    proc = run(RAVEN, "quint", "simulate", spec, "safe", "100", "40", seed,
               cwd=ROOT, label=f"{model} random safe")
    rand = reported_traces(proc.stdout, RAVEN_HOME, MANAGED_RUN, seed, 100)
    if len(rand) != 100 or any(not t.is_file() or not t.stat().st_size for t in focused + rand):
        fail(f"{model}: incomplete trace set ({len(rand)} randomized traces)")
    return focused, rand


def quint_traces():
    itf = OUT / "itf"
    focused, rand = model_traces(QNT, itf, FOCUSED, "0x5eed")
    witnesses = []
    for inv in ("never_cap", "never_deny_g", "never_pending_gg", "never_ctrl_redo"):
        # As with random traces, use a dot-free directory-relative output path:
        # the Rust evaluator inserts its trace index at the first dot.
        name = "witness_" + inv
        w = run("quint", "run", (ROOT / QNT).resolve(), "--backend", "rust", "--invariant", inv, "--max-samples", "400", "--max-steps", "30",
                "--seed", "0x5eed", "--out-itf", name + ".itf.json", cwd=itf, expect=None,
                label="witness " + inv)
        wtext = w.stdout
        if w.returncode == 0 or not witness_violation(wtext, inv):
            fail(f"witness {inv}: expected a [violation] naming the invariant, got exit {w.returncode}")
        traces = sorted(itf.glob(name + "*.itf.json"))
        if not traces or any(not trace.is_file() or trace.stat().st_size == 0 for trace in traces):
            fail(f"witness {inv}: missing or empty ITF trace")
        witnesses.extend(traces)
    PASSED.append("quint")
    # Replay witnesses as well as focused and random traces. A diagnostic alone
    # does not establish that the counterexample is decodable or reproducible.
    return focused, rand + witnesses


def replay(focused, rand):
    executables = [build_replay(ROOT, "clean", mode) for mode in check_modes.modes()]
    for exe in executables:
        proc = run(exe, "--model", "input", *focused, *rand, label=f"replay clean {exe.name}")
        m = re.search(r"coverage: traces=(\d+) steps=(\d+) moves=(\d+) denied=(\d+)", proc.stdout)
        if not m or int(m.group(1)) != len(focused) + len(rand) or int(m.group(3)) == 0 or int(m.group(4)) == 0:
            fail(f"{exe.name}: replay did not witness progression")
    # A corrupted trace must be rejected with a state mismatch naming the corrupted field.
    bad = OUT / "itf/corrupt.itf.json"
    text = focused[0].read_text()
    idx = text.rfind('"mcount"')
    pat = re.compile(r'("mcount"\s*:\s*\{\s*"#bigint"\s*:\s*")(\d+)')
    if idx < 0 or not pat.search(text, idx):
        fail("trace shape unexpected for corruption")
    bad.write_text(text[:idx] + pat.sub(lambda mm: mm.group(1) + str(int(mm.group(2)) + 1), text[idx:], count=1))
    for exe in executables:
        result = run(exe, bad, expect=None, label=f"replay corrupt {exe.name}")
        if not replay_rejected(result, "mcount"):
            fail(f"{exe.name}: corrupt trace was not rejected with a mcount STATE_MISMATCH")
    PASSED.append("replay")


REPLAY_MUTANTS = [
    ("replay_count_uncapped", "vim.odin", "min(st.count * 10 + u32(key - '0'), COUNT_MAX)",
     "st.count * 10 + u32(key - '0')", "count"),
    ("replay_gg_wrong_motion", "vim.odin", "motion = .Doc_Start, count = 1}", "motion = .Doc_End, count = 1}",
     "motion"),
    ("replay_ctrl_r_allowed", "vim.odin", "action = .Denied if key == 'r' else .Consumed", "action = .Consumed",
     "act"),
]


def mutations_replay(focused):
    for name, rel, old, new, field in REPLAY_MUTANTS:
        src = (ROOT / PKG / rel).read_text()
        if src.count(old) != 1:
            fail(f"mutant {name}: expected exactly one occurrence of {old!r} in {rel}")
        trees = {}
        for which in ("clean", "mutant"):
            tree = OUT / "mutants" / name / which
            shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True,
                            ignore=shutil.ignore_patterns("*.md", "darwin_oracle", "proofs"))
            (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
            if which == "mutant":
                (tree / "odin/document_host" / rel).write_text(src.replace(old, new))
            trees[which] = tree
        for mode in check_modes.modes():
            clean = build_replay(trees["clean"], name + "-clean", mode)
            mutant = build_replay(trees["mutant"], name + "-mutant", mode)
            run(clean, *focused, label=f"mutant {name} clean -o:{mode}")
            result = run(mutant, *focused, expect=None, label=f"mutant {name} mutant -o:{mode}")
            if not replay_rejected(result, field):
                fail(f"mutant {name} -o:{mode}: failure did not report a STATE_MISMATCH on {field!r}")
            log(f"mutation {name} -o:{mode}: rejected with STATE_MISMATCH on {field!r}")


PUB_MUTANTS = [
    ("pub_serial_skip", "publication.odin", "s.sample_serial += 1", "s.sample_serial += 2", "serial"),
]
INT_MUTANTS = [
    ("int_pick_zero", "rows.odin", "x, ok := stop_x(s, row, sel.head)", "x, ok := 0.0, true", "anchor"),
    ("int_goal_reset", "rows.odin", "head, _ = pick_in_row(s, target, s.pref_x)",
     "head, _ = pick_in_row(s, target, s.pref_x)\n\t\ts.pref_x = 0", "goalX"),
]


def mutations_model(focused, mutants, model, extra_argv):
    for name, rel, old, new, field in mutants:
        src = (ROOT / PKG / rel).read_text()
        if src.count(old) != 1:
            fail(f"mutant {name}: expected exactly one occurrence of {old!r} in {rel}")
        trees = {}
        for which in ("clean", "mutant"):
            tree = OUT / "mutants" / name / which
            shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True,
                            ignore=shutil.ignore_patterns("*.md", "darwin_oracle", "proofs"))
            (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
            if which == "mutant":
                (tree / "odin/document_host" / rel).write_text(src.replace(old, new))
            trees[which] = tree
        for mode in check_modes.modes():
            clean = build_replay(trees["clean"], name + "-clean", mode)
            mutant = build_replay(trees["mutant"], name + "-mutant", mode)
            run(clean, *extra_argv, *focused, label=f"mutant {name} clean -o:{mode}")
            result = run(mutant, *extra_argv, *focused, expect=None, label=f"mutant {name} mutant -o:{mode}")
            if not replay_rejected(result, field):
                fail(f"mutant {name} -o:{mode}: failure did not report a STATE_MISMATCH on {field!r}")
            log(f"mutation {name} -o:{mode}: rejected with STATE_MISMATCH on {field!r}")


DRAW_TRACES_CACHE = None


def mutations_native_overlay():
    """Require an intact baseline, then the precise missing-paint failure."""
    for mutant in OVERLAY_MUTANTS:
        check_overlay_mutant(*mutant)


OVERLAY_MUTANTS = [
    ("native_selection_bg", "native/published.odin", "color = color})",
     "color = rl.Color{0, 0, 0, 0}})", r"published highlight covers "),
    ("native_lasso_preview", "native/overlay.odin", "if !host.overlay_hit(s.host,b) {continue}",
     "if host.overlay_hit(s.host,b) {continue}", r"scale [12] preview changed="),
]


def check_overlay_mutant(name, rel, old, new, diagnostic):
    global DRAW_TRACES_CACHE
    src = (ROOT / PKG / rel).read_text()
    if src.count(old) != 1:
        fail(f"native mutant: expected exactly one occurrence of {old!r} in {rel}")
    if DRAW_TRACES_CACHE is None:
        DRAW_TRACES_CACHE = draw_traces()
    traces, _ = DRAW_TRACES_CACHE
    env = {"MTL_DEBUG_LAYER": "1", "DOCUMENT_DRAW_TRACES": traces}
    test = "document_host_native.host_text_renders_at_1x_and_2x_with_independent_probes"
    def control(tree_name, which, text=None):
        tree = OUT / "mutants" / tree_name / which
        shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True,
                        ignore=shutil.ignore_patterns("*.md", "darwin_oracle", "proofs", "replay"))
        (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
        if text is not None:
            (tree / PKG / rel).write_text(text)
        flags = ("-vet", COLL.replace("=odin", "=" + str(tree / "odin")), "-o:none", "-debug",
                 "-define:ODIN_TEST_INLINE=true", TRACK, FAIL_BAD)
        return build_test(tree / PKG / "native", tree / "t", tree / "odin", flags, f"build {tree_name} {which}")

    if "native" not in CLEAN:
        CLEAN["native"] = control("native-clean", "clean")
    proc = run_test(CLEAN["native"], test, f"native mutant {name} clean", env=env)
    finished(proc.stdout, "native mutant clean", 1)
    mutant = control(name, "mutant", src.replace(old, new))
    proc = run_test(mutant, test, f"native mutant {name} mutant", expect=None, env=env)
    if (proc.returncode == 0 or
            not re.search(r"^\[ERROR\].*\[render_test\.odin:\d+:" + re.escape(test.split(".")[1])
                          + r"\(\)\] " + diagnostic, proc.stdout, re.MULTILINE) or
            re.findall(r"^[ \t]*- (document_host_native\.\S+)", proc.stdout, re.MULTILINE) != [test] or
            not re.search(r"^Finished 1 test in [^\n]+\. (?:1 test failed|The test failed)\.$",
                          proc.stdout, re.MULTILINE)):
        fail(f"{name}: failure did not name the expected readback probe")
    log(f"mutation {name}: rejected with expected readback mismatch")


def allocation():
    name = "document_host.allocation_fault_sweep_every_ordinal"
    for mode, _ in MODES:
        if mode not in SUITES:
            fail(f"allocation -o:{mode}: the package suite was not built")
        proc = run_test(SUITES[mode], name, f"allocation sweep {mode}")
        finished(proc.stdout, f"allocation -o:{mode}", 1)
        summaries = re.findall(r"^document_host allocation: baseline=([0-9]+) reached=([0-9]+) surfaced=([0-9]+) oom=([0-9]+) leaks=0 bad_frees=0$",
                               proc.stdout, re.MULTILINE)
        if len(re.findall(r"^document_host allocation:", proc.stdout, re.MULTILINE)) != 1:
            fail(f"allocation -o:{mode}: sweep did not reach every ordinal or surface a failure")
        if len(summaries) != 1:
            fail(f"allocation -o:{mode}: sweep did not reach every ordinal or surface a failure")
        baseline, reached, surfaced, oom = map(int, summaries[0])
        if baseline < 9 or reached != baseline or surfaced != baseline or oom < baseline:
            fail(f"allocation -o:{mode}: sweep did not reach every ordinal or surface a failure")
        log(f"allocation -o:{mode}: ordinals {baseline} reached {reached} surfaced {surfaced}")
    PASSED.append("allocation")


NATIVE = PKG / "native"


def draw_traces():
    q = (ROOT / PKG / "settlement.qnt").resolve()
    d = OUT / "draw-itf"
    d.mkdir()
    formal_part.modelled(q)
    run("quint", "test", q, "--backend", "rust", "--out-itf", "{test}.itf.json",
        cwd=d, label="draw focused traces")
    run("quint", "run", q, "--backend", "rust", "--invariant", "safe", "--max-samples", "100",
        "--max-steps", "50", "--seed", "0xc011", "--n-traces", "100", "--out-itf", "rand.itf.json",
        cwd=d, label="draw random traces")
    names = {"staleAfterReuseTest", "delayedFailureTest", "firstPollFailureTest", "terminalBeforeCommitTest"}
    names.update(f"rand{i}" for i in range(100))
    if {p.name for p in d.glob("*.itf.json")} != {name + ".itf.json" for name in names}:
        fail("draw trace inventory")
    rows = []
    for name in sorted(names):
        states = json.loads((d / (name + ".itf.json")).read_text())["states"]
        if len(states) < 2 or (name.startswith("rand") and len(states) != 51):
            fail("draw trace length")
        for i, state in enumerate(states):
            if (state["event"] == "init") != (i == 0) or type(state["stale"]) is not bool:
                fail("draw malformed action")
            fields = [state["event"], str(int(state["stale"])), state["effect"], state["phase"]]
            fields.extend(str(int(state[k]["#bigint"])) for k in ("generation", "released", "failures"))
            if any(not value or value.split() != [value] for value in fields):
                fail("draw invalid field")
            rows.append(" ".join(fields))
    output = d / "draw.txt"
    output.write_text("\n".join(rows) + "\n")
    return str(output), f"document_host draw replay: traces={len(names)} steps={len(rows)-len(names)}"


def native_render():
    """Credit native_render only on complete GPU evidence in every selected mode: all native
    tests, tracked 1x/2x readbacks, settlement replay, and the finite window smoke."""
    global DRAW_TRACES_CACHE
    if DRAW_TRACES_CACHE is None:
        DRAW_TRACES_CACHE = draw_traces()
    traces, marker = DRAW_TRACES_CACHE
    env = {"MTL_DEBUG_LAYER": "1", "DOCUMENT_DRAW_TRACES": traces}
    for mode, flags in MODES:
        proc = run("odin", "test", NATIVE, "-vet", COLL, *flags, "-define:ODIN_TEST_INLINE=true", TRACK, FAIL_BAD, f"-out:{OUT}/native-{mode}",
                   env=env, label=f"native render {mode}")
        finished(proc.stdout, f"native -o:{mode}", native_test_count())
        rows = re.findall(r"^document_host native_render: scale=([0-9]+) size=([0-9]+)x([0-9]+) ink=([0-9]+) highlight=([0-9]+)/([0-9]+)$",
                          proc.stdout, re.MULTILINE)
        if ("Metal API Validation Enabled" not in proc.stdout or "Memory tracking is enabled" not in proc.stdout
                or len(rows) != 2 or proc.stdout.count("document_host native_render:") != 2):
            fail(f"native -o:{mode}: missing tracked Metal readbacks")
        for scale, row in enumerate(rows, 1):
            factor, width, height, ink, hits, total = map(int, row)
            if ((factor, width, height) != (scale, 200 * scale, 100 * scale)
                    or not 0 < ink <= width * height or not 0 < hits <= total <= width * height):
                fail(f"native -o:{mode}: invalid readback {row}")
        if proc.stdout.splitlines().count(marker) != 1:
            fail("missing settlement replay")
        exe = OUT / f"smoke-{mode}"
        run("odin", "build", NATIVE / "smoke", "-vet", COLL, *flags, f"-out:{exe}", label=f"build window smoke {mode}")
        text = run(exe, "--smoke", env=env, timeout=120, label=f"window smoke {mode}").stdout
        markers = [
            "Metal API Validation Enabled",
            "smoke: first frame committed and settled",
            "smoke: native callbacks=8 direct_dispatches=9 synthetic_stimuli=5",
            'smoke: synthetic pointer, scroll, copy and edit rejection verified (selected "こんに")',
            "smoke: resized frame",
            "settled with highlight [0, 3]; closing",
            "document_host window_smoke: leaks=0 bad_frees=0",
            "document_host window_smoke: ok",
        ]
        positions = [text.find(m) for m in markers]
        if any(text.count(m) != 1 for m in markers) or positions != sorted(positions):
            fail(f"window smoke -o:{mode}: missing or unordered native evidence")
        for prefix, wanted in (("smoke: native callbacks=", markers[2]),
                               ("document_host window_smoke: leaks=", markers[-2])):
            if [line for line in text.splitlines() if line.startswith(prefix)] != [wanted]:
                fail(f"window smoke -o:{mode}: conflicting callback or allocator evidence")
        results = re.findall(r"^document_host window_smoke: ok frames=([0-9]+) submitted=([0-9]+) completed=([0-9]+) resizes=([0-9]+) real_events_ignored=[0-9]+$",
                             text, re.MULTILINE)
        if len(results) != 1:
            fail(f"window smoke -o:{mode}: missing submission counters")
        frames, submitted, completed, resizes = map(int, results[0])
        if not (frames >= submitted >= 2 and submitted == completed and resizes >= 2):
            fail(f"window smoke -o:{mode}: incomplete settlement {results[0]}")
        log(f"native_render -o:{mode}: checked readbacks, synthetic input, resize and GPU settlement")
    PASSED.append("native_render")


PUB_QNT = PKG / "publication.qnt"
PUB_FOCUSED = ["publishTest", "staleAfterPublishTest", "needsLayoutTest", "replaceTest", "invalidateTest", "retryStageTest",
               "resizeTest", "resizeABATest", "staleRefreshTest", "refreshTest", "shortLassoTest", "lassoPendingTest", "lassoEmitTest", "lassoRetryTest",
               "hopTest", "hopMissEscapeTest", "hopNeedsLayoutTest"]


def publication_traces():
    return model_traces(PUB_QNT, OUT / "pub-itf", PUB_FOCUSED, "0x9b11")


def publication_replay(focused, rand, input_focused):
    exes = [OUT / f"replay-clean-{mode}" for mode in check_modes.modes()]
    for exe in exes:
        proc = run(exe, "--model", "publication", *focused, *rand,
                   label=f"publication replay clean {exe.name}")
        m = re.search(r"coverage: traces=(\d+) steps=(\d+) published=(\d+) obsolete=(\d+) changed=(\d+) replaced=(\d+) refreshed=(\d+) resized=(\d+) lasso=(\d+) hop=(\d+)", proc.stdout)
        if (not m or int(m.group(1)) != len(focused) + len(rand) or int(m.group(2)) < 4000
                or any(int(v) == 0 for v in m.groups()[2:])):
            fail(f"{exe.name}: publication replay did not witness progression")
    # Corrupt the serial field: the driver must reject with a serial mismatch.
    bad = OUT / "pub-itf/corrupt.itf.json"
    text = focused[0].read_text()
    idx = text.rfind('"serial"')
    pat = re.compile(r'("serial"\s*:\s*\{\s*"#bigint"\s*:\s*")(\d+)')
    if idx < 0 or not pat.search(text, idx):
        fail("publication trace shape unexpected for corruption")
    bad.write_text(text[:idx] + pat.sub(lambda mm: mm.group(1) + str(int(mm.group(2)) + 1), text[idx:], count=1))
    for exe in exes:
        result = run(exe, "--model", "publication", bad, expect=None,
                     label=f"publication replay corrupt {exe.name}")
        if not replay_rejected(result, "serial"):
            fail(f"publication corrupt {exe.name}: not rejected with serial STATE_MISMATCH")
        cross = run(exe, "--model", "publication", input_focused[0], expect=None,
                    label=f"publication replay cross-feed {exe.name}")
        reverse = run(exe, "--model", "input", focused[0], expect=None,
                      label=f"input replay cross-feed {exe.name}")
        for result in (cross, reverse):
            if result.returncode != 1 or ": BAD_TRACE step=0" not in result.stdout:
                fail(f"cross-feed {exe.name}: expected trace schema rejection")
    PASSED.append("publication_replay")


def interaction_replay():
    # Keep the reducer's isolated action model, and exercise the actual Host
    # separately so layout, focus and clipboard effects cannot be simulated away.
    names = ["retainedTest", "reverseCopyTest", "blurCaptureTest", "midpointTest"]
    directory = OUT / "interaction-itf"
    focused, random = model_traces(PKG / "interaction.qnt", directory, names, "12345")
    controls = [
        ("initial", 0, 0, "focused", True, "STATE_MISMATCH"),
        ("middle", 0, 4, "goalX", {"#bigint": "8"}, "STATE_MISMATCH"),
        ("reverse", 1, 2, "anchor", {"#bigint": "1"}, "STATE_MISMATCH"),
        ("payload", 1, 4, "copyLo", {"#bigint": "0"}, "HOST"),
        ("unknown", 2, 1, "op", "missing", "ACTION_REJECTED"),
    ]
    for mode in check_modes.modes():
        exe = OUT / f"replay-clean-{mode}"
        result = run(exe, "--model", "interaction", *focused, *random,
                     label=f"Host dispatch replay {mode}")
        match = re.search(r"coverage: traces=(\d+) steps=(\d+) retained=(\d+) reversed=(\d+) copies=(\d+) denied=(\d+) ignored=(\d+)", result.stdout)
        if (not match or int(match[1]) != len(focused) + len(random) or int(match[2]) < 4000
                or any(int(n) < 1 for n in match.groups()[2:])):
            fail(f"{mode}: incomplete Host input coverage")
        for label, trace, step, field, changed, kind in controls:
            data = json.loads(focused[trace].read_text())
            if data["states"][step][field] == changed:
                fail(f"{label}: unchanged negative control")
            data["states"][step][field] = changed
            bad = directory / f"{label}.json"
            bad.write_text(json.dumps(data))
            rejection = run(exe, "--model", "interaction", bad, expect=None,
                            label=f"Host dispatch {label} rejection {mode}")
            wanted = "payload" if label == "payload" else field
            marker = f": {kind} step={step} field={wanted} "
            if (rejection.returncode != 1 or marker not in rejection.stdout
                    or (kind == "STATE_MISMATCH" and not replay_rejected(rejection, field))):
                fail(f"{label}: expected {marker} in {mode}")
    PASSED.append("interaction_replay")


def main():
    enabled = fault_controls.wanted("verify:document-host", [(name, PKG / file, old) for name, file, old, *_ in
                                      (*MUTANTS, *REPLAY_MUTANTS, *PUB_MUTANTS, *INT_MUTANTS, *OVERLAY_MUTANTS)], report=log)
    if not enabled:
        SKIPPED.append("mutations")
    preflight()
    vectors = lean_and_vectors()
    odin_tests(vectors)
    example()
    deps()
    if enabled:
        mutations_native(vectors)
    focused, rand = quint_traces()
    replay(focused, rand)
    pub_focused, pub_rand = publication_traces()
    publication_replay(pub_focused, pub_rand, focused)
    interaction_replay()
    if enabled:
        mutations_replay(focused)
        mutations_model(pub_focused, PUB_MUTANTS, "publication", ["--model", "publication"])
        int_focused = [OUT / "interaction-itf" / (n + ".itf.json") for n in ("retainedTest", "reverseCopyTest", "blurCaptureTest", "midpointTest")]
        mutations_model(int_focused, INT_MUTANTS, "interaction", ["--model", "interaction"])
        mutations_native_overlay()
        PASSED.append("mutations")
    allocation()
    native_render()
    manifest = {"status": "complete" if not PENDING else "incomplete", "passed": PASSED, "pending": PENDING, "skipped": SKIPPED, "log": str(LOG),
                "commands": len(COMMANDS)}
    (EVIDENCE / "verdict.json").write_text(json.dumps(manifest))
    sys.exit(0 if not PENDING else 1)


if __name__ == "__main__":
    main()
