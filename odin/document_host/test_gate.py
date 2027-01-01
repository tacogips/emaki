"""Focused control for the vector-summary gate; run from the checkout root."""
import ast
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home
import re
from types import SimpleNamespace

source = Path("odin/document_host/check.py").read_text()
tree = ast.parse(source)
function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "odin_tests")


class GateFailure(Exception):
    pass


def fail(message):
    raise GateFailure(message)


# The Python oracle must reject inputs that the Odin test cannot represent in
# the signed arguments of fit_slot and stack_step, before Odin narrows them.
oracle_names = {"cross_check", "ref_checked", "ref_fit", "ref_stack", "ref_floor"}
oracle_nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in oracle_names]
oracle_ns = {"fail": fail}
exec(compile(ast.Module(body=oracle_nodes, type_ignores=[]), "check.py", "exec"), oracle_ns)
oracle_ns["cross_check"](["fit 1 1 1 1 1 1 1", "stack 0 1 2147483647 1 1"])
for vector in (
    "fit 9223372036854775808 1 1 1 1 1 1",
    "fit 1 9223372036854775808 1 1 1 1 1",
    "fit 1 1 9223372036854775808 1 1 1 1",
    "stack 9223372036854775808 1 2147483647 0 0",
    "stack 0 9223372036854775808 2147483647 0 0",
):
    try:
        oracle_ns["cross_check"]([vector])
    except GateFailure as error:
        assert "outside i64" in str(error), error
    else:
        raise AssertionError(f"out-of-range vector accepted: {vector}")

# Test both sides of the signed boundary with otherwise correct reference
# results. A rejection must be due to representability, not bad arithmetic.
i64_max = (1 << 63) - 1
for vector in (
    f"fit {i64_max} 1 1 1 1 1 1",
    f"fit 1 {i64_max} 1 1 1 1 {i64_max}",
    f"fit 1 1 {i64_max} 1 1 1 1",
    f"stack {i64_max} 1 {i64_max + 1} 1 {i64_max + 1}",
    f"stack 0 {i64_max} {i64_max} 1 {i64_max}",
):
    oracle_ns["cross_check"]([vector])
for vector in (
    f"fit {i64_max + 1} 1 1 1 1 1 1",
    f"fit 1 {i64_max + 1} 1 1 1 1 {i64_max + 1}",
    f"fit 1 1 {i64_max + 1} 1 1 1 1",
    f"stack {i64_max + 1} 1 {i64_max + 2} 1 {i64_max + 2}",
    f"stack 0 {i64_max + 1} {i64_max + 1} 1 {i64_max + 1}",
):
    try:
        oracle_ns["cross_check"]([vector])
    except GateFailure as error:
        assert "outside i64" in str(error), error
    else:
        raise AssertionError(f"unrepresentable but arithmetically valid vector accepted: {vector}")


# Exercise each admission identity selector and ticket boundary against the
# independent reference, then flip the expected bit as a negative control.
for changed in range(8):
    for latest in (0, 6, 7):
        for used in (0, 1):
            expected = int(changed == 0 and latest == 6 and used == 0)
            oracle_ns["cross_check"]([f"admission {changed} {latest} {used} {expected}"])
            try:
                oracle_ns["cross_check"]([f"admission {changed} {latest} {used} {1 - expected}"])
            except GateFailure as error:
                assert "disagrees with the Python reference" in str(error), error
            else:
                raise AssertionError("flipped admission result accepted")
for vector in ("admission 8 6 0 0", "admission 0 6 2 0", "admission 0 6 0 2"):
    try:
        oracle_ns["cross_check"]([vector])
    except GateFailure as error:
        assert "invalid admission vector" in str(error), error
    else:
        raise AssertionError(f"invalid admission vector accepted: {vector}")


class Vectors:
    def read_text(self):
        return "checked one\nchecked two\nfit one\nstack one\nfloor one\ncount one\nadmission one\nwindow one\ninter one\nstop one\n"


def exercise(summary):
    ns = dict(test_names=lambda: ["case"], run=lambda *a, **kw: SimpleNamespace(stdout=summary),
              finished=lambda *a: None, fail=fail, re=re, PKG=Path("odin/document_host"),
              COLL="", MODES=(("none", ()),), ONE="", TRACK="", FAIL_BAD="",
              OUT=raven_home.output_dir(), PASSED=[], log=lambda s: None,
              ROOT=Path.cwd(), SUITES={}, binary_record=lambda *a: None)
    exec(compile(ast.Module(body=[function], type_ignores=[]), "check.py", "exec"), ns)
    ns["odin_tests"](Vectors())


exercise("document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1")
print("clean summary accepted")
try:
    exercise("document_host vectors: compared checked=1 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1")
except GateFailure as error:
    assert "vector counts do not match oracle" in str(error), error
    print("single changed count rejected:", error)
else:
    raise AssertionError("incorrect count accepted")

try:
    exercise("document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1\n"
             "document_host vectors: compared checked=1 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1")
except GateFailure as error:
    assert "vector counts do not match oracle" in str(error), error
    print("conflicting vector summaries rejected:", error)
else:
    raise AssertionError("conflicting vector summaries accepted")

# Even identical duplicates must not conceal repeated or mixed test output.
try:
    exercise("document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1\n"
             "document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1")
except GateFailure as error:
    assert "vector counts do not match oracle" in str(error), error
    print("duplicate matching vector summaries rejected:", error)
else:
    raise AssertionError("duplicate matching vector summaries accepted")

# Admission vectors must be accounted for in the Odin summary, including
# exactly one summary and the full oracle count.
for summary in (
    "document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1",
    "document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=0 window=1 inter=1 stop=1",
    "document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=2 window=1 inter=1 stop=1",
):
    try:
        exercise(summary)
    except GateFailure as error:
        assert "vector counts do not match oracle" in str(error), error
    else:
        raise AssertionError(f"invalid admission summary accepted: {summary}")
print("admission summary controls passed")

witness = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "witness_violation")
ns = {"re": re}
exec(compile(ast.Module(body=[witness], type_ignores=[]), "check.py", "exec"), ns)
check = ns["witness_violation"]
assert check("[violation] Found an issue\n  ❌ never_cap\nerror: Invariant violated\n", "never_cap")
assert not check("[violation] Found an issue\n  ❌ never_cap_other\n", "never_cap")
assert not check("error: never_cap\n[violation] unrelated\n", "never_cap")
print("witness invariant controls passed")

