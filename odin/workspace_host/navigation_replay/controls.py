"""Require a successful baseline and rejection at the exact corrupted step."""
import json
from pathlib import Path
import subprocess
import sys


def check(runner, folder, name, field):
    trace = folder / (name + ".itf.json")
    subprocess.run([runner, trace], check=True)
    data = json.loads(trace.read_text())
    states = data["states"]
    assert field in states[-1]
    states[-1][field] = {"#bigint": "9999"}
    invalid = folder / ("bad-" + field + ".json")
    invalid.write_text(json.dumps(data))
    result = subprocess.run([runner, invalid], capture_output=True, text=True)
    marker = f"{invalid} step {len(states) - 1} action {states[-1]['op']} expected"
    if result.returncode != 1 or marker not in result.stderr:
        raise RuntimeError(f"wrong result for {field}: {result.returncode} {result.stderr[:300]}")
    print("Rejected inconsistent", field)


if __name__ == "__main__":
    runner, folder = map(Path, sys.argv[1:])
    check(runner, folder, "pendingTest", "pending")
    check(runner, folder, "reopenTest", "current")
    check(runner, folder, "overviewTest", "camera")
    check(runner, folder, "embedRangeTest", "selected")
    check(runner, folder, "embedCancelTest", "held")
