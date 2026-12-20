"""Reject an incorrect eviction even when the current document still matches."""
from pathlib import Path
import json
import subprocess
import sys

folder = Path(sys.argv[1])
runner = folder / "replay"
good = folder / "wrapTest.itf.json"
subprocess.run([runner, good], check=True)
data = json.loads(good.read_bytes())
oldest = data["states"][4]["past"][0]
if oldest != {"#bigint": "1"}:
    raise SystemExit("expected the first wrap at step four")
oldest["#bigint"] = "0"
bad = folder / "stale.itf.json"
bad.write_text(json.dumps(data))
result = subprocess.run([runner, bad], capture_output=True, text=True)
if result.returncode != 1 or "step 4 action edit expected" not in result.stderr:
    raise SystemExit(f"wrong response to stale undo payload: {result.stderr}")
print("Rejected the evicted snapshot at step four")