# The marker and exact invariant must occur together, not in separate diagnostics.
assert not check("[violation] Found an issue\n  ❌ another\nerror: never_cap\n", "never_cap")
assert not check("[violation] Found an issue\n  ❌ never_cap_suffix\n", "never_cap")
assert not check("[violation] Found an issue\n  ❌ neverXcap\n", "never.cap")
assert check("[violation] Found an issue\n  ❌ never.cap\n", "never.cap")
assert not check("  ❌ never_cap\n", "never_cap")
assert not check("[violation] Found an issue\n  ❌ another\n  ❌ never_cap\n", "never_cap")
assert not check("[violation] Found an issue\n  ❌ never_cap extra\n", "never_cap")
assert not check("[violation] Found an issue\n\n  ❌ never_cap\n", "never_cap")
assert not check("[violation] Found an issue\n  ❌\n  never_cap\n", "never_cap")
print("witness diagnostic isolation and literal-name controls passed")

# Replay failures count only when the intended field is on the mismatch line.
replay_check = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "replay_field_mismatch")
ns = {"re": re}
exec(compile(ast.Module(body=[replay_check], type_ignores=[]), "check.py", "exec"), ns)
check = ns["replay_field_mismatch"]
assert check("trace: STATE_MISMATCH step=2 field=count expected 1 actual 2\n", "count")
assert not check("count-trace: STATE_MISMATCH step=2 field=mcount expected 1 actual 2\n", "count")
assert not check("trace: STATE_MISMATCH step=2 field=motion expected 1 actual 2\ncount\n", "count")
assert not check("trace: DECODE step=2 field=count expected 1 actual 2\n", "count")
assert not check("trace: STATE_MISMATCH step=2 field=count_suffix expected 1 actual 2\n", "count")
# Field names are literal and the expected and actual values must be present on
# the diagnostic line, even when another line contains plausible values.
assert check("trace: STATE_MISMATCH step=0 field=cursor.x expected 0 actual 1\n", "cursor.x")
assert not check("trace: STATE_MISMATCH step=0 field=cursorXx expected 0 actual 1\n", "cursor.x")
assert not check("trace: STATE_MISMATCH step=2 field=count expected 1\n actual 2\n", "count")
assert not check("trace: STATE_MISMATCH step=2 field=count expected  actual 2\n", "count")
assert not check("trace: STATE_MISMATCH step=2 field=count expected 1 actual \n", "count")
assert not check("trace: STATE_MISMATCH step=-1 field=count expected 1 actual 2\n", "count")
assert not check("trace: STATE_MISMATCH step=2 field=count expected 1 actual 1\n", "count")
assert not check("trace: STATE_MISMATCH step=٢ field=count expected 1 actual 2\n", "count")
assert not check("trace: STATE_MISMATCH step=2 field=count expected 1 actual 2 extra\n", "count")
# Mixed output must not combine an equal target-field record with an unrelated
# mismatch, but an actual target mismatch later in the output must be found.
assert not check("trace one: STATE_MISMATCH step=1 field=count expected 7 actual 7\n"
                 "trace two: STATE_MISMATCH step=2 field=motion expected 7 actual 8\n", "count")
assert check("trace one: STATE_MISMATCH step=1 field=count expected 7 actual 7\n"
             "trace two: STATE_MISMATCH step=2 field=count expected -1 actual 0\n", "count")
assert not check("trace: STATE_MISMATCH step=2 field=count expected -1 actual -1\n", "count")
assert not check("trace: STATE_MISMATCH step=2 field=count expected 1 actual 2\n", "motion")
print("replay mismatch field isolation controls passed")

# A mutation diagnostic alone is insufficient if another test was the one
# reported as failed by the runner.
mutation_node = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "mutation_failure")
mutation_ns = {"re": re}
exec(compile(ast.Module(body=[mutation_node], type_ignores=[]), "check.py", "exec"), mutation_ns)
mutation_check = mutation_ns["mutation_failure"]
assert mutation_check("floor mismatch: floor 0 0\nFinished 1 test in 20.643ms. The test failed.\n - document_host.lean_vectors_match_production_helpers \texpected bad to be 0, got 11\n",
                      "floor mismatch:", "lean_vectors_match_production_helpers")
assert not mutation_check("floor mismatch: floor 0 0\nFinished 1 test in 20.643ms. The test was successful.\n - document_host.lean_vectors_match_production_helpers  failed\n",
                          "floor mismatch:", "lean_vectors_match_production_helpers")
assert mutation_check("floor mismatch: floor 1 1\nFinished 1 test in 1ms. 1 test failed.\n - document_host.lean_vectors_match_production_helpers  expected bad\n",
                      "floor mismatch:", "lean_vectors_match_production_helpers")
assert not mutation_check("floor mismatch: floor 1 1\nFinished 2 tests in 1ms. 1 test failed.\n - document_host.lean_vectors_match_production_helpers  expected bad\n",
                          "floor mismatch:", "lean_vectors_match_production_helpers")
# A single-test summary cannot substantiate a second failed-test entry. Nor
# should duplicated or contradictory summaries be accepted as one run.
for contradictory in (
    "floor mismatch: floor 1 1\nFinished 1 test in 1ms. The test failed.\n - document_host.other  failed\n - document_host.lean_vectors_match_production_helpers  failed\n",
    "floor mismatch: floor 1 1\nFinished 1 test in 1ms. The test failed.\n - document_host.lean_vectors_match_production_helpers  failed\n - document_host.lean_vectors_match_production_helpers  failed\n",
    "floor mismatch: floor 1 1\nFinished 1 test in 1ms. The test was successful.\nFinished 1 test in 1ms. The test failed.\n - document_host.lean_vectors_match_production_helpers  failed\n",
):
    assert not mutation_check(contradictory, "floor mismatch:", "lean_vectors_match_production_helpers"), contradictory
assert not mutation_check("floor mismatch: floor 1 1\n - document_host.other_test  failed\n",
                          "floor mismatch:", "lean_vectors_match_production_helpers")
assert not mutation_check(" - document_host.lean_vectors_match_production_helpers  failed\n",
                          "floor mismatch:", "lean_vectors_match_production_helpers")
assert not mutation_check("floor mismatch:\n - document_host.lean_vectors_match_production_helpers_extra  failed\n",
                          "floor mismatch:", "lean_vectors_match_production_helpers")
print("mutation diagnostic and failed-test controls passed")

# A matching marker from a different failing test is not evidence that the
# intended test detected the mutation. Keep the unrelated diagnostic and the
# intended failure summary in separate blocks to expose cross-test attribution.
assert not mutation_check(
    "[document_host.other_test] floor mismatch: floor 1 1\n"
    "[document_host.lean_vectors_match_production_helpers] unrelated assertion\n"
    " - document_host.other_test  failed\n"
    " - document_host.lean_vectors_match_production_helpers  failed\n",
    "floor mismatch:", "lean_vectors_match_production_helpers")
