"""Focused control for the vector-summary gate; run from the checkout root."""
import ast
from pathlib import Path
import re
from types import SimpleNamespace

source = Path("odin/document_host/check.py").read_text()
tree = ast.parse(source)
function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "odin_tests")


class GateFailure(Exception):
    pass


def fail(message):
    raise GateFailure(message)


class Vectors:
    def read_text(self):
        return "checked one\nchecked two\nfit one\nstack one\nfloor one\n"


def exercise(summary):
    ns = dict(test_names=lambda: ["case"], run=lambda *a, **kw: SimpleNamespace(stdout=summary),
              finished=lambda *a: None, fail=fail, re=re, PKG=Path("odin/document_host"),
              COLL="", MODES=(("none", ()),), ONE="", TRACK="", FAIL_BAD="",
              OUT=Path("/private/tmp"), PASSED=[], log=lambda s: None)
    exec(compile(ast.Module(body=[function], type_ignores=[]), "check.py", "exec"), ns)
    ns["odin_tests"](Vectors())


exercise("document_host vectors: compared checked=2 fit=1 stack=1 floor=1")
print("clean summary accepted")
try:
    exercise("document_host vectors: compared checked=1 fit=1 stack=1 floor=1")
except GateFailure as error:
    assert "vector counts do not match oracle" in str(error), error
    print("single changed count rejected:", error)
else:
    raise AssertionError("incorrect count accepted")

try:
    exercise("document_host vectors: compared checked=2 fit=1 stack=1 floor=1\n"
             "document_host vectors: compared checked=1 fit=1 stack=1 floor=1")
except GateFailure as error:
    assert "vector counts do not match oracle" in str(error), error
    print("conflicting vector summaries rejected:", error)
else:
    raise AssertionError("conflicting vector summaries accepted")

# Even identical duplicates must not conceal repeated or mixed test output.
try:
    exercise("document_host vectors: compared checked=2 fit=1 stack=1 floor=1\n"
             "document_host vectors: compared checked=2 fit=1 stack=1 floor=1")
except GateFailure as error:
    assert "vector counts do not match oracle" in str(error), error
    print("duplicate matching vector summaries rejected:", error)
else:
    raise AssertionError("duplicate matching vector summaries accepted")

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

finished = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "finished")
ns = {"re": re, "fail": fail}
exec(compile(ast.Module(body=[finished], type_ignores=[]), "check.py", "exec"), ns)
check_finished = ns["finished"]
check_finished("Finished 1 test. All tests were successful.", "control", 1)
for output, expected in (
    ("Finished 1 test.", "failures reported"),
    ("Finished 1 test.\nUnrelated diagnostic: All tests were successful.", "failures reported"),
    ("Finished 1 test. 1 test failed. All tests were successful.", "failures reported"),
    ("Finished 1 test. All tests were successful. 1 test skipped.", "skipped tests reported"),
    ("Finished 1 test. All tests were successful.\n2 tests failed", "failures reported"),
    ("Finished 1 test. All tests were successful.\nFAIL: native probe", "failures reported"),
    ("Finished 1 test. All tests were successful.\n  Failed: allocation probe", "failures reported"),
    ("Finished 1 test. All tests were successful.\nSKIPPED: native probe", "skipped tests reported"),
    ("Finished 0 tests. All tests were successful.", "ran 0 tests, expected 1"),
    ("Finished 1 test. All tests were successful. Finished 2 tests.", "ran 0 tests, expected 1"),
):
    try:
        check_finished(output, "control", 1)
    except GateFailure as error:
        assert expected in str(error), error
    else:
        raise AssertionError(f"invalid test summary accepted: {output}")
print("test completion and failure controls passed")

# A passing allocation summary must account for every baseline ordinal.
allocation = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "allocation")
def allocation_control(summary):
    ns = dict(run=lambda *a, **kw: SimpleNamespace(stdout=summary), finished=lambda *a: None,
              fail=fail, log=lambda s: None, re=re, PKG=Path("odin/document_host"), COLL="",
              MODES=(("none", ()),), ONE="", TRACK="", FAIL_BAD="", OUT=Path("/private/tmp"), PASSED=[])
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

# Exercise the actual timeout path with a real child: output must survive and the
# killed process must be counted before fail constructs the manifest.
import subprocess
import sys
import time
run_function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "run")
logs, commands = [], []
ns = {"subprocess": subprocess, "time": time, "Path": Path, "ROOT": Path.cwd(),
      "BASE_ENV": {}, "log": logs.append, "COMMANDS": commands, "fail": fail}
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
oracle_names = {"ref_checked", "ref_fit", "ref_stack", "ref_floor", "cross_check"}
oracle_nodes = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in oracle_names]
oracle_ns = {"fail": fail}
exec(compile(ast.Module(body=oracle_nodes, type_ignores=[]), "check.py", "exec"), oracle_ns)
compare = oracle_ns["cross_check"]
clean_vectors = ["checked 1 2 4 1 3", "fit 20 7 10 1 1 10 3",
                 "stack 1 2 2147483647 1 3", "floor 3 2"]
