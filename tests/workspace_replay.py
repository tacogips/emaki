"""Check the baseline before requiring rejection of each altered trace."""
from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys

directory = Path(sys.argv[1]).resolve()
source = directory / "captureRepliesTest.itf.json"
model = json.loads(source.read_text())
runner = directory / "replay"
subprocess.run([runner, source], check=True, timeout=30)

# Change only the expected observation, keeping the operation stream intact.
for section, field in (("st", "active"), ("prior", "stopped"), ("fx", "acknowledge")):
    altered = deepcopy(model)
    row = altered["states"][1]
    row[section][field] = not row[section][field]
    path = directory / f"wrong-{section}.json"
    path.write_text(json.dumps(altered))
    result = subprocess.run([runner, path], capture_output=True, text=True, timeout=30)
    if result.returncode != 1 or f"step 1 action {row['op']}" not in result.stderr or f"{field} Odin" not in result.stderr:
        raise SystemExit(f"expected rejection of {section}.{field}, got {result.returncode} {result.stderr[:240]}")
    print("Rejected altered", section, field)

# Permission, callback return and a repeated unwind are separate observations.
# The positive trace must release pane 1 only once, at the matching unwind.
source = directory / "permissionBeforeCancelTest.itf.json"
subprocess.run([runner, source], check=True, timeout=30)
model = json.loads(source.read_text())
states = model["states"]
def release(row):
    value = row["fx"]["release"]
    return int(value["#bigint"] if isinstance(value, dict) else value)

indices = [i for i, row in enumerate(states) if release(row)]
if len(indices) != 1 or release(states[indices[0]]) != 1:
    raise SystemExit("expected exactly one release of pane 1")
at = indices[0]
if at == 0 or at + 1 >= len(states) or any(row["op"] != "unwindCallback" for row in states[at-1:at+2]):
    raise SystemExit("missing adjacent callback returns around release")
for name, step, value in (("early", at-1, 1), ("missing", at, 0),
                          ("wrong-pane", at, 2), ("duplicate", at+1, 1)):
    altered = deepcopy(model)
    altered["states"][step]["fx"]["release"] = {"#bigint": str(value)}
    path = directory / f"wrong-release-{name}.json"
    path.write_text(json.dumps(altered))
    result = subprocess.run([runner, path], capture_output=True, text=True, timeout=30)
    if (result.returncode != 1 or f"step {step} action unwindCallback" not in result.stderr
            or "release Odin" not in result.stderr):
        raise SystemExit(f"expected rejection of {name} release, got {result.returncode} {result.stderr[:240]}")
    print("Rejected altered release", name)