print("mutation diagnostic attribution control passed")

# A marker in an unrelated informational line is not the failing assertion.
# The runner still reports exactly the intended test, but for a different reason.
assert not mutation_check(
    "fixture name: floor mismatch: floor 1 1\n"
    "[document_host.lean_vectors_match_production_helpers] unrelated assertion\n"
    "Finished 1 test in 1ms. The test failed.\n"
    " - document_host.lean_vectors_match_production_helpers  unrelated assertion\n",
    "floor mismatch:", "lean_vectors_match_production_helpers")

# Exercise the control orchestration with recorded commands: one clean binary per package,
# one build per changed tree, one selected test per execution and no build for the
# allocation sweep. Nothing is compiled or executed.
import hashlib
import shutil
import tempfile

BINARY_HELPERS = {"source_digest", "build_test", "binary_record", "run_test"}
orchestration = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in
                 BINARY_HELPERS | {"mutations_native", "mutations_native_overlay", "check_overlay_mutant",
                                   "allocation", "mutation_failure", "finished"}]
native_tables = [n for n in tree.body if isinstance(n, ast.Assign)
                 and any(isinstance(t, ast.Name) and t.id in {"MUTANTS", "OVERLAY_MUTANTS"} for t in n.targets)]
OVERLAY_TEST = "document_host_native.host_text_renders_at_1x_and_2x_with_independent_probes"
OVERLAY_DIAGNOSTICS = {"native_selection_bg": "published highlight covers 0",
                       "native_lasso_preview": "scale 1 preview changed=0"}
SWEEP = "document_host.allocation_fault_sweep_every_ordinal"
SWEEP_LINE = "document_host allocation: baseline=26 reached=26 surfaced=26 oom=26 leaks=0 bad_frees=0\n"


def passing(extra=""):
    return extra + "Finished 1 test in 1ms. The test was successful.\n"


PACKAGE_ENV = {"DOCUMENT_HOST_VECTORS": "vectors"}
OVERLAY_ENV = {"MTL_DEBUG_LAYER": "1", "DOCUMENT_DRAW_TRACES": "draw.txt"}
# The one substitution the driver declares for each mutant tree.
edits = {node.targets[0].id: ast.literal_eval(node.value) for node in native_tables}
overlay_edits = {m[0]: m[1:4] for m in edits["OVERLAY_MUTANTS"]}
SOURCE_EDITS = {m[0]: m[1:4] for m in edits["MUTANTS"]}
SOURCE_EDITS.update(overlay_edits)
assert len(SOURCE_EDITS) == 18, sorted(SOURCE_EDITS)
assert overlay_edits == {
    "native_selection_bg": ("native/published.odin", "color = color})", "color = rl.Color{0, 0, 0, 0}})"),
    "native_lasso_preview": ("native/overlay.odin", "if !host.overlay_hit(s.host,b) {continue}",
                             "if host.overlay_hit(s.host,b) {continue}"),
}, overlay_edits


def check_tree(package, name, which):
    """At build time the compiled tree is the private one, holding only the declared substitution."""
    tree = Path(package).parents[1 if Path(package).name != "native" else 2]
    assert tree.parent.name == name and tree.name == which and Path(package).is_relative_to(tree / "odin/document_host"), \
        f"build {name} {which}: compiled {package}"
    written = sorted(f.relative_to(tree).as_posix() for f in (tree / "odin").rglob("*") if f.is_file())
    if which == "clean":
        assert written == [], f"build {name} {which}: the clean copy has edits {written}"
        return
    rel, old, new = SOURCE_EDITS[name]
    target = f"odin/document_host/{rel}"
    assert written == [target], f"build {name} {which}: expected only {target} written, found {written}"
    original = (Path.cwd() / target).read_text()
    assert original.count(old) == 1 and (tree / target).read_bytes() == original.replace(old, new).encode(), \
        f"build {name} {which}: {target} differs from the declared substitution"


def orchestrate(tamper=None):
    scratch = tempfile.TemporaryDirectory(prefix="document-host-gate-", dir=raven_home.output_dir())
    out = Path(scratch.name)
    builds, runs, logs = [], [], []
    ns = {}

    def copytree(source, target, **kw):
        (Path(target) / "document_host/native").mkdir(parents=True, exist_ok=True)

    def result(exe, test, env):
        if test == SWEEP:
            return SimpleNamespace(returncode=0, stdout=passing(SWEEP_LINE))
        name = Path(exe).parent.name if Path(exe).parent.name != "mutant" else Path(exe).parent.parent.name
        if Path(exe).parent.name != "mutant":
            return SimpleNamespace(returncode=0, stdout=passing())
        if test == OVERLAY_TEST:
            short = test.split(".")[1]
            return SimpleNamespace(returncode=1, stdout=
                f"[ERROR] --- [t] [render_test.odin:1:{short}()] {OVERLAY_DIAGNOSTICS[name]}\n"
                f"Finished 1 test in 1ms. The test failed.\n - {test}  failed\n")
        marker = next(m[4] for m in ns["MUTANTS"] if m[0] == name)
        return SimpleNamespace(returncode=1, stdout=
            f"{marker} seen\n[ERROR] {marker}\nFinished 1 test in 1ms. The test failed.\n - {test}  failed\n")

    def fake_run(*args, expect=0, env=None, label=None, **kw):
        argv = [str(a) for a in args]
        if argv[0] == "odin":
            exe = next(a for a in argv if a.startswith("-out:"))[5:]
            defines = [a.split("=", 1)[1] for a in argv if a.startswith("-define:ODIN_TEST_NAMES=")]
            builds.append((argv[1], argv[2], exe, defines))
            tree = Path(exe).parent
            check_tree(argv[2], tree.parent.name, tree.name)
            tree.mkdir(parents=True, exist_ok=True)
            Path(exe).write_text(f"binary {len(builds)}\n")
            if argv[1] != "test":
                return SimpleNamespace(returncode=0, stdout="")
            test = defines[0] if defines else ""  # `odin test` also runs what it built
        else:
            exe = argv[0]
            selected = [a[7:] for a in argv[1:] if a.startswith("-tests:")]
            assert len(selected) == 1 and len(argv) == 2, argv
            test = selected[0]
        if test != SWEEP:
            side = Path(exe).parent.name
            want_expect = None if side == "mutant" else 0
            assert expect == want_expect, f"{side} run {test}: expect={expect!r}, want {want_expect!r}"
            if test == OVERLAY_TEST:
                assert env == OVERLAY_ENV, f"overlay {side} run: env {env!r}"
            else:
                assert env == PACKAGE_ENV, f"{side} run {test}: env {env!r}"
        runs.append((exe, test))
        if tamper:
            tamper(builds, runs)
        return result(exe, test, env)

    ns.update(run=fake_run, ROOT=Path.cwd(), PKG=Path("odin/document_host"), OUT=out, RUN_DIR=out,
              shutil=SimpleNamespace(copytree=copytree, ignore_patterns=shutil.ignore_patterns), fail=fail,
              log=logs.append, re=re, Path=Path, hashlib=hashlib, PASSED=[], SUITES={}, CLEAN={},
              DRAW_TRACES_CACHE=("draw.txt", "marker"), COLL="-collection:emaki=odin", ONE="-define:one",
              TRACK="-define:track", FAIL_BAD="-define:bad", MODES=(("none", ("-o:none",)),))
    exec(compile(ast.Module(body=native_tables + orchestration, type_ignores=[]), "check.py", "exec"), ns)
    with scratch:
        ns["mutations_native"](Path("vectors"))
        ns["mutations_native_overlay"]()
        control_builds, control_runs = list(builds), list(runs)
        if "binary_record" in ns:
            suite = out / "tests-none"
            suite.write_text("suite\n")
            ns["SUITES"]["none"] = ns["binary_record"](suite, Path.cwd() / "odin/document_host")
        ns["allocation"]()
    return ns, control_builds, control_runs, builds[len(control_builds):], runs[len(control_runs):], logs


