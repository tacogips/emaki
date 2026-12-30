"""Runs one `raven quint simulate` inside a Raven managed run and keeps its traces.

Usage: simulate.py ROOT MODEL SEED DEST (run under `raven builds run --`)

Raven only reports and keeps a trace inventory for a managed run, so the
parent gate launches this helper through `raven builds run`. The helper
validates the reported inventory with the shared checkout helper and copies
the traces to DEST as 0.itf.json .. 99.itf.json before the run is cleaned up.
"""
import os
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import raven_home

root, model, seed, dest = (Path(sys.argv[1]), sys.argv[2], sys.argv[3], Path(sys.argv[4]))
sys.path.insert(0, str(root / "scripts"))
from checkout_simulation import prepared_home, reported_traces  # noqa: E402

home = prepared_home(root)
run_dir = Path(os.environ["RAVEN_RUN_DIR"])
proc = subprocess.run([str(raven_home.raven()), "quint", "simulate", model, "safe", "100", "40", seed],
                      cwd=root, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=3000)
print(proc.stdout, end="", flush=True)
if proc.returncode != 0:
    raise SystemExit(proc.returncode)
traces = reported_traces(proc.stdout, home, run_dir, seed, 100)
dest.mkdir(parents=True, exist_ok=True)
for trace in traces:
    shutil.copyfile(trace, dest / trace.name)
print(f"copied {len(traces)} traces to {dest}", flush=True)
