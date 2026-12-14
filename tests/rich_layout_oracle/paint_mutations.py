"""Test the renderer's replay comparisons independently of the safety predicate."""
from copy import deepcopy
import json
from pathlib import Path
from subprocess import run
import sys

root = Path(sys.argv[1])
trace = json.loads((root / "lifecycle_run.itf.json").read_text())
steps = trace["states"]

def mutations():
    i = next(i for i, s in enumerate(steps) if s["op"] == "prepare")
    yield i, ("led", "frames", 0, "panels", 0, "pages", 0), {"#bigint": "1"}
    yield i, ("led", "frames", 0, "panels", 0, "phase"), "encoded"
    yield i, ("led", "pins", 0), {"#bigint": "0"}
    yield i, ("pre", "resident", 0), False
    yield i, ("r_panel",), {"#bigint": "1"}
    i = next(i for i, s in enumerate(steps) if s["op"] == "submit")
    yield i, ("led", "submitted"), {"#bigint": "0"}
    yield i, ("led", "frames", 0, "gen"), {"#bigint": "2"}
    i = next(i for i, s in enumerate(steps) if s["op"] == "evict")
    yield i, ("r_err",), "none"
    i = next(i for i, s in enumerate(steps) if s["op"] == "destroy")
    yield i, ("led", "alive"), True

for index, path, bad in mutations():
    mutant = deepcopy(trace)
    entry = mutant["states"][index]
    for key in path[:-1]:
        entry = entry[key]
    assert entry[path[-1]] != bad
    entry[path[-1]] = bad
    out = root / "mutant.itf.json"
    out.write_text(json.dumps(mutant))
    result = run([root / "replay", out], capture_output=True, text=True, timeout=15)
    msg = result.stdout + result.stderr
    assert result.returncode == 1 and f"step {index} action {steps[index]['op']} kind STATE_MISMATCH" in msg, (path, msg)
print("Rejected all nine altered paint states at the expected transition")