ns, builds, runs, late_builds, late_runs, logs = orchestrate()
mutants = ns["MUTANTS"]
assert len(mutants) == 16
assert len(builds) == 20, f"{len(builds)} control builds"
assert {kind for kind, *_ in builds} == {"build"} and not any(defines for *_, defines in builds)
assert len({exe for _, _, exe, _ in builds}) == 20, "a binary path was built twice"
assert len(runs) == 36, f"{len(runs)} control runs"
clean = [exe for _, _, exe, _ in builds if Path(exe).parent.name != "mutant"]
assert len(clean) == 2, clean
assert sorted(sum(run[0] == exe for run in runs) for exe in clean) == [2, 16]
for exe in {exe for _, _, exe, _ in builds} - set(clean):
    assert sum(run[0] == exe for run in runs) == 1, exe
assert sorted(test for exe, test in runs if exe in clean) == sorted(test for exe, test in runs if exe not in clean)
assert [test for exe, test in runs if exe in clean][:16] == [f"document_host.{m[5]}" for m in mutants]
assert [test for _, test in runs] == ([f"document_host.{m[5]}" for m in mutants for _ in ("clean", "mutant")]
                                      + [OVERLAY_TEST] * 4), runs
assert sum(line.startswith("mutation ") for line in logs) == 18, logs
assert late_builds == [] and [test for _, test in late_runs] == [SWEEP], (late_builds, late_runs)
assert Path(late_runs[0][0]).name == "tests-none" and ns["PASSED"] == ["allocation"]


def drifted(tamper):
    try:
        orchestrate(tamper)
    except GateFailure as error:
        assert "drifted" in str(error), error
    else:
        raise AssertionError("a changed binary or source was reused")


def replace_clean_binary(builds, runs):
    if len(runs) == 1:
        Path(builds[0][2]).write_text("replaced\n")


def change_clean_source(builds, runs):
    if len(runs) == 1:
        (Path(builds[0][1]) / "added.odin").write_text("package document_host\n")


drifted(replace_clean_binary)
drifted(change_clean_source)
print("controls build 20 binaries for 36 single-test runs and reuse the suite for the sweep")

finished = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "finished")
ns = {"re": re, "fail": fail}
exec(compile(ast.Module(body=[finished], type_ignores=[]), "check.py", "exec"), ns)
check_finished = ns["finished"]
check_finished("Finished 1 test in 14.376ms. The test was successful.", "control", 1)
check_finished("Finished 65 tests in 12.253ms. All tests were successful.", "control", 65)
for output, expected in (
    ("Finished 1 test. All tests were successful.", "failures reported"),
    ("Finished 1 test. The test was successful.\n1 test failed", "failures reported"),
    ("Finished 1 test.", "failures reported"),
    ("Finished 1 test.\nUnrelated diagnostic: The test was successful.", "failures reported"),
    ("Finished 1 test. 1 test failed. The test was successful.", "failures reported"),
    ("Finished 1 test. The test was successful. 1 test skipped.", "skipped tests reported"),
    ("Finished 1 test. The test was successful.\n2 tests failed", "failures reported"),
    ("Finished 1 test. The test was successful.\nFAIL: native probe", "failures reported"),
    ("Finished 1 test. The test was successful.\n  Failed: allocation probe", "failures reported"),
    ("Finished 1 test. The test was successful.\nSKIPPED: native probe", "skipped tests reported"),
    ("Finished 0 tests. The test was successful.", "ran 0 tests, expected 1"),
    ("Finished 1 test. The test was successful. Finished 2 tests.", "ran 0 tests, expected 1"),
):
    try:
        check_finished(output, "control", 1)
    except GateFailure as error:
        assert expected in str(error), error
    else:
        raise AssertionError(f"invalid test summary accepted: {output}")
print("test completion and failure controls passed")

# The allocation fix must preserve the same failure rules for multi-test runs.
for output, expected in (
    ("Finished 65 tests in 12ms. The test was successful.", "failures reported"),
    ("Finished 65 tests in 12ms. All tests were successful.\n1 test failed", "failures reported"),
    ("Finished 65 tests in 12ms. All tests were successful.\nFAILED: another test", "failures reported"),
    ("Finished 65 tests in 12ms. All tests were successful.\n1 test skipped", "skipped tests reported"),
    ("Finished 64 tests in 12ms. All tests were successful.", "ran 64 tests, expected 65"),
):
    try:
        check_finished(output, "plural control", 65)
    except GateFailure as error:
        assert expected in str(error), error
    else:
        raise AssertionError(f"invalid plural test summary accepted: {output}")
print("plural summary failure controls passed")

# A passing allocation summary must account for every baseline ordinal.
allocation = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "allocation")
def allocation_control(summary):
    ns = dict(run=lambda *a, **kw: SimpleNamespace(stdout=summary), finished=lambda *a: None,
              fail=fail, log=lambda s: None, re=re, PKG=Path("odin/document_host"), COLL="",
              MODES=(("none", ()),), ONE="", TRACK="", FAIL_BAD="", OUT=raven_home.output_dir(), PASSED=[],
              SUITES={"none": None}, run_test=lambda *a, **kw: SimpleNamespace(stdout=summary))
    exec(compile(ast.Module(body=[allocation], type_ignores=[]), "check.py", "exec"), ns)
    ns["allocation"]()
    assert ns["PASSED"] == ["allocation"]

