"""Focused checks for odin/text_cache and its rich_layout integration.

Run `mise run verify:text-cache` from the project root to include the full
layout suite. With the pinned Raven executable built, a direct invocation
(`mise exec -- python -B odin/text_cache/check.py`) runs only the layout
measurement and mutation tests alongside the text cache checks.

Every step runs in the foreground, logs its command and exit status to
<out>/commands.log (<out> is a fresh text-cache-XXXXXXXX in the Raven output directory
printed first), and stops at the first failure. Nothing here passes unless the
command it ran exited zero (negative controls pass only when the mutated
production code is rejected by a real test failure, not by a compile error).
The workflow records the complete stdout as text-cache-check.log in the Raven output directory; that
file is current only when it ends with ALL CHECKS PASSED from this revision.
"""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home
from mise_versions import quint_version
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

ROOT = Path.cwd()
package = Path("odin/text_cache")
layout = Path("odin/rich_layout")
model = package / "cache.qnt"
raven = str(raven_home.raven())
SEED = "12345"

# Isolate temporary files, preserving the toolchain home. Quint caches its
# evaluator under HOME and its archive installer cannot handle spaces there.
build_root = subprocess.run([sys.executable, "-B", "scripts/odin_paths.py"], check=True, text=True,
                            stdout=subprocess.PIPE).stdout.strip()
Path(build_root).mkdir(parents=True, exist_ok=True)
run_dir = Path(tempfile.mkdtemp(prefix="run.", dir=build_root))
out = Path(tempfile.mkdtemp(prefix="text-cache-", dir=raven_home.output_dir()))
REAL_HOME = Path.home()
BASE_ENV = {**os.environ, "TMPDIR": str(run_dir), "TMP": str(run_dir),
            "TEMP": str(run_dir)}
# Tools that live under the real HOME stay reachable through PATH; keep it.
# The workflow captures stdout. Keep the per-run transcript separate.
LOG = out / "commands.log"


def log(text):
    print(text, flush=True)
    with LOG.open("a") as f:
        f.write(text + "\n")


def preflight():
    """Missing tools are a failure, never a skip."""
    path = BASE_ENV.get("PATH")
    for tool in ("odin", "quint", "mise"):
        if shutil.which(tool, path=path) is None:
            raise SystemExit(f"Missing required tool: {tool}")
    if not (ROOT / raven).is_file() or not os.access(ROOT / raven, os.X_OK):
        raise SystemExit(f"Missing pinned Raven executable: {raven}")
    version = subprocess.run(["quint", "--version"], env=BASE_ENV, text=True, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT).stdout
    if version.strip() != quint_version():
        raise SystemExit(f"Quint version differs from the mise pin: {version.strip()!r}")
    log(f"quint {version.strip()}")
    # The Rust backend evaluator must already be cached: the check never uses the
    # network, and a download into a path containing spaces breaks Quint's tar call.
    cache = REAL_HOME / ".quint"
    if not any(cache.glob("rust-evaluator-*/quint_evaluator*")):
        raise SystemExit(f"Quint Rust evaluator is not cached under {cache}; install it once "
                         "outside this check (it is never downloaded here)")


def tests_run(output, what):
    """Coverage: the Odin test runner must have run a nonzero number of tests."""
    m = re.search(r"Finished (\d+) tests?", output)
    if not m or int(m.group(1)) == 0:
        raise SystemExit(f"{what}: no tests ran")
    return int(m.group(1))


def run(*args, expect_fail=False, capture=False, **env):
    """Run one foreground command, log its status, and fail unless it meets expectation."""
    args = [str(a) for a in args]
    log("$ " + " ".join(args))
    proc = subprocess.run(args, env={**BASE_ENV, **env}, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT)
    log(proc.stdout)
    log(f"exit {proc.returncode}")
    if expect_fail:
        return proc
    if proc.returncode != 0:
        raise SystemExit(f"FAILED ({proc.returncode}): {' '.join(args)}")
    return proc


def run_layout_tests(label, directory, tests, mode):
    binary = out / label
    selected = [f"rich_layout.{test}" for test in tests]
    flags = ("-vet", f"-o:{mode}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true")
    log(f"test_binary {directory} -> {binary} {' '.join(flags)} -tests:{','.join(selected)}")
    status, output = check_jobs.test_binary(directory, binary, selected, flags, env=BASE_ENV)
    log(output)
    log(f"exit {status}")
    return subprocess.CompletedProcess([str(binary)], status, output)


