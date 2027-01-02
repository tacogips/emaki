"""Checks for odin/sprite_cache, its external consumer and the strip_window integration.

Run from the repository root with the pinned Raven executable built:

    mise exec -- python3 -B odin/sprite_cache/check.py

Every step runs in the foreground, appends its command, complete output and exit
status to <out>/commands.log (<out> is a fresh sprite-cache.XXXXXXXX in the Raven output directory
directory printed first) and the script stops at the first failure. Missing tools,
missing evidence (zero tests, missing banners, missing traces) and partial output
are failures, never skips. Mutation controls pass only when the unmodified copy
passes first and the single edited copy fails the one named test.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import formal_part
import raven_home
import check_modes  # noqa: E402
from mise_versions import quint_version  # noqa: E402
import quint_evaluator  # noqa: E402

ROOT = Path.cwd()
package = Path("odin/sprite_cache")
strip = Path("odin/strip_window")
model = package / "cache.qnt"
raven = str(raven_home.raven())
SEED = "12345"
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
GPU_ENV = {"MTL_DEBUG_LAYER": "1", "MTL_DEBUG_LAYER_ERROR_MODE": "assert"}

QUINT_ENV = {}  # preflight points the Quint children of run() at the staged evaluator
run_dir = out = LOG = BASE_ENV = None  # set by setup()


def setup():
    """Private run directory and evidence directory, made only when the check runs."""
    global run_dir, out, LOG, BASE_ENV
    build_root = subprocess.run([sys.executable, "-B", "scripts/odin_paths.py"], check=True, text=True,
                                stdout=subprocess.PIPE).stdout.strip()
    Path(build_root).mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix="run.", dir=build_root))
    out = Path(tempfile.mkdtemp(prefix="sprite-cache.", dir=raven_home.output_dir()))
    BASE_ENV = {**os.environ, "TMPDIR": str(run_dir), "TMP": str(run_dir), "TEMP": str(run_dir)}
    LOG = out / "commands.log"


def log(text):
    print(text, flush=True)
    if LOG is None:
        return
    with LOG.open("a") as f:
        f.write(text + "\n")


def run(*args, expect_fail=False, count_output=False, **env):
    args = [str(a) for a in args]
    log("$ " + " ".join(args))
    proc = subprocess.run(args, env={**BASE_ENV, **QUINT_ENV, **env}, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT)
    log(f"{len(proc.stdout.splitlines())} output lines" if count_output and proc.returncode == 0 else proc.stdout)
    log(f"exit {proc.returncode}")
    if not expect_fail and proc.returncode != 0:
        raise SystemExit(f"FAILED ({proc.returncode}): {' '.join(args)}; log {LOG}")
    return proc


def preflight():
    path = BASE_ENV.get("PATH")
    for tool in ("odin", "quint", "mise", "lean", "otool"):
        if shutil.which(tool, path=path) is None:
            raise SystemExit(f"Missing required tool: {tool}")
    ver = run("odin", "version").stdout
    if "dev-2026-12" not in ver:
        raise SystemExit(f"Odin dev-2026-12 is required, found: {ver.strip()}")
    if not (ROOT / raven).is_file() or not os.access(ROOT / raven, os.X_OK):
        raise SystemExit(f"Missing pinned Raven executable: {raven}")
    q = run("quint", "--version").stdout
    if q.strip() != quint_version():
        raise SystemExit(f"Quint version differs from the mise pin: {q.strip()!r}")
    lv = run("mise", "x", "--", "lean", "--version").stdout
    if "4.36.0" not in lv:
        raise SystemExit(f"Lean 4.36.0 via mise is required for the vector generator, found: {lv.strip()}")
    try:
        quint_home = quint_evaluator.stage(quint_evaluator.pinned_quint(ROOT), BASE_ENV, run_dir / "quint-home")
    except quint_evaluator.EvaluatorError as err:
        raise SystemExit(str(err))
    QUINT_ENV["QUINT_HOME"] = str(quint_home)
    if not shutil.which("odin", path=path):
        raise SystemExit("odin missing")


def tests_run(output, what):
    m = re.search(r"Finished (\d+) tests?", output)
    if not m or int(m.group(1)) == 0:
        raise SystemExit(f"{what}: no tests ran")
    if re.search(r"\d+ tests? failed", output) and not re.search(r"All tests were successful", output):
        raise SystemExit(f"{what}: failures reported")
    return int(m.group(1))


def deps():
    boundary = ("--forbid-tests-under", "odin")
    common = ("--forbid", "odin/strip_window", "--forbid", "odin/text_cache")
    r = run(sys.executable, "-B", DEPS, package, *common, "--require", "vendor/gekko/text",
            "--forbid", package / "replay", "--forbid", package / "bench", "--forbid", package / "oracle",
            "--forbid", package / "consumer", *boundary)
    run(sys.executable, "-B", DEPS, package / "consumer", *common, "--require", package,
        "--require", "vendor/gekko/text", *boundary)
    run(sys.executable, "-B", DEPS, package / "replay", *common, "--require", package,
        "--require", "vendor/raven/quint-odin", *boundary)
    run(sys.executable, "-B", DEPS, package / "oracle", *common, "--require", package, *boundary)
    run(sys.executable, "-B", DEPS, package / "bench", *common, "--require", package, *boundary)
    s = run(sys.executable, "-B", DEPS, strip, "--require", package, "--forbid-tests-under", package)
    # The tool prints one directory per line and a required subtree matches descendants, so
    # require the exact package directory as a whole line, not a substring.
    if str(package) not in s.stdout.splitlines():
        raise SystemExit("strip_window dependency output does not name odin/sprite_cache exactly")
    # The local source closure must be exactly the allowed directories.
    required = {str(package), "odin/controls", "odin/controls/measure"}
    native_dirs = required | {"vendor/gekko/metal", "vendor/gekko/paths", "vendor/gekko/text", "vendor/gekko/text_index"}
    allowed = {
        str(package): native_dirs,
        str(package / "consumer"): native_dirs | {str(package / "consumer")},
    }
    for entry, ok_dirs in allowed.items():
        proc = r if entry == str(package) else run(sys.executable, "-B", DEPS, entry, "--require", package, *boundary)
        lines = {l.strip() for l in proc.stdout.splitlines() if l.strip() and not l.startswith("exit ")}
        if not required <= lines <= ok_dirs:
            raise SystemExit(f"{entry}: dependency closure {sorted(lines)} is not within {sorted(ok_dirs)}")
    if "vendor/gekko/text" not in r.stdout.splitlines():
        raise SystemExit("odin/sprite_cache dependency output does not name vendor/gekko/text exactly")
    # The legacy draining tc_destroy is for standalone tests only: no production file calls it.
    for src in sorted((ROOT / strip).glob("*.odin")):
        if src.name.endswith("_test.odin"):
            continue
        for n, line in enumerate(src.read_text().splitlines(), 1):
            code = line.split("//")[0]
            if re.search(r"\btc_destroy\s*[:(]", code) and not (src.name == "textcache.odin" and re.match(r"\s*tc_destroy\s*::", code)):
                raise SystemExit(f"{src}:{n}: production code uses the legacy tc_destroy")
    tc = (ROOT / strip / "textcache.odin").read_text()
    if not re.search(r"@\(private\)\s*\ntc_destroy\s*::", tc):
        raise SystemExit("tc_destroy must be @(private) in odin/strip_window/textcache.odin")


# The complete suites built by odin_tests, one per configuration and mode. The reference and
# GPU selections run from them while the binary and its sources are unchanged.
BINARIES = {}


def source_digest():
    h = hashlib.sha256()
    for base in (ROOT / "odin", ROOT / "vendor/gekko"):
        for path in sorted(base.rglob("*.odin")):
            h.update(str(path.relative_to(ROOT)).encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()


def run_selected(label, mode, names, **env):
    """Run the named tests from one suite binary, in a process of their own."""
    if (label, mode) not in BINARIES:
        raise SystemExit(f"{label} -o:{mode}: the suite binary was not built")
    exe, digest, sources = BINARIES[label, mode]
    if not exe.is_file() or hashlib.sha256(exe.read_bytes()).hexdigest() != digest or source_digest() != sources:
        raise SystemExit(f"{label} -o:{mode}: the suite binary or its source drifted")
    return run(exe, f"-tests:{names}", **env)


def odin_tests():
    for target in (package, strip):
        run("odin", "check", target, "-no-entry-point", "-vet")
    sources = source_digest()
    for mode in check_modes.modes():
        o = f"-o:{mode}"
        exe = out / f"strip-{mode}"
        run("odin", "build", strip, "-build-mode:test", "-vet", o, FAIL_BAD, ONE, f"-out:{exe}")
        if not exe.is_file():
            raise SystemExit(f"strip {o}: no test binary was built")
        BINARIES["strip", mode] = (exe, hashlib.sha256(exe.read_bytes()).hexdigest(), sources)
        for label, target, extra in (
            ("library", package, ()),
            ("library+instr", package, ("-define:SPRITE_CACHE_INSTRUMENT=true",)),
            ("consumer", package / "consumer", ()),
            ("replay", package / "replay", ()),
            # Counters on: strip slot hits must show bounded candidates and no scans.
            ("strip+instr", strip, ("-define:SPRITE_CACHE_INSTRUMENT=true",)),
        ):
            # Real Metal tests run in the dedicated validated pass below.
            exe = out / f"{label.replace('/', '-')}-{mode}"
            proc = run("odin", "test", target, "-vet", o, FAIL_BAD, ONE, *extra, "-keep-executable", f"-out:{exe}")
            log(f"{label} {o}: {tests_run(proc.stdout, label)} tests")
            if not exe.is_file():
                raise SystemExit(f"{label} {o}: no test binary was kept")
            BINARIES[label, mode] = (exe, hashlib.sha256(exe.read_bytes()).hexdigest(), sources)


REFERENCE_TESTS = [
    "slot_cache_matches_a_naive_reference_under_random_pins",
    "frame_cache_matches_a_naive_reference_under_random_frames",
    "frame_hits_are_protected_and_older_residents_are_evicted_first",
]


def reference_tests():
    """The independent reference-model tests must each run, in every selected mode."""
    names = ",".join(f"emaki_sprite_cache.{n}" for n in REFERENCE_TESTS)
    for mode in check_modes.modes():
        proc = run_selected("library", mode, names)
        if tests_run(proc.stdout, f"reference {mode}") != len(REFERENCE_TESTS):
            raise SystemExit(f"reference -o:{mode}: expected exactly {len(REFERENCE_TESTS)} selected tests")
        log(f"reference tests -o:{mode}: ran")


GPU_TESTS = {
    package: [
        "frame_sprites_match_the_independent_model_and_warm_frames_reuse_textures",
        "eviction_after_completion_releases_real_textures",
        "slot_mode_holds_textures_until_release_with_real_sprites",
        "native_make_needs_a_ready_painter_and_maps_stages",
    ],
    package / "consumer": ["a_real_painter_serves_the_single_frame_pattern"],
    strip: [
        "offscreen_readback_at_1x",
        "offscreen_readback_at_2x",
        "offscreen_asymmetric_rounding_and_title_ink",
        "offscreen_focus_change_moves_the_focus_header",
        "offscreen_overview_and_stack_treatment",
        "offscreen_fractional_host_clip_guards_outside_pixels",
    ],
}
GPU_PREFIX = {package: "emaki_sprite_cache.", package / "consumer": "main.", strip: "emaki_strip_window."}
GPU_SUITES = {package: "library", package / "consumer": "consumer", strip: "strip"}
BAD_GPU = re.compile(r"validation|MTLDebug|assert(ion)? failed|command buffer.*(fail|error)|"
                     r"no (metal )?device|skipp", re.I)


def gpu_tests():
    for mode in check_modes.modes():
        for target, names in GPU_TESTS.items():
            for name in names:
                selected = f"{GPU_PREFIX[target]}{name}"
                proc = run_selected(GPU_SUITES[target], mode, selected, **GPU_ENV)
                if tests_run(proc.stdout, name) != 1:
                    raise SystemExit(f"{name}: expected exactly one selected test")
                if "Metal API Validation Enabled" not in proc.stdout:
                    raise SystemExit(f"{name}: Metal validation banner missing")
                if BAD_GPU.search(proc.stdout.replace("Metal API Validation Enabled", "")):
                    raise SystemExit(f"{name}: validation or skip diagnostics in output")
                log(f"gpu {name} -o:{mode}: validated")


def run_consumer():
    for mode in check_modes.modes():
        exe = out / f"consumer-app-{mode}"  # consumer-{mode} is the retained test binary
        run("odin", "build", package / "consumer", "-vet", f"-o:{mode}", FAIL_BAD, f"-out:{exe}")
        proc = run(exe)
        want = "consumer: hits=5 admissions=7 evictions=3 live=4 bytes=300"
        if want not in proc.stdout or "consumer: ok" not in proc.stdout:
            raise SystemExit(f"consumer -o:{mode}: unexpected output")
        if mode == check_modes.modes()[-1]:
            libs = run("otool", "-L", exe).stdout.splitlines()[1:]
            for line in libs:
                lib = line.strip().split(" ")[0]
                if lib and not (lib.startswith("/usr/lib/") or lib.startswith("/System/Library/Frameworks/")):
                    raise SystemExit(f"consumer links outside the system: {lib}")
    # Public/private boundary: private helpers must not be importable by a consumer.
    probe = out / "probe"
    (probe / "pub").mkdir(parents=True)
    (probe / "neg").mkdir()
    rel = os.path.relpath(ROOT / package, probe / "pub")  # same depth for pub and neg
    src = lambda call: 'package probe\nimport sc "%s"\nmain :: proc() {\n%s\n}\n' % (rel, call)
    (probe / "pub/main.odin").write_text(src("\t_ = sc.key_hash(sc.Key{})"))
    (probe / "neg/main.odin").write_text(src("\t_ = sc.bucket_of"))
    run("odin", "check", probe / "pub", "-vet")
    neg = run("odin", "check", probe / "neg", "-vet", expect_fail=True)
    if neg.returncode == 0 or "bucket_of" not in neg.stdout:
        raise SystemExit("private bucket_of was reachable from another package")


def bump_text(value):
    return {"#bigint": str(int(value["#bigint"]) + 1)} if isinstance(value, dict) and "#bigint" in value \
        else value + 1


def replayed(runner, traces):
    if not traces:
        raise SystemExit("No traces to replay")
    for trace in traces:
        if len(json.loads(Path(trace).read_text()).get("states", [])) < 2:
            raise SystemExit(f"{trace}: trace has no transitions")
    proc = run(runner, *traces)
    m = re.search(r"Replayed (\d+) traces", proc.stdout)
    if not m or int(m.group(1)) != len(traces):
        raise SystemExit("replay did not report every trace as replayed")
    log(f"replayed {len(traces)} traces")


def tamper(runner, traces):
    done = 0
    for trace in traces[:4]:
        data = json.loads(Path(trace).read_text())
        for field in ("hits", "bytes"):
            if field not in data["states"][-1]:
                raise SystemExit(f"{trace}: no field {field} to tamper")
            mutated = json.loads(json.dumps(data))
            mutated["states"][-1][field] = bump_text(data["states"][-1][field])
            path = out / f"tampered-{Path(trace).stem}-{field}.itf.json"
            path.write_text(json.dumps(mutated))
            proc = run(runner, path, expect_fail=True)
            step = len(data["states"]) - 1
            if proc.returncode != 1 or f"step {step}" not in proc.stdout or "STATE_MISMATCH" not in proc.stdout:
                raise SystemExit(f"Expected {field} mismatch in {path}")
            done += 1
        mutated = json.loads(json.dumps(data))
        mutated["states"][-1]["op"] = "bogus"
        path = out / f"tampered-{Path(trace).stem}-op.itf.json"
        path.write_text(json.dumps(mutated))
        proc = run(runner, path, expect_fail=True)
        if proc.returncode != 1 or "ACTION_REJECTED" not in proc.stdout:
            raise SystemExit(f"Expected bogus action rejection in {path}")
        done += 1
    if done == 0:
        raise SystemExit("No tampered trace was exercised")
    log(f"rejected {done} tampered traces")


DIRECTED = ("slotLifecycle slotBusy slotCrossSlot slotRollback slotEvictOrder frameLifecycle frameReject "
            "frameBusyAbort frameSuffix frameRollback reinit invalidInputs").split()


def quint():
    runner = out / "replay"
    run("odin", "build", package / "replay", "-vet", "-vet-packages:main", f"-out:{runner}")
    formal_part.modelled(model)
    run("quint", "test", model, "--match", "Test$", "--backend", "rust", f"--seed={SEED}",
        "--out-itf", out / "{test}.itf.json")
    traces = sorted(out.glob("*Test.itf.json"))
    for case in DIRECTED:
        if out / f"{case}Test.itf.json" not in traces:
            raise SystemExit(f"No trace for {case}")
    replayed(runner, traces)
    tamper(runner, traces)
    run("quint", "run", model, "--backend", "rust", "--max-samples=60", "--n-traces=60", "--max-steps=30",
        f"--seed={SEED}", "--out-itf", out / "random{seq}.itf.json")
    rnd = sorted(out.glob("random*.itf.json"))
    if len(rnd) != 60:
        raise SystemExit(f"expected 60 random traces, got {len(rnd)}")
    replayed(runner, rnd)
    # Coverage: the traces together must reach every action and both modes.
    seen_ops, seen_modes, seen_st = set(), set(), set()
    for t in traces + rnd:
        for s in json.loads(t.read_text())["states"]:
            seen_ops.add(s["op"])
            seen_modes.add(json.dumps(s["mode"]))
            seen_st.add(json.dumps(s["st"]))
    need = {"init", "acq_slot", "rel_slot", "begin", "acq_frame", "abort", "seal", "discard", "submit",
            "complete", "destroy"}
    if not need <= seen_ops or len(seen_modes) < 2 or len(seen_st) < 4:
        raise SystemExit(f"trace coverage incomplete: ops {sorted(need - seen_ops)} modes {len(seen_modes)}")
    log(f"coverage: {len(seen_ops)} ops, {len(seen_modes)} modes, {len(seen_st)} outcomes")
    (out / "seed.txt").write_text(f"seed={SEED}\n")
    witnesses = re.findall(r"^\s*val (no_\w+)\s*(?::[^=\n]+)?=", model.read_text(), re.M)
    if not witnesses:
        raise SystemExit("No witnesses in the model")
    for name in witnesses:
        w = run("quint", "run", model, "--backend", "rust", f"--invariant={name}", "--max-samples=3000",
                "--max-steps=40", f"--seed={SEED}", "--verbosity=1", expect_fail=True)
        if w.returncode != 1 or "[violation]" not in w.stdout:
            raise SystemExit(f"Witness {name} was not reached")
        log(f"witness reached: {name}")


def f64_bits(v):
    return struct.unpack("<Q", struct.pack("<d", v))[0]


def f32_bits(v):
    return struct.unpack("<I", struct.pack("<f", v))[0]


def py_hash(text, size, rgba, scale):
    """Independent FNV-1a 64 + fmix64 over the documented byte stream."""
    M = (1 << 64) - 1
    h = 14695981039346656037

    def feed(b):
        nonlocal h
        for x in b:
            h = ((h ^ x) * 1099511628211) & M
    canon = lambda bits, v: 0 if v == 0 else bits(v)
    feed(len(text).to_bytes(8, "little"))
    feed(text)
    feed(canon(f64_bits, size).to_bytes(8, "little"))
    for v in rgba:
        feed(canon(f32_bits, v).to_bytes(4, "little"))
    for v in scale:
        feed(canon(f64_bits, v).to_bytes(8, "little"))
    h ^= h >> 33
    h = (h * 0xff51afd7ed558ccd) & M
    h ^= h >> 33
    h = (h * 0xc4ceb9fe1a85ec53) & M
    h ^= h >> 33
    return h


def hash_vectors():
    cases = [(b"", 1.0, (0, 0, 0, 0), (1.0, 1.0)), (b"a", 12.5, (1, 0.5, 0.25, 1), (2.0, 1.0)),
             (b"a", 12.5, (-0.0, 0, 0, 1), (2.0, 1.0)), (b"a", 12.5, (0.0, 0, 0, 1), (2.0, 1.0)),
             ("日本語".encode(), 9.0, (1, 1, 1, 1), (1.0, 2.0)), (b"a\x00b", 9.0, (1, 1, 1, 1), (1.0, 2.0)),
             (b"x" * 300, 1e-300, (1e30, -1e30, 0.1, 3), (1e300, 5e-324))]
    lines = []
    for t, s, rgba, sc_ in cases:
        f = lambda v: f"{f64_bits(v):x}"
        g = lambda v: f"{f32_bits(v):x}"
        lines.append("hash %s %s %s %s %s %s %s %s %d" % (
            t.hex() or "-", f(s), *(g(v) for v in rgba), *(f(v) for v in sc_), py_hash(t, s, rgba, sc_)))
    return "\n".join(lines) + "\n"


def lean_and_oracle():
    lean = package / "proofs/Verified.lean"
    text = lean.read_text()
    code = re.sub(r"/-.*?-/", "", text, flags=re.S)
    code = re.sub(r"--[^\n]*", "", code)
    theorems = len(re.findall(r"^\s*theorem\s", code, re.M))
    if theorems == 0 or re.search(r"\bsorry\b|\badmit\b|^\s*axiom\s", code, re.M):
        raise SystemExit("Verified.lean has no theorems, a sorry or an axiom")
    formal_part.proved(lean)
    log(f"lean: {theorems} theorem declarations")
    vec = run("mise", "x", "--", "lean", "--run", lean, count_output=True).stdout
    lines = [l for l in vec.splitlines() if l.startswith(("fits ", "pix "))]
    if not any(l.startswith("fits ") for l in lines) or not any(l.startswith("pix ") for l in lines):
        raise SystemExit("Lean vector generator produced no fits/pix vectors")
    vectors = out / "vectors.txt"
    vectors.write_text("\n".join(lines) + "\n" + hash_vectors())
    exe = out / "oracle"
    run("odin", "build", package / "oracle", "-vet", FAIL_BAD, f"-out:{exe}")
    proc = run(exe, vectors)
    m = re.search(r"oracle: fits=(\d+) pix=(\d+) hash=(\d+) bad=0", proc.stdout)
    if not m or not all(int(x) > 0 for x in m.groups()):
        raise SystemExit("oracle did not compare every vector family")


EXPECTED = {
    "key-scale-y": "forced_collisions_distinguish_every_key_field",
    "pinned-victim": "a_pinned_entry_is_never_the_victim",
    "exact-fit": "fits_budget_matches_the_wide_reference",
    "release-leak": "duplicate_and_shared_pins_balance_per_slot",
    "frame-unprotected": "frame_hits_are_protected_and_older_residents_are_evicted_first",
    "no-touch-on-hit": "admission_evicts_the_shortest_eligible_prefix_in_recency_order",
}


def scratch(label):
    """A scratch tree whose siblings and vendor link to the checkout; only the library is copied."""
    tree = out / f"mut-{label}"
    (tree / "odin").mkdir(parents=True)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    for sib in (ROOT / "odin").iterdir():
        if sib.is_dir() and sib.name != package.name:
            (tree / "odin" / sib.name).symlink_to(sib)
    copy = tree / "odin" / package.name
    copy.mkdir()
    for f in (ROOT / package).glob("*.odin"):
        shutil.copy(f, copy / f.name)
    return copy


def mutate(label, rel, old, new):
    test = EXPECTED[label]
    copy = scratch(label)
    path = copy / rel
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"Mutation {label}: pattern not found exactly once in {rel}")
    path.write_text(text.replace(old, new))
    proc = run("odin", "test", copy, "-vet", FAIL_BAD, ONE, f"-out:{out}/mut-{label}-bin", expect_fail=True)
    finished = re.search(r"^Finished [1-9]\d* tests? in .+\. [1-9]\d* tests? failed\.$", proc.stdout, re.M)
    diag = re.search(rf"^\[ERROR\].*\.odin:\d+:{re.escape(test)}\(\)\]", proc.stdout, re.M)
    if proc.returncode != 1 or not finished or not diag:
        raise SystemExit(f"Mutation {label}: expected exit 1 and a completed failure in {test}")
    log(f"mutation killed: {label} by {test}")


MUTANTS = (
    ("key-scale-y", "key.odin", "e.scale == k.scale", "e.scale.x == k.scale.x"),
    ("pinned-victim", "cache.odin", "return cell.total != 0", "return false"),
    ("exact-fit", "arith.odin", "return charge <= limit - retained", "return charge < limit - retained"),
    ("release-leak", "cache.odin", "c.total_pins -= 1", "c.total_pins -= 0"),
    ("frame-unprotected", "cache.odin", "return c.active != 0 && cell.stamp == c.active", "return false"),
    ("no-touch-on-hit", "cache.odin", "touch(c, i)\n\t\tbump(&c.hits)", "bump(&c.hits)"),
)


def negative_controls():
    base = run("odin", "test", scratch("baseline"), "-vet", FAIL_BAD, ONE, f"-out:{out}/mut-base")
    tests_run(base.stdout, "mutation baseline")
    for mutant in MUTANTS:
        mutate(*mutant)


def main_checks():
    # Stream the full suite into the evidence log even if the supervisor times out.
    # The owned repo tasks are required and fail closed.
    for task in ("test:strip-window", "verify:strip-window"):
        log(f"$ mise run {task}")
        with LOG.open("a") as evidence:
            proc = subprocess.run(["mise", "run", task], env=BASE_ENV, stdout=evidence,
                                  stderr=subprocess.STDOUT)
        log(f"exit {proc.returncode}")
        if proc.returncode:
            raise SystemExit(f"mise run {task} failed; see {LOG}")
    log("$ mise run test")
    full = LOG.parent / f"{out.name}-full-suite.log"
    with full.open("w") as evidence:
        proc = subprocess.run(["mise", "run", "test"], env=BASE_ENV, stdout=evidence,
                              stderr=subprocess.STDOUT)
    log(f"exit {proc.returncode} (full log {full})")
    if proc.returncode:
        raise SystemExit(f"mise run test exited {proc.returncode}, see {full}")


def bench():
    """Time the uninstrumented build (-o:speed in the release check); take probe and victim counts from a separate instrumented one."""
    timed = run("odin", "run", package / "bench", "-vet", "-o:" + check_modes.product(), f"-out:{out}/bench", "--")
    counted = run("odin", "run", package / "bench", "-vet", "-o:" + check_modes.product(), "-define:SPRITE_CACHE_INSTRUMENT=true",
                  f"-out:{out}/bench-instr", "--")
    for label, proc, flag in (("timed", timed, "instrumented=false"), ("counted", counted, "instrumented=true")):
        rows = [l for l in proc.stdout.splitlines() if "impl=" in l]
        if flag not in proc.stdout or len(rows) != 12:
            raise SystemExit(f"bench {label}: expected {flag} and 12 result rows, got {len(rows)}")
        if any("victims=" not in l or "probes=" not in l for l in rows):
            raise SystemExit(f"bench {label}: rows must report probes and victims separately")
    shared = [l for l in counted.stdout.splitlines() if "impl=shared" in l and "workload=warm" in l]
    if len(shared) != 2 or any("probes=0 " in l or "victims=0 " not in l for l in shared):
        raise SystemExit("instrumented shared warm rows must show probes and no victim visits")
    log("bench: timed uninstrumented, counted instrumented")


def package_stages():
    """Everything about the package itself, without the repository tasks (test:sprite-cache)."""
    enabled = fault_controls.wanted("test:sprite-cache",
                                    [(name, package / file, old) for name, file, old, _ in MUTANTS])
    preflight()
    deps()
    odin_tests()
    reference_tests()
    gpu_tests()
    run_consumer()
    lean_and_oracle()
    quint()
    if enabled:
        negative_controls()
    bench()


def package_only():
    setup()
    log(f"artifacts {out}")
    try:
        package_stages()
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)


def main():
    setup()
    log(f"artifacts {out}")
    log(f"run dir {run_dir}")
    try:
        package_stages()
        main_checks()
        log("ALL CHECKS PASSED")
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)


if __name__ == "__main__":
    package_only() if sys.argv[1:] == ["package"] else main()