clean = "document_host allocation: baseline=26 reached=26 surfaced=26 oom=26 leaks=0 bad_frees=0"
allocation_control(clean)
for bad in (clean.replace("reached=26", "reached=25"),
            clean.replace("surfaced=26", "surfaced=1"),
            clean.replace("oom=26", "oom=25"),
            clean.replace("leaks=0", "leaks=1"),
            clean.replace("bad_frees=0", "bad_frees=1"),
            clean.replace("baseline=26", "baseline=8").replace("reached=26", "reached=8")
                 .replace("surfaced=26", "surfaced=8").replace("oom=26", "oom=8"),
            "document_host allocation: baseline=0 reached=0 surfaced=0 oom=0 leaks=0 bad_frees=0",
            "", clean + "\n" + clean,
            clean.replace("bad_frees=0", "bad_frees=01"),
            clean + "\n" + clean.replace("leaks=0", "leaks=1")):
    try:
        allocation_control(bad)
    except GateFailure as error:
        assert "sweep did not reach every ordinal or surface a failure" in str(error), error
    else:
        raise AssertionError(f"invalid allocation summary accepted: {bad}")
print("allocation completeness and duplicate-summary controls passed")

# Evidence emitted by the Odin runner uses ASCII decimal counters. Unicode
# digit lookalikes must not be accepted as an authentic allocation summary.
try:
    allocation_control(clean.replace("baseline=26", "baseline=٢٦"))
except GateFailure as error:
    assert "sweep did not reach every ordinal or surface a failure" in str(error), error
else:
    raise AssertionError("non-ASCII allocation counter accepted")
print("allocation counter encoding control passed")

# Exercise the actual timeout path with a real child: output must survive and the
# killed process must be counted before fail constructs the manifest.
import subprocess
import time
run_function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "run")
logs, commands = [], []
ns = {"subprocess": subprocess, "time": time, "Path": Path, "ROOT": Path.cwd(),
      "BASE_ENV": {}, "log": logs.append, "log_output": logs.append, "COMMANDS": commands, "fail": fail}
exec(compile(ast.Module(body=[run_function], type_ignores=[]), "check.py", "exec"), ns)
try:
    ns["run"](sys.executable, "-u", "-c", "import time; print('partial marker', flush=True); time.sleep(10)",
              timeout=0.5, label="timeout control")
except GateFailure as error:
    assert "timeout after 0.5s" in str(error), error
else:
    raise AssertionError("timed-out child accepted")
assert "partial marker" in "\n".join(logs), logs
assert sum("[end of command]" in line and "exit -1" in line for line in logs) == 1, logs
assert len(commands) == 1 and commands[0]["status"] == -1 and commands[0]["label"] == "timeout control", commands
print("timeout preserves partial output and counts the terminated child")

# The nonzero expectation used by negative controls must reject both a clean
# exit and a signal; only an ordinary nonzero exit can reach diagnostic checks.
for code, expect, accepted, fragment in (
    (0, 0, True, ""),
    (2, 2, True, ""),
    (0, None, False, "unexpected status 0"),
    (2, None, True, ""),
    (2, 0, False, "unexpected status 2"),
):
    logs.clear()
    commands.clear()
    try:
        ns["run"](sys.executable, "-c", f"raise SystemExit({code})", expect=expect, label="status control")
    except GateFailure as error:
        assert not accepted and fragment in str(error), error
    else:
        assert accepted, (code, expect)
    assert len(commands) == 1 and commands[0]["status"] == code, commands
    assert sum("[end of command]" in line for line in logs) == 1, logs

logs.clear()
commands.clear()
try:
    ns["run"](sys.executable, "-c", "import os, signal; os.kill(os.getpid(), signal.SIGTERM)",
              expect=None, label="signal control")
except GateFailure as error:
    assert "terminated by signal" in str(error), error
else:
    raise AssertionError("signal termination accepted as a negative control")
assert len(commands) == 1 and commands[0]["status"] < 0, commands
assert sum("[end of command]" in line for line in logs) == 1, logs
print("process exit and signal controls passed")

# Verify the independent oracle comparison itself, with one changed result per
# family. Each negative control must fail for the intended disagreement.
oracle_names = {"ref_checked", "ref_fit", "ref_stack", "ref_floor", "ref_window", "ref_stop", "cross_check"}
oracle_nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in oracle_names]
stop_cases = next(n.value for n in tree.body if isinstance(n, ast.Assign)
                  and any(isinstance(t, ast.Name) and t.id == "STOP_CASES" for t in n.targets))
oracle_ns = {"fail": fail, "STOP_CASES": ast.literal_eval(stop_cases)}
exec(compile(ast.Module(body=oracle_nodes, type_ignores=[]), "check.py", "exec"), oracle_ns)
compare = oracle_ns["cross_check"]
clean_vectors = ["checked 1 2 4 1 3", "fit 20 7 10 1 1 10 3",
                 "stack 1 2 2147483647 1 3", "floor 3 2", "count 1000 1 10000",
                 "window 1010 1025 1 2", "inter 995 995 1005 1005 1000 1000 1003 1003 1 1000 1000 1003 1003",
                 "stop 1 2"]
compare(clean_vectors)
for index, mutant in enumerate(("checked 1 2 4 1 4", "fit 20 7 10 1 1 10 4",
                                "stack 1 2 2147483647 1 4", "floor 3 3", "count 1000 1 10001",
                                "window 1010 1025 0 2", "inter 995 995 1005 1005 1000 1000 1003 1003 1 995 995 1003 1003",
                                "stop 1 1")):
    altered = clean_vectors.copy()
    altered[index] = mutant
    try:
        compare(altered)
    except GateFailure as error:
        assert "Lean vector disagrees with the Python reference" in str(error), error
        assert mutant in str(error), error
    else:
        raise AssertionError(f"corrupt vector accepted: {mutant}")
try:
    compare(["unknown 1 2"])
except GateFailure as error:
    assert "unknown vector family" in str(error), error
else:
    raise AssertionError("unknown vector family accepted")
print("independent vector comparison and per-family corruption controls passed")

for malformed in ("floor -1 0", "floor 18446744073709551616 6"):
    try:
        compare([malformed])
    except GateFailure as error:
        assert "outside u64" in str(error), error
    else:
        raise AssertionError(f"out-of-range vector accepted: {malformed}")
print("unsigned vector bounds controls passed")

