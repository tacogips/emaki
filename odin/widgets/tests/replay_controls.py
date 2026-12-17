"""Ensure the production replay catches incorrect results at the first changed step."""
import json
from pathlib import Path
import subprocess
import sys


def check(root, scenario, field, value, diagnostic):
    original = root / "itf" / (scenario + ".itf.json")
    trace = json.loads(original.read_text())
    states = trace["states"]
    target = states[-1]
    for key in field[:-1]:
        target = target[key]
    if target[field[-1]] == value:
        raise ValueError(f"ineffective control {scenario}")
    target[field[-1]] = value
    mutated = root / (scenario + "-control.itf.json")
    mutated.write_text(json.dumps(trace))
    result = subprocess.run([root / "widget-replay", mutated], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, timeout=60)
    marker = f"step {len(states)-1} action {states[-1]['op']} kind STATE_MISMATCH"
    if result.returncode <= 0 or marker not in result.stdout or diagnostic not in result.stdout:
        raise ValueError(f"{scenario} failed to detect {diagnostic}: {result.stdout}")
    print(marker, diagnostic)


if __name__ == "__main__":
    root = Path(sys.argv[1])
    check(root, "edge", ["s", "hot", "#bigint"], "7", "field Snapshot.hot: expected 7 actual 0")
    check(root, "staleRelease", ["out", "fired"], True, "field Result.fired: expected true actual false")
    print("verified both widget replay controls")