compare(clean_vectors)
for index, mutant in enumerate(("checked 1 2 4 1 4", "fit 20 7 10 1 1 10 4",
                                "stack 1 2 2147483647 1 4", "floor 3 3")):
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
u64_boundary = ["checked 18446744073709551615 1 18446744073709551615 0 0",
                "stack 18446744073709551615 1 18446744073709551615 0 0"]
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

# Document a known native-gate false positive without requiring a GPU: fabricated
# marker lines alone are accepted, despite no readback, window or input activity.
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
native_ns = dict(run=fake_native_run, finished=lambda *a: None, fail=fail, log=lambda s: None,
                 re=re, NATIVE=Path("odin/document_host/native"), COLL="", ONE="", TRACK="",
                 FAIL_BAD="", OUT=Path("/private/tmp"), MODES=(("none", ()),), PASSED=[])
exec(compile(ast.Module(body=[native_render], type_ignores=[]), "check.py", "exec"), native_ns)
try:
    native_ns["native_render"]()
except GateFailure as error:
    assert "reviewed Host-derived geometry" in str(error), error
else:
    raise AssertionError("fabricated native marker output was credited")
assert native_ns["PASSED"] == [] and native_calls == []
print("fabricated native markers rejected while reviewed probes are missing")

# An early failure must retain the outstanding requirements, completed command
# count, and absolute transcript path; it must never produce a complete report.
import json
fail_function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "fail")
manifest_log = []
removed = []
fail_ns = {"log": manifest_log.append, "json": json,
           "PASSED": ["lean"], "PENDING": ["native integration"],
           "LOG": Path.cwd() / ".raven/control/commands.log",
           "COMMANDS": [{"status": 0}, {"status": 1}],
           "RUN_DIR": Path("/private/tmp/control-run"),
           "shutil": SimpleNamespace(rmtree=lambda path, ignore_errors: removed.append(path))}
exec(compile(ast.Module(body=[fail_function], type_ignores=[]), "check.py", "exec"), fail_ns)
try:
    fail_ns["fail"]("deliberate dependency failure")
except SystemExit as error:
    assert error.code == 1
else:
    raise AssertionError("failed gate returned normally")
manifest = json.loads(manifest_log[-1])
assert manifest == {"status": "incomplete", "passed": ["lean"],
                    "pending": ["native integration"], "skipped": [],
                    "log": str(fail_ns["LOG"]), "commands": 2}, manifest
assert fail_ns["LOG"].is_absolute() and removed == [fail_ns["RUN_DIR"]]
print("failure manifest preserves pending work, command count, and absolute log")

# A successful sequence of mocked groups cannot override outstanding reviewed
# requirements; the top-level manifest and process status must agree.
main_function = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "main")
def main_control(pending):
    messages, invoked = [], []
    def group(name, result=None):
        def invoke(*args):
            invoked.append(name)
            return result
        return invoke
    state = {"preflight": group("preflight"), "lean_and_vectors": group("lean", "vectors"),
             "odin_tests": group("odin"), "example": group("example"), "deps": group("deps"),
             "mutations_native": group("native mutations"),
             "quint_traces": group("quint", ("focused", "random")), "replay": group("replay"),
             "mutations_replay": group("replay mutations"), "allocation": group("allocation"),
             "native_render": group("native"), "PASSED": [], "PENDING": pending,
             "LOG": Path.cwd() / ".raven/control/commands.log", "COMMANDS": [1, 2],
             "log": messages.append, "json": json, "RUN_DIR": Path("/private/tmp/control-run"),
             "shutil": SimpleNamespace(rmtree=lambda *args, **kwargs: None), "sys": sys}
    exec(compile(ast.Module(body=[main_function], type_ignores=[]), "check.py", "exec"), state)
    try:
        state["main"]()
    except SystemExit as error:
        code = error.code
    else:
        raise AssertionError("main did not exit")
    assert invoked[-1] == "native", invoked
    return code, json.loads(messages[-1])

code, result = main_control(["publication missing"])
assert code == 1 and result["status"] == "incomplete" and result["pending"] == ["publication missing"], result
assert result["commands"] == 2 and Path(result["log"]).is_absolute(), result
code, result = main_control([])
assert code == 0 and result["status"] == "complete" and result["pending"] == [], result
print("top-level pending requirements control exit status and manifest")

# Each family must reject both missing and extra fields before comparison.
for vector in ("checked 1 2 4 1 3", "fit 1 1 1 1 1 1 1",
               "stack 1 2 2147483647 1 3", "floor 0 0"):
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
                  "floor +1 1", "floor 1_0 6", "floor ١ 1"):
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