# Arithmetic at the u64 boundary must reject an overflow even though Python's
# integers themselves do not overflow. Change only the expected result in each
# negative control so a rejection must come from the independent comparison.
# The mathematical reference accepts Nat. The Odin stack ABI takes
# signed operands, so assert both the arithmetic and the decoder limit.
u64_max = (1 << 64) - 1
assert oracle_ns["ref_stack"](u64_max, 1, u64_max) == (0, 0)
try:
    compare([f"stack {u64_max} 1 {u64_max} 0 0"])
except GateFailure as error:
    assert "outside i64" in str(error), error
else:
    raise AssertionError("out-of-range stack operand reached Odin")
u64_boundary = [f"checked {u64_max} 1 {u64_max} 0 0",
                f"stack {i64_max} 1 {i64_max} 0 0"]
compare(u64_boundary)
for vector in u64_boundary:
    mutant = vector[:-3] + "1 0"
    try:
        compare([mutant])
    except GateFailure as error:
        assert "Lean vector disagrees with the Python reference" in str(error), error
    else:
        raise AssertionError(f"overflow success accepted: {mutant}")
print("u64 arithmetic boundary controls passed")

compare(["fit 10 10 5 0 1 10 10"])
try:
    compare(["fit 10 10 5 2 1 10 10"])
except GateFailure as error:
    assert "invalid fit flag" in str(error), error
else:
    raise AssertionError("non-boolean fit flag accepted")
print("non-boolean fit flag rejected")

# Mutating the stack limit alone must change the expected result. This catches
# an oracle that ignores the limit carried in the vector.
try:
    compare(["stack 1 2 2 1 3"])
except GateFailure as error:
    assert "Lean vector disagrees with the Python reference" in str(error), error
else:
    raise AssertionError("stack vector accepted despite exceeding its supplied limit")
print("stack limit corruption rejected")

# Readback and smoke evidence are credited only as a complete set: both readback
# rows valid, settlement marker present, smoke markers ordered, counters settled.
native_render = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "native_render")
native_calls = []
def fake_native_run(*args, **kwargs):
    label = kwargs.get("label", "")
    native_calls.append(label)
    if label.startswith("native render"):
        return SimpleNamespace(stdout="document_host native_render: scale=1\nscale=2\n")
    if label.startswith("window smoke"):
        return SimpleNamespace(stdout="document_host window_smoke: ok frames=1 submitted=1 completed=1 "
                               "synthetic pointer, scroll, copy and edit rejection verified\n")
    return SimpleNamespace(stdout="")
native_ns = dict(DRAW_TRACES_CACHE=None, draw_traces=lambda: ("draw.txt", "draw replay ok"), run=fake_native_run, finished=lambda *a: None, fail=fail, log=lambda s: None,
                 native_test_count=lambda: 38, re=re, NATIVE=Path("odin/document_host/native"), COLL="", ONE="", TRACK="",
                 FAIL_BAD="", OUT=raven_home.output_dir(), MODES=(("none", ()),), PASSED=[])
exec(compile(ast.Module(body=[native_render], type_ignores=[]), "check.py", "exec"), native_ns)
try:
    native_ns["native_render"]()
except GateFailure as error:
    assert "missing tracked Metal readbacks" in str(error), error
else:
    raise AssertionError("fabricated native marker output was credited")
assert native_ns["PASSED"] == [] and native_calls == ["native render none"]
print("fabricated native markers rejected")
readbacks = """Memory tracking is enabled
Metal API Validation Enabled
draw replay ok
document_host native_render: scale=1 size=200x100 ink=2923 highlight=732/960
document_host native_render: scale=2 size=400x200 ink=9603 highlight=3212/3840
"""
smoke = """Metal API Validation Enabled
smoke: first frame committed and settled (5 rows)
smoke: native callbacks=8 direct_dispatches=9 synthetic_stimuli=5
smoke: synthetic pointer, scroll, copy and edit rejection verified (selected "こんに")
smoke: resized frame 400.0x240.0 settled with highlight [0, 3]; closing
document_host window_smoke: leaks=0 bad_frees=0
document_host window_smoke: ok frames=3 submitted=3 completed=3 resizes=2 real_events_ignored=0
"""
for pixels, window_log, expected in (
    (readbacks, smoke.replace("callbacks=8", "callbacks=0"), "missing or unordered"),
    (readbacks, smoke.replace("leaks=0", "leaks=1"), "missing or unordered"),
    (readbacks, smoke + "document_host window_smoke: leaks=2 bad_frees=0\n", "conflicting callback"),
    (readbacks.replace("draw replay ok", ""), smoke, "missing settlement replay"),
    (readbacks.replace("draw replay ok", "draw replay ok\ndraw replay ok"), smoke, "missing settlement replay"),
    (readbacks.replace("732/960", "0/960"), smoke, "invalid readback"),
    (readbacks.replace("732/960", "961/960"), smoke, "invalid readback"),
    (readbacks.replace("ink=2923", "ink=0"), smoke, "invalid readback"),
    (readbacks.replace("400x200", "200x100"), smoke, "invalid readback"),
    (readbacks.replace("scale=2 size=400x200 ink=9603 highlight=3212/3840",
                       "scale=1 size=200x100 ink=2923 highlight=732/960"), smoke, "invalid readback"),
    (readbacks, smoke.replace("こんに", "こん"), "unordered native evidence"),
    (readbacks, smoke.replace("settled with highlight [0, 3]; closing\n", ""), "unordered native evidence"),
    (readbacks, smoke.replace("resizes=2", "resizes=1"), "incomplete settlement"),
    (readbacks, smoke.replace("completed=3", "completed=2"), "incomplete settlement"),
    (readbacks, smoke.replace("submitted=3", "submitted=1"), "incomplete settlement"),
):
    def synthetic_run(*args, label, **kwargs):
        return SimpleNamespace(stdout=pixels if label.startswith("native render") else window_log)
    native_ns["run"] = synthetic_run
    try:
        native_ns["native_render"]()
    except GateFailure as error:
        assert expected in str(error), error
    else:
        raise AssertionError("partial evidence credited as full Host acceptance")
    assert native_ns["PASSED"] == []
# The complete evidence set is credited exactly once as native_render.
def synthetic_run(*args, label, **kwargs):
    return SimpleNamespace(stdout=readbacks if label.startswith("native render") else smoke)
native_ns["run"] = synthetic_run
native_ns["native_render"]()
assert native_ns["PASSED"] == ["native_render"], native_ns["PASSED"]
print("native readback, input, resize and settlement controls passed")


# A replay that prints a mismatch but exits successfully did not reject the
# corrupted input. Both the exit status and the specific mismatch are needed.
replay_controls = [n for n in tree.body if isinstance(n, ast.FunctionDef) and
                   n.name in ("replay_field_mismatch", "replay_rejected")]
