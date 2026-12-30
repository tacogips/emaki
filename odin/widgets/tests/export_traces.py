"""Export directed and seeded widget traces and reject incomplete runs."""
import concurrent.futures
import json
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import check_jobs

SCENARIOS = {
    "dragBack": "stage publish Down Move Leave Move Up Up",
    "outside": "stage publish Down Up",
    "clipLoss": "stage publish Down stage publish stage publish Up",
    "reorder": "stage publish Down stage publish Up",
    "disable": "stage publish Down stage publish stage publish Up",
    "remove": "stage publish Down stage publish stage publish Up",
    "replaceAction": "stage publish Down stage publish stage publish Up",
    "deactivate": "stage publish Down Deactivate Up Activate Up",
    "cancel": "stage publish Down Cancel Up",
    "nonfinite": "stage publish Down Up Down Move Down Up",
    "duplicate": "stage publish Down Down Up",
    "rollback": "stage publish Down stage Up",
    "staging": "publish discard stage stage Up discard stage publish",
    "closeArmed": "stage publish Down stage close close Up stage publish discard",
    "edge": "stage publish Move",
    "staleRelease": "stage publish Down Up",
    "empty": "stage publish Down stage publish Up",
    "stationary": "stage publish Move stage publish Down Up",
    "clipEdge": "stage publish Down Up Down Up",
    "transfer": "stage publish Down Up Down Up stage publish Down Up",
    "invalidId": "stage stage stage publish Down Up"
}
SPEC = Path("odin/widgets/widgets.qnt")


def export(root, name):
    random = name.startswith("random-")
    count = 100 if random else 1
    steps = 40 if random else len(SCENARIOS[name].split())
    pattern = name + ("-{seq}" if random else "") + ".itf.json"
    with (root / (name + ".log")).open("w") as log:
        check_jobs.run_limited([
            "quint", "run", str(SPEC), "--backend", "rust", "--init", "init",
            "--step", "step" if random else name, "--invariant", "safe",
            "--max-samples", str(count), "--n-traces", str(count),
            "--max-steps", str(steps), "--seed", name.split("-")[-1] if random else "4700",
            "--out-itf", str(root / pattern),
        ], stdout=log, stderr=subprocess.STDOUT, check=True, timeout=check_jobs.TIMEOUT)
    paths = list(root.glob(pattern.replace("{seq}", "*")))
    if len(paths) != count:
        raise ValueError(f"{name}: got {len(paths)} traces, expected {count}")
    for path in paths:
        states = json.loads(path.read_text())["states"]
        if len(states) != steps + 1 or states[0]["op"] != "init":
            raise ValueError(f"incomplete trace {path}")
        if not random and [s["op"] for s in states[1:]] != SCENARIOS[name].split():
            raise ValueError(f"wrong sequence {path}")
    print(name, count, steps, flush=True)


if __name__ == "__main__":
    directory = Path(sys.argv[1]).resolve()
    directory.mkdir()
    with concurrent.futures.ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        jobs = [pool.submit(export, directory, name)
                for name in ["random-4701", "random-4702", *SCENARIOS]]
        for job in jobs:
            job.result()
