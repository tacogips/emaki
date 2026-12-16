"""Require a passing replay on both sides of each precise counter or style mismatch."""
import json
from pathlib import Path
import subprocess
import sys


# name, last transition index, action, counter and value specified by the Quint runs
CASES = {
    "terminal": ("submitOnceTest", 7, "submit", "issued", 2),
    "native": ("duplicate_return_Test", 5, "start", "started", 1),
}


def verify(root, driver, case):
    name, step, action, field, value = case
    source = root / (name + ".itf.json")
    original = source.read_bytes()
    trace = json.loads(original)
    rows = trace["states"]
    if field in ("spans", "pre_spans"):
        want = [{"#bigint": str(x)} for x in (2, value, 1)]
        if len(rows) != (8 if name == "cancelTest" else 10) or rows[step][field] != want:
            raise ValueError(f"unexpected {name} trace or {field} at {step}")
        rows[step][field][2]["#bigint"] = "0"
        diff = f"field {field}: expected [2, {value}, 0] actual [2, {value}, 1]"
    else:
        if len(rows) != step + 1 or rows[-1][field] != {"#bigint": str(value)}:
            raise ValueError(f"unexpected {name} trace or final {field}")
        rows[-1][field]["#bigint"] = str(value + 1)
        diff = f"field {field}: expected {value + 1} actual {value}"
    prefix = name + "-" + field + "-" if field in ("spans", "pre_spans") else ""
    probe = root / (prefix + "counter-control.json")

    def run(data, stage):
        probe.write_bytes(data)
        result = subprocess.run([root / "replay", probe], stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=60)
        (root / (prefix + stage + ".log")).write_text(result.stdout)
        lines = [line.strip() for line in result.stdout.splitlines()]
        if stage == "tamper":
            header = f"{probe} step {step} action {action} kind STATE_MISMATCH"
            valid = (result.returncode == 1 and lines[:1] == [header]
                     and [s for s in lines if s.startswith("field ")] == [diff]
                     and sum(" kind " in s for s in lines) == 1)
        else:
            valid = result.returncode == 0 and lines == [
                f"Replayed 1 traces ({driver}) leaks=0 bad_frees=0"]
        if not valid or probe.read_bytes() != data or source.read_bytes() != original:
            raise ValueError(f"{stage} replay exit {result.returncode}: {result.stdout}")

    run(original, "pristine")
    run(json.dumps(trace).encode(), "tamper")
    run(original, "restored")
    print(f"{name} clean, exact {field} mismatch at {action} step {step}, restored")


if __name__ == "__main__":
    root, driver = Path(sys.argv[1]), sys.argv[2]
    verify(root, driver, CASES[driver])
    if driver == "terminal":
        for name, step, action, end in (("cancelTest", 6, "retire", 13),
                                        ("staleTest", 5, "complete", 3)):
            verify(root, driver, (name, step, action, "spans", end))
            verify(root, driver, (name, step+1, action, "pre_spans", end))