replay_ns = {"re": re}
exec(compile(ast.Module(body=replay_controls, type_ignores=[]), "check.py", "exec"), replay_ns)
diagnostic = "trace.itf.json: STATE_MISMATCH step=1 field=count expected 10 actual 11\n"
assert replay_ns["replay_rejected"](SimpleNamespace(returncode=1, stdout=diagnostic), "count")
assert not replay_ns["replay_rejected"](SimpleNamespace(returncode=0, stdout=diagnostic), "count")
assert not replay_ns["replay_rejected"](SimpleNamespace(returncode=1, stdout=diagnostic), "motion")
print("replay rejection requires a failing exit and the predicted mismatch")

# An early failure must retain the outstanding requirements, completed command
# count, and absolute transcript path; it must never produce a complete report.
import json
import tempfile
fail_function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "fail")
manifest_log = []
fail_case = tempfile.TemporaryDirectory()
fail_root = Path(fail_case.name)
fail_evidence = fail_root / "evidence"
fail_evidence.mkdir()
fail_scratch = fail_root / "scratch"
fail_scratch.mkdir()
(fail_scratch / "fixture").write_text("retained")
fail_ns = {"log": manifest_log.append, "json": json,
           "PASSED": ["lean"], "PENDING": ["native integration"], "SKIPPED": ["mutations"],
           "LOG": fail_evidence / "commands.log", "EVIDENCE": fail_evidence,
           "COMMANDS": [{"status": 0}, {"status": 1}], "RUN_DIR": fail_scratch}
exec(compile(ast.Module(body=[fail_function], type_ignores=[]), "check.py", "exec"), fail_ns)
try:
    fail_ns["fail"]("deliberate dependency failure")
except SystemExit as error:
    assert error.code == 1
else:
    raise AssertionError("failed gate returned normally")
assert manifest_log == ["GATE FAILED: deliberate dependency failure"]
manifest = json.loads((fail_evidence / "verdict.json").read_text())
assert manifest == {"status": "incomplete", "passed": ["lean"],
                    "pending": ["native integration"], "skipped": ["mutations"],
                    "log": str(fail_ns["LOG"]), "commands": 2}, manifest
assert fail_ns["LOG"].is_absolute()
assert (fail_scratch / "fixture").read_text() == "retained"
print("failure manifest preserves pending work, command count, and absolute log")

# A successful sequence of mocked groups cannot override outstanding reviewed
# requirements; the top-level manifest and process status must agree.
main_function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "main")
replay_edits = {t.id: ast.literal_eval(n.value) for n in tree.body if isinstance(n, ast.Assign)
                for t in n.targets if isinstance(t, ast.Name)
                and t.id in {"REPLAY_MUTANTS", "PUB_MUTANTS", "INT_MUTANTS"}}


def main_control(pending, enabled=True):
    messages, invoked = [], []
    case = tempfile.TemporaryDirectory()
    case_root = Path(case.name)
    evidence = case_root / "evidence"
    evidence.mkdir()
    scratch = case_root / "scratch"
    scratch.mkdir()
    (scratch / "fixture").write_text("retained")
    def group(name, result=None):
        def invoke(*args):
            invoked.append(name)
            return result
        return invoke
    def wanted(task, anchors, *, report):
        assert report == messages.append
        assert task == "verify:document-host"
        assert len(anchors) == 24
        return enabled

    state = {"preflight": group("preflight"), "lean_and_vectors": group("lean", "vectors"),
             "odin_tests": group("odin"), "example": group("example"), "deps": group("deps"),
             "mutations_native": group("native mutations"),
             "quint_traces": group("quint", ("focused", "random")), "replay": group("replay"),
             "publication_traces": group("publication traces", ("pub-focused", "pub-random")),
             "publication_replay": group("publication replay"),
             "interaction_replay": group("interaction replay"),
             "OUT": raven_home.output_dir(), "PKG": Path("odin/document_host"), "SKIPPED": [],
             "fault_controls": SimpleNamespace(wanted=wanted), **edits, **replay_edits,
             "mutations_model": lambda _, __, name, flags: invoked.append(name + " mutations"),
             "mutations_native_overlay": group("overlay mutations"),
             "mutations_replay": group("replay mutations"), "allocation": group("allocation"),
             "native_render": group("native"), "PASSED": [], "PENDING": pending,
             "LOG": evidence / "commands.log", "EVIDENCE": evidence, "COMMANDS": [1, 2],
             "log": messages.append, "json": json, "RUN_DIR": scratch, "sys": sys}
    exec(compile(ast.Module(body=[main_function], type_ignores=[]), "check.py", "exec"), state)
    try:
        state["main"]()
    except SystemExit as error:
        code = error.code
    else:
        raise AssertionError("main did not exit")
    expected = ["preflight", "lean", "odin", "example", "deps", "native mutations",
                       "quint", "replay", "publication traces", "publication replay",
                            "interaction replay", "replay mutations", "publication mutations",
                            "interaction mutations", "overlay mutations", "allocation", "native"]
    if not enabled:
        expected = [name for name in expected if not name.endswith(" mutations")]
    assert invoked == expected, invoked
    result = json.loads((evidence / "verdict.json").read_text())
    assert result["passed"] == (["mutations"] if enabled else [])
    assert result["skipped"] == ([] if enabled else ["mutations"])
    assert result["commands"] == 2 and result["log"] == str(evidence / "commands.log")
    assert (scratch / "fixture").read_text() == "retained"
    return code, result

code, result = main_control(["publication missing"])
assert code == 1 and result["status"] == "incomplete" and result["pending"] == ["publication missing"], result
assert result["commands"] == 2 and Path(result["log"]).is_absolute(), result
code, result = main_control([])
assert code == 0 and result["status"] == "complete" and result["pending"] == [], result
code, result = main_control([], enabled=False)
assert code == 0 and result["status"] == "complete", result
print("top-level pending requirements and control modes agree with the manifest")

# Each family must reject both missing and extra fields before comparison.
for vector in ("checked 1 2 4 1 3", "fit 1 1 1 1 1 1 1",
               "stack 1 2 2147483647 1 3", "floor 0 0", "count 1 0 10",
               "admission 0 6 0 1"):
    for malformed in (vector + " 999", vector.rsplit(" ", 1)[0]):
        try:
            compare([malformed])
        except GateFailure as error:
            assert "malformed vector" in str(error), error
        else:
            raise AssertionError(f"malformed vector accepted: {malformed}")
print("vector arity controls passed")