def deps():
    script = ".agents/skills/odin-package-design/scripts/deps.py"
    boundary = ("--forbid-tests-under", "odin")
    run(sys.executable, "-B", script, package, "--forbid", "vendor/gekko", "--forbid", "vendor/raven",
        "--forbid", "odin/rich_paint", *boundary)
    run(sys.executable, "-B", script, package / "replay", "--require", package,
        "--require", "vendor/raven/quint-odin", "--forbid", "vendor/gekko", *boundary)
    run(sys.executable, "-B", script, layout, "--require", package, "--forbid", "odin/rich_paint", *boundary)


def odin_tests():
    run("odin", "check", package, "-no-entry-point", "-vet")
    run("odin", "check", layout, "-no-entry-point", "-vet")
    layout_tests = (
        "measured_warm_frames_do_no_shaping_and_changing_widths_do",
        "constrained_budget_evicts_the_previous_layout_and_keeps_the_shape",
        *(EXPECTED_TEST[label] for label in LAYOUT_MUTANTS),
    )
    for mode in check_modes.modes():
        proc = run("odin", "test", package, "-vet", f"-o:{mode}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                   "-define:ODIN_TEST_THREADS=1", f"-out:{out}/cache-{mode}")
        log(f"text_cache -o:{mode}: {tests_run(proc.stdout, 'text_cache')} tests")
        proc = run_layout_tests(f"layout-{mode}", layout, layout_tests, mode)
        if proc.returncode != 0 or tests_run(proc.stdout, "rich_layout") != len(layout_tests):
            raise SystemExit(f"rich_layout -o:{mode}: expected {len(layout_tests)} passing tests")
        log(f"rich_layout -o:{mode}: {len(layout_tests)} tests")
        measures = [line for line in proc.stdout.splitlines() if line.startswith("MEASURE ")]
        if not (any(line.startswith("MEASURE constrained budget=") for line in measures)
                and any(line.startswith("MEASURE uncached ") for line in measures)):
            raise SystemExit("Expected MEASURE lines from both native measurement tests")
        (out / f"measure-{mode}.txt").write_text("\n".join(measures) + "\n")
    # Deterministic: the counters must be identical between optimisation modes.
    if check_modes.release():
        a = (out / "measure-none.txt").read_text()
        b = (out / "measure-speed.txt").read_text()
        if a != b:
            raise SystemExit("Measurement counters differ between -o:none and -o:speed")
        log("measurement counters identical across modes")
    else:
        log("measurement counters: one mode ran (-o:none), nothing to compare")


def build_model_copy():
    """Build the replay driver, read the base charges, and bake them into a model copy."""
    runner = out / "replay"
    run("odin", "build", package / "replay", "-vet", "-vet-packages:main", f"-out:{runner}")
    consts = run(runner, "constants").stdout
    shape = re.search(r"SHAPE_BASE=(\d+)", consts)
    lay = re.search(r"LAYOUT_BASE=(\d+)", consts)
    if not shape or not lay:
        raise SystemExit("replay constants did not print SHAPE_BASE and LAYOUT_BASE")
    text = model.read_text()
    text, n1 = re.subn(r"(pure val SHAPE_BASE: int =) \d+", rf"\1 {shape.group(1)}", text)
    text, n2 = re.subn(r"(pure val LAYOUT_BASE: int =) \d+", rf"\1 {lay.group(1)}", text)
    if n1 != 1 or n2 != 1:
        raise SystemExit("Could not rewrite SHAPE_BASE/LAYOUT_BASE in the model")
    baked = out / "cache.qnt"
    baked.write_text(text)
    return runner, baked


def replayed(runner, traces):
    """Replay every trace; coverage means each has transitions and all were counted."""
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


def bump(value):
    """A changed copy of an ITF integer (plain or bigint encoded)."""
    if isinstance(value, dict) and "#bigint" in value:
        return {"#bigint": str(int(value["#bigint"]) + 1)}
    return value + 1


def tamper(runner, traces):
    """The replay must reject traces whose expected state or action was altered."""
    done = 0
    for trace in traces[:3]:
        data = json.loads(Path(trace).read_text())
        for field in ("epoch", "next_id", "serial", "budget", "ev"):
            if field not in data["states"][-1]:
                raise SystemExit(f"{trace}: no field {field} to tamper")
            mutated = json.loads(json.dumps(data))
            mutated["states"][-1][field] = bump(data["states"][-1][field])
            path = out / f"tampered-{Path(trace).stem}-{field}.itf.json"
            path.write_text(json.dumps(mutated))
            proc = run(runner, path, expect_fail=True)
            step = len(data["states"]) - 1
            expected = f"{path} step {step} action {data['states'][-1]['op']} kind STATE_MISMATCH"
            if (proc.returncode != 1 or expected not in proc.stdout
                    or f"field {field}: expected " not in proc.stdout):
                raise SystemExit(f"Expected {field} mismatch at step {step} of {path}")
            done += 1
        mutated = json.loads(json.dumps(data))
        mutated["states"][-1]["op"] = "bogus"
        path = out / f"tampered-{Path(trace).stem}-op.itf.json"
        path.write_text(json.dumps(mutated))
        proc = run(runner, path, expect_fail=True)
        expected = f"{path} step {len(data['states']) - 1} action bogus kind ACTION_REJECTED"
        if proc.returncode != 1 or expected not in proc.stdout:
            raise SystemExit(f"Expected bogus action rejection in {path}")
        done += 1
    if done == 0:
        raise SystemExit("No tampered trace was exercised")
    log(f"rejected {done} tampered traces")


def quint(runner, baked):
    run("quint", "typecheck", baked)
    proc = run("quint", "run", baked, "--backend", "rust", "--invariant=safe", "--max-samples=2000",
               "--max-steps=40", f"--seed={SEED}", "--verbosity=1")
    if "[ok] No violation found" not in proc.stdout:
        raise SystemExit("Quint did not confirm the safe invariant")
    run("quint", "test", baked, "--match", "Test$", "--backend", "rust", f"--seed={SEED}",
        "--out-itf", out / "{test}.itf.json")
    traces = sorted(out.glob("*Test.itf.json"))
    required = ("lifecycle retiredParent retiredChildKeepsParent duplicate slotsFull staleAfterReinit "
                "pressure exactFit zeroBudget allocationFailure epochExhaustion idExhaustion "
                "edgeExhaustion invalidInputs indexGrowth").split()
    for case in required:
        if out / f"{case}Test.itf.json" not in traces:
            raise SystemExit(f"No trace for {case}")
    replayed(runner, traces)
    tamper(runner, traces)
    # Random traces from the nondeterministic step action, replayed against production.
    run("quint", "run", baked, "--backend", "rust", "--max-samples=50", "--n-traces=50", "--max-steps=30",
        f"--seed={SEED}", "--out-itf", out / "random{seq}.itf.json")
    random_traces = sorted(out.glob("random*.itf.json"))
    if len(random_traces) != 50:
        raise SystemExit(f"expected 50 random traces, got {len(random_traces)}")
    replayed(runner, random_traces)
    # Every reachability witness must be violated (the state is reachable).
    witnesses = re.findall(r"val (no_\w+)\s*:", model.read_text())
    if not witnesses:
        raise SystemExit("No witnesses in the model")
    for name in witnesses:
        proc = run("quint", "run", baked, "--backend", "rust", f"--invariant={name}",
                   "--max-samples=3000", "--max-steps=40", f"--seed={SEED}", "--verbosity=1",
                   expect_fail=True)
        if (proc.returncode != 1 or "[violation]" not in proc.stdout
                or not re.search(rf"^\s*❌ {re.escape(name)}\s*$", proc.stdout, re.M)):
            raise SystemExit(f"Witness {name} was not reached")
        log(f"witness reached: {name}")


# The clean cache and layout suites run first. A different failing test,
# compilation failure, signal or partial transcript cannot certify a mutant.
EXPECTED_TEST = {
    "size-compare": "collision_matrix_distinguishes_every_field",
    "double-charge": "exact_fit_after_an_unpinned_clear_includes_the_index",
    "last-child": "retired_parent_is_kept_alive_by_a_retired_child_pin",
    "age": "admission_and_clock_helpers_match_exact_arithmetic",
    "delta-guard": "exact_fit_and_one_byte_short_include_the_index",
    "live-reinit": "reinitialising_a_live_cache_is_rejected_unchanged",
    "key-bytes-overflow": "key_byte_sums_are_checked",
    "lattice": "total_fit_rejects_interior_grapheme_offsets",
    "live-workspace-reinit": "reinitialising_a_live_workspace_is_rejected_without_leaking",
    "cf-release": "cf_creates_retains_and_releases_balance_on_every_lifecycle_path",
}
LAYOUT_MUTANTS = ("lattice", "live-workspace-reinit", "cf-release")


def require_detection(label, proc):
    test = EXPECTED_TEST[label]
    finished = re.search(
        r"^Finished (?:1 test in .+\. The test failed|[1-9]\d* tests? in .+\. [1-9]\d* tests? failed)\.$",
        proc.stdout, re.M)
    diagnostic = re.search(rf"^\[ERROR\].*\.odin:\d+:{re.escape(test)}\(\)\]", proc.stdout, re.M)
    if proc.returncode != 1 or not finished or not diagnostic or diagnostic.start() > finished.start():
        raise SystemExit(f"Mutation {label}: expected exit 1 and a completed failure in {test}")
    log(f"mutation killed: {label} by {test}")


def mutate(label, rel, old, new):
    """A mutated copy of the package must fail real tests, not merely fail to compile."""
    copy = out / f"mut-{label}"
    shutil.copytree(package, copy, ignore=shutil.ignore_patterns("replay", "proofs", "*.qnt"))
    path = copy / rel
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"Mutation {label}: pattern not found exactly once in {rel}")
    path.write_text(text.replace(old, new))
    proc = run("odin", "test", copy, "-vet", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
               "-define:ODIN_TEST_THREADS=1", f"-out:{out}/mut-{label}-bin", expect_fail=True)
    require_detection(label, proc)


