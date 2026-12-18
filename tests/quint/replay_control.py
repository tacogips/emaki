"""Require a passing replay on both sides of one precise counter mismatch."""
import json
from pathlib import Path
import subprocess
import sys


# name, last transition index, action, field, original and mutated values specified by the Quint runs
CASES = {
    "terminal": ("submitOnceTest", 7, "submit", "issued", 2, 3),
    "native": ("duplicate_return_Test", 5, "start", "started", 1, 2),
    "chart": ("pin_run", 7, "latest", "st.off", 0, 1),
    "lifetime": ("success_run", 8, "reserve", "st.ret", 1, 0),
}


MODELS = {
    "terminal": "odin/terminal/terminal.qnt",
    "native": "odin/terminal/native_notes/native.qnt",
    "chart": "odin/chart_view/chart.qnt",
    "lifetime": "odin/chart_view/metal_notes/lifetime.qnt",
}


def verify(root, driver):
    name, step, action, field, value, changed = CASES[driver]
    source = root / (name + ".itf.json")
    original = source.read_bytes()
    trace = json.loads(original)
    rows = trace["states"]
    if len(rows) != step + 1:
        raise ValueError(f"unexpected length for {name}")
    target = rows[step]
    for key in field.split("."):
        target = target[key]
    if target != {"#bigint": str(value)}:
        raise ValueError(f"unexpected {name} trace or final {field}")
    target["#bigint"] = str(changed)
    probe = root / "counter-control.json"

    def run(data, stage):
        probe.write_bytes(data)
        result = subprocess.run([root / "replay", probe], stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=60)
        (root / (stage + ".log")).write_text(result.stdout)
        lines = [line.strip() for line in result.stdout.splitlines()]
        if stage == "tamper":
            header = f"{probe} step {step} action {action} kind STATE_MISMATCH"
            diff = f"field {field}: expected {changed} actual {value}"
            # Reject a second diagnostic (including allocator faults) even if
            # the expected counter mismatch was printed before the failure.
            valid = (
                result.returncode == 1 and len(lines) == 6
                and lines[0] == header
                and lines[1] == f"trace: source={MODELS[driver]} state_index={step}"
                and lines[2].startswith('action: Action{op = "' + action + '",')
                and lines[3] == "detail: implementation state differs from the model"
                and lines[4] == diff
                and lines[5] == f"replay: {root / 'replay'} {probe}"
            )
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
    verify(Path(sys.argv[1]), sys.argv[2])
