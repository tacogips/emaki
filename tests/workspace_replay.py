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