def mutate_layout(label, rel, old, new):
    """The same control for odin/rich_layout.

    The package imports its siblings by relative path, so the mutated copy sits
    in a scratch tree whose odin/<sibling> entries link to the real packages and
    whose vendor/ links to the real vendor directory. Only rich_layout is copied.
    """
    tree = out / f"mut-layout-{label}"
    (tree / "odin").mkdir(parents=True)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    for sibling in (ROOT / "odin").iterdir():
        if sibling.is_dir() and sibling.name != layout.name:
            (tree / "odin" / sibling.name).symlink_to(sibling)
    copy = tree / "odin" / layout.name
    shutil.copytree(layout, copy, ignore=shutil.ignore_patterns("proofs", "*.md"))
    path = copy / rel
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"Mutation {label}: pattern not found exactly once in {rel}")
    path.write_text(text.replace(old, new))
    proc = run_layout_tests(f"mut-layout-{label}-bin", copy, (EXPECTED_TEST[label],), check_modes.modes()[0])
    require_detection(label, proc)


MUTANTS = (
    ("size-compare", "keys.odin", "f32_bits(a.size) != f32_bits(b.size) || ", ""),
    ("double-charge", "cache.odin", "c.nodes_charge += node.charge\n",
           "c.nodes_charge += node.charge * 2\n"),
    ("last-child", "cache.odin", "if parent != nil && !parent.visible && parent.pins == 0 && parent.edges == 0 {",
           "if false && parent != nil {"),
    ("age", "cache.odin", "epoch - last <= RECENT_AGE", "epoch - last < RECENT_AGE"),
    ("delta-guard", "cache.odin", "charge <= available && delta <= available - charge",
           "charge <= available"),
    ("live-reinit", "cache.odin", "	if c.ready {\n		return .Busy\n	}\n", ""),
    ("key-bytes-overflow", "keys.odin", "runs, ok = mul_checked(u64(len(key.runs)), u64(size_of(Run_Key)))",
           "runs, ok = u64(len(key.runs)) * u64(size_of(Run_Key)), true"),
)

