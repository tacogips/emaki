"""Synthetic controls for the Stream pane mutation verdict. Nothing is compiled.

Each mutant is fed outputs shaped like the Odin runner's. Only the failure of
its own assertions in its own test may count as a rejection.

Usage: controls.py SCRATCH_DIR, or controls.run(check, SCRATCH_DIR).
"""
import contextlib
import io
from pathlib import Path
import sys
from types import SimpleNamespace

# What each real mutant was observed to print: mutant -> (source, procedure, messages).
OBSERVED = {
    "origin": ("embedded_test.odin", "embedded_panes_follow_body_origin",
               ["expected input.y to be 150.5, got 100.5", "got 106.5 want 156.5",
                "got 100 want 150", "got 100.5 want 150.5"]),
    "follow": ("embedded_test.odin", "embedded_follow_and_anchor",
               ["got 0 want 559.03125", "expected changed && hit && !r.a.follow to be true",
                "got 0 want 509.03125", "got 575.51953125 want 592.0078125"]),
    "late-append": ("stream_pane_test.odin", "stream_api_admission",
                    ["expected serr to be Stale, got None", "expected aerr to be Stale, got None",
                     "expected ferr to be Stale, got None"]),
    "service-demand": ("stream_pane_test.odin", "stream_service_arming",
                       ["expected probe.calls to be 3, got 6", "expected !stream_demand(&ws) to be true"]),
    "document-inset": ("lasso_document_test.odin", "document_lasso_case",
                       ["expected first to be Point{x = 2, y = 46}, got Point{x = 12, y = 46}"]),
    "document-copy": ("lasso_document_test.odin", "document_lasso_copy_and_reload",
                      ["expected board.writes to be 1, got 0",
                       "expected board.value to be Second paragraph., got ",
                       "expected board.writes to be 2, got 1", "expected board.writes to be 3, got 1",
                       "expected board.value to be Second revision., got Second paragraph."]),
}
START = "[INFO ] --- [2026-01-01 00:00:00] Starting test runner inline, one test at a time on the main thread.\n"


def error(source, procedure, message, line=7):
    return f"[ERROR] --- [2026-01-01 00:00:00] [{source}:{line}:{procedure}()] {message}\n"


def failed(test, lines, extra=""):
    return (1, START + "".join(lines) + extra +
            f"\nFinished 1 test in 2ms. The test failed.\n - {test} \tfailure\n")


PASSED = (0, START + "\nFinished 1 test in 2ms. The test was successful.\n")


def replies(name, test):
    source, procedure, messages = OBSERVED[name]
    intended = [error(source, procedure, m, 100 + i) for i, m in enumerate(messages)]
    setup = error(source, procedure, "expected ok to be true")
    leak = (error("runner.odin", "run_test_task", f"Memory failure in `{test}` with 1 leak and 0 bad frees.") +
            "        +++ leak         8B @ 0x1 [a.odin:1:a()]\n")
    bad_free = (error("runner.odin", "run_test_task", f"Memory failure in `{test}` with 0 leaks and 1 bad free.") +
                "        +++ bad free        @ 0x1 [a.odin:1:a()]\n")
    accept = failed(test, intended)
    reject = {
        "setup failure": failed(test, [setup]),
        "leak alone": failed(test, [leak]),
        "bad free alone": failed(test, [bad_free]),
        "assertion with a leak": failed(test, intended, leak),
        "assertion with a bad free": failed(test, intended, bad_free),
        "assertion with an unrelated failure": failed(test, intended + [setup]),
        "another procedure": failed(test, [error(source, "helper", m) for m in messages]),
        "another source": failed(test, [error("other.odin", procedure, m) for m in messages]),
        "another test": failed("main.other", intended),
        "build failure": (1, "a.odin(1:1) Error: Undeclared name: x\n"),
        "selector miss": (0, START + "\nFinished 0 tests in 1ms. All tests were successful.\n"),
        "survival": PASSED,
        "trap": (133, START + f"[FATAL] --- [t] [a.odin:1:()] Bounds check failed\n\nTest #0 {test} trapped.\n"),
    }
    dirty = {
        "failing baseline": failed(test, intended),
        "leaking baseline": (0, PASSED[1] + leak),
    }
    return accept, reject, dirty


def run(check, scratch):
    scratch = Path(scratch)
    real = check.subprocess, check.shutil, check.MUTATIONS
    wrong = []
    try:
        for index, mutation in enumerate(real[2]):
            name, file, old, new, package, test = mutation
            accept, reject, dirty = replies(name, test)
            cases = [("intended", PASSED, accept, True)]
            cases += [(label, PASSED, reply, False) for label, reply in reject.items()]
            cases += [(label, reply, accept, False) for label, reply in dirty.items()]
            for case, (label, baseline, mutant, expected) in enumerate(cases):
                out = scratch / f"control-{index}-{case}"
                source = out / "mutation-tree" / file

                def copytree(part, destination, source=source, **_):
                    source.parent.mkdir(parents=True, exist_ok=True)
                    source.write_text(old)

                builds = []

                def process(argv, source=source, baseline=baseline, mutant=mutant, builds=builds,
                            name=name, test=test, package=package, **_):
                    mutated = source.read_text() == new
                    code, text = mutant if mutated else baseline
                    if argv[:2] == ["odin", "build"]:
                        builds.append((argv[2], mutated))
                        if START not in text:
                            return SimpleNamespace(returncode=code, stdout=b"", stderr=text.encode())
                        return SimpleNamespace(returncode=0, stdout=b"", stderr=b"")
                    # A test is selected when the binary runs: the suite binary for
                    # the clean baseline, the compiled mutant otherwise.
                    binary = (f"mutant-{name}" if mutated else
                              f"{check.SUITES[package]}-{check.check_modes.modes()[0]}")
                    if Path(argv[0]).name != binary or argv[1:] != [f"-tests:{test}"]:
                        code, text = 2, f"unexpected command {argv}\n"
                        wrong.append(text)
                    return SimpleNamespace(returncode=code, stdout=b"", stderr=text.encode())

                check.MUTATIONS = [mutation]
                check.shutil = SimpleNamespace(copytree=copytree, ignore_patterns=real[1].ignore_patterns)
                check.subprocess = SimpleNamespace(run=process, DEVNULL=None)
                try:
                    with contextlib.redirect_stdout(io.StringIO()):
                        check.run_mutations(out, out / "suites")
                    accepted = True
                except AssertionError:
                    accepted = False
                # Never a clean compile: one build, of the mutant, at most.
                if builds not in ([(package, True)], []) or (accepted and not builds):
                    wrong.append(f"{name}: {label} compiled {builds}")
                if accepted != expected:
                    wrong.append(f"{name}: {label} {'accepted' if accepted else 'rejected'}")
                if source.read_text() != old:
                    wrong.append(f"{name}: {label} left the source mutated")
    finally:
        check.subprocess, check.shutil, check.MUTATIONS = real
    if wrong:
        raise AssertionError("mutation verdict controls:\n" + "\n".join(wrong))
    print("STREAM_PANE_VERDICT_CONTROLS_OK", len(real[2]), "mutants", flush=True)


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    sys.path.insert(0, "tests")
    import check as stream_check
    run(stream_check, sys.argv[1])
