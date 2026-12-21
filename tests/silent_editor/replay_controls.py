"""Replay controls: the named Quint traces must replay cleanly through the production
decisions, and a tampered trace must be rejected at exactly the tampered step.

    python -B replay_controls.py REPLAY_EXE TRACE_DIR

A reached delivery decision (fx 1 at a `deliver` step) is flipped to a refusal in a
valid trace, and a reached retry wake (fx 2) is flipped to none. Each tampered trace
must fail with STATE_MISMATCH at that step and field, and the restored trace must pass.
"""
import json
import subprocess
import sys
from pathlib import Path

REQUIRED = {
    name + "Test.itf.json" for name in (
        "delivery", "duplicate", "nested", "wrongWindow", "stopInCallback",
        "failureDuringService", "quiesce", "retryProgress", "retryGpuFailure",
        "retryStop", "denials",
    )
}


def run(exe, path):
    result = subprocess.run([str(exe), str(path)], text=True, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=60, stdin=subprocess.DEVNULL)
    return result.returncode, result.stdout.splitlines()


def check(exe, path, status, lines):
    code, output = run(exe, path)
    if code != status or any(output.count(line) != 1 for line in lines):
        raise RuntimeError(f"{path.name} exit {code}, expected {status} and {lines!r}\n" + "\n".join(output))


def big(n):
    return {"#bigint": str(n)}


def main(exe, traces):
    names = {t.name for t in traces.glob("*Test.itf.json") if t.is_file()}
    missing = REQUIRED - names
    if missing:
        raise ValueError(f"Missing silent-editor traces {sorted(missing)}")
    clean = ["Replayed 1 traces (silent-editor) leaks=0 bad_frees=0"]
    controls = (
        # case, op, field, original, tampered, expected mismatch text
        ("delivery", "deliver", "fx", big(1), big(3), "expected 3 actual 1"),
        ("delivery", "deliver", "deliveries", big(1), big(2), "expected 2 actual 1"),
        ("retryProgress", "settle", "fx", big(2), big(0), "expected 0 actual 2"),
        ("quiesce", "deliver", "den", big(1), big(0), "expected 0 actual 1"),
    )
    for case, action, field, old, new, mismatch in controls:
        trace = traces / (case + "Test.itf.json")
        pristine = trace.read_bytes()
        check(exe, trace, 0, clean)
        data = json.loads(pristine)
        step = next((i for i, s in enumerate(data["states"])
                     if i > 0 and s["op"] == action and s[field] == old), None)
        if step is None:
            raise ValueError(f"no reached {action} step with {field}={old} in {case}")
        data["states"][step][field] = new
        probe = traces / (case + "-" + field + "-control.itf.json")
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