LAYOUT_EDITS = (
    ("lattice", "cache.odin", "if known == 0 || ns.lattice_bytes[known - 1] != end {",
                  "if known == 0 {"),
    ("live-workspace-reinit", "plan_types.odin", "	if w.ready {\n		return .Invalid_Data\n	}\n	w^ = {}",
                  "	w^ = {}"),
    ("cf-release", "cache.odin", "\t\tcf_release(e.cf_text)\n", "\t\t_ = e.cf_text\n"),
)


def negative_controls():
    for mutant in MUTANTS:
        mutate(*mutant)
    for mutant in LAYOUT_EDITS:
        mutate_layout(*mutant)


def main():
    enabled = fault_controls.wanted("verify:text-cache", [(name, package / file, old) for name, file, old, _ in MUTANTS]
                                    + [(name, Path("odin/rich_layout") / file, old)
                                       for name, file, old, _ in LAYOUT_EDITS])
    log(f"artifacts {out}")
    log(f"run dir {run_dir}")
    try:
        preflight()
        deps()
        odin_tests()
        runner, baked = build_model_copy()
        quint(runner, baked)
        if enabled:
            negative_controls()
        theorems = len(re.findall(r"^\s*theorem\s", (package / "proofs/Verified.lean").read_text(), re.M))
        if theorems == 0:
            raise SystemExit("Verified.lean contains no theorems")
        formal_part.proved(package / "proofs/Verified.lean")
        log(f"lean: {theorems} theorems checked")
        log("ALL CHECKS PASSED")
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