# Values are integer tokens; a valid record with one token changed must not
# escape as an exception or be treated as a passing reference comparison.
for malformed in ("checked 1 2 4 1 3.0", "fit 1 1 1 1 1 NaN 1",
                  "stack 1 2 2147483647 1 +", "floor zero 0",
                  "floor +1 1", "floor 1_0 6", "floor ١ 1",
                  "admission 0 6 0 1.0", "admission 0 ٦ 0 1"):
    try:
        compare([malformed])
    except GateFailure as error:
        assert "malformed vector" in str(error), error
    else:
        raise AssertionError(f"non-integer vector accepted: {malformed}")
print("non-integer vector controls passed")

# Exhaust the small domain independently of the generated Lean vectors. This
# checks exact-fit, zero dimensions, clamping, and stack limits even if a vector
# generator accidentally stops emitting some boundary cases.
for start in range(7):
    for length in range(7):
        for limit in range(7):
            valid = start + length <= limit
            assert oracle_ns['ref_checked'](start, length, limit) == (int(valid), start + length if valid else 0)
            valid_stack = length > 0 and start + length <= limit
            assert oracle_ns['ref_stack'](start, length, limit) == (int(valid_stack), start + length if valid_stack else 0)
for width in range(6):
    for height in range(6):
        for available in range(6):
            for fit in (0, 1):
                result = oracle_ns['ref_fit'](width, height, available, fit)
                if min(width, height, available) == 0:
                    assert result == (0, 0, 0)
                else:
                    expected_width = min(width, available) if fit else width
                    expected_height = max(1, height * expected_width // width)
                    assert result == (1, expected_width, expected_height)
print('exhaustive small-domain arithmetic reference controls passed')

# Check every UTF-16 boundary and surrogate interior for the fixed oracle
# sample, plus requests past its end. The expected positions are enumerated
# independently so a change from floor to ceiling cannot pass unnoticed.
for request, expected in enumerate((0, 1, 2, 2, 3, 4, 5, 5, 6, 6)):
    assert oracle_ns['ref_floor'](request) == expected, (request, expected)
    compare([f'floor {request} {expected}'])
assert oracle_ns['ref_floor']((1 << 64) - 1) == 6
compare(['floor 18446744073709551615 6'])
for mutant in ('floor 3 3', 'floor 7 6', 'floor 18446744073709551615 5'):
    try:
        compare([mutant])
    except GateFailure as error:
        assert 'Lean vector disagrees with the Python reference' in str(error), error
    else:
        raise AssertionError(f'incorrect UTF-16 floor accepted: {mutant}')
print('UTF-16 floor boundary and surrogate-interior controls passed')

# Check that every small-domain stack record reaches the independent comparison,
# including zero-length and exact-limit cases. Change only the result flag so
# the negative control cannot pass through a parser error.
for start in range(4):
    for length in range(4):
        for limit in range(4):
            valid = length > 0 and start + length <= limit
            value = start + length if valid else 0
            prefix = f'stack {start} {length} {limit}'
            compare([f'{prefix} {int(valid)} {value}'])
            mutant = f'{prefix} {int(not valid)} {value}'
            try:
                compare([mutant])
            except GateFailure as error:
                assert 'Lean vector disagrees with the Python reference' in str(error), error
            else:
                raise AssertionError(f'corrupt stack result accepted: {mutant}')
print('small-domain stack comparison and result-flag mutations passed')

# Count-vector boundaries: initial zero is a line-start command, while
# subsequent zero digits and saturation must be checked independently.
for vector in ("count 0 1 1", "count 1 0 10", "count 999 9 9999",
               "count 1000 0 10000", "count 10000 9 10000"):
    compare([vector])
for vector in ("count 0 0 0", "count 10001 1 10000", "count 1 10 20"):
    try:
        compare([vector])
    except GateFailure as error:
        assert "invalid count vector" in str(error), error
    else:
        raise AssertionError(f"invalid count vector accepted: {vector}")
for summary in ("document_host vectors: compared checked=2 fit=1 stack=1 floor=1",
                "document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=2",
                "document_host vectors: compared checked=2 fit=1 stack=1 floor=1\ndocument_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1\ndocument_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1"):
    try:
        exercise(summary)
    except GateFailure as error:
        assert "vector counts do not match oracle" in str(error), error
    else:
        raise AssertionError(f"invalid count summary accepted: {summary}")
print("count boundary, corruption and summary controls passed")

for family in ("window", "inter", "stop"):
    summary = ("document_host vectors: compared checked=2 fit=1 stack=1 floor=1\n"
               "document_host vectors: compared count=1 admission=1 window=1 inter=1 stop=1")
    try:
        exercise(summary.replace(f"{family}=1", f"{family}=0"))
    except GateFailure as error:
        assert "vector counts do not match oracle" in str(error), error
    else:
        raise AssertionError(f"missing {family} coverage accepted")

link_check = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "check_example_links")
scope = {"fail": fail}
exec(compile(ast.Module(body=[link_check], type_ignores=[]), "check.py", "exec"), scope)
links = ["example:", "/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)",
         "/usr/lib/libobjc.A.dylib", "/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit"]
scope["check_example_links"](links)
for bad in ("@rpath/unexpected.dylib", "/usr/lib/libSystem.B.dylib extra",
            "/System/Library/Frameworks/AppKit.framework/Versions/C/Unexpected"):
    try:
        scope["check_example_links"](links + [bad])
    except GateFailure as error:
        assert "allowlist" in str(error)
    else:
        raise AssertionError(f"unexpected dependency accepted: {bad}")

# odin/silent_policy is a value-only native dependency: allowed and required in
# the native and example closures, forbidden in the headless package and replay.
deps_fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "deps")
deps_sets = {n.targets[0].id: n.value for n in ast.walk(deps_fn)
             if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name)}


def deps_set(node):
    """The value of a set literal, of a name of one, or of a union of both."""
    if isinstance(node, ast.Name):
        return deps_set(deps_sets[node.id])
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.BitOr):
        return deps_set(node.left) | deps_set(node.right)
    return ast.literal_eval(node)


native_extra = deps_set(deps_sets["native_extra"])
assert "odin/silent_policy" in native_extra
for label, flag in (("deps package", "--forbid"), ("deps replay", "--forbid"),
                    ("deps native", "--require"), ("deps example", "--require")):
    call = next(c for c in ast.walk(deps_fn) if isinstance(c, ast.Call)
                and any(k.arg == "label" and getattr(k.value, "value", None) == label for k in c.keywords))
    args = [getattr(a, "value", None) for a in call.args]
    assert any(args[i] == flag and args[i + 1] == "odin/silent_policy" for i in range(len(args) - 1)), (label, flag)
print("silent_policy closure boundary controls passed")
