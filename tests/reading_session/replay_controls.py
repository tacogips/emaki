"""Check the two minimized frame-order regressions against the Odin driver."""
import json
from pathlib import Path
import subprocess
import sys


REQUIRED = {
    name + "Test.itf.json" for name in (
        "abandonWake", "happyPath", "emptyPlan", "staleEpoch", "abandonReuse",
        "reversedRetire", "newestFirst", "failedOlderSlot", "duplicateRetire",
        "handlerReject", "nativeClose", "timeout", "focusLoss", "pressureFail", "noopKey",
    )
}


def check(exe, path, expected_status, lines):
    result = subprocess.run([exe, path], text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=60)
    output = result.stdout.splitlines()
    if result.returncode != expected_status or any(output.count(line) != 1 for line in lines):
        raise RuntimeError(f"{path.name} exit {result.returncode}, expected {expected_status} "
                           f"and {lines!r}\n{result.stdout}")


def main(exe, traces):
    missing = REQUIRED - {t.name for t in traces.glob("*Test.itf.json") if t.is_file()}
    if missing:
        raise ValueError(f"Missing reading traces {sorted(missing)}")
    clean = ["Replayed 1 traces (reading-session) leaks=0 bad_frees=0"]
    for case, step, action, field, old, new, mismatch in (
        ("abandonWake", 5, "demand", "x.deferred", False, True, "expected true actual false"),
        ("newestFirst", 8, "tick", "x.w.credits", {"#bigint": "0"}, {"#bigint": "1"}, "expected 1 actual 0"),
    ):
        trace = traces / (case + "Test.itf.json")
        pristine = trace.read_bytes()
        check(exe, trace, 0, clean)
        data = json.loads(pristine)
        state = data["states"][step]
        target = state
        *parents, key = field.split(".")
        for parent in parents:
            target = target[parent]
        if state["op"] != action or target[key] != old or type(target[key]) is not type(old):
            raise ValueError(f"Unexpected {case} state at step {step}")
        target[key] = new
        probe = traces / (case + "-control.itf.json")
        probe.write_text(json.dumps(data))
        check(exe, probe, 1, [
            f"{probe} step {step} action {action} kind STATE_MISMATCH",
            f"  field {field}: {mismatch}",
        ])
        probe.write_bytes(pristine)
        check(exe, probe, 0, clean)
        print(f"{case} step {step} {field} rejected and restored")


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
