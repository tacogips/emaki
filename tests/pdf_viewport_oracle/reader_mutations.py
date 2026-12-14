"""Corrupt one expected output at a time without changing any input."""
import json
from pathlib import Path
from subprocess import run
import sys


def main(root):
    cases = [
        ("zoom", "set_zoom", "z"),
        ("zoom", "wheel", "sc"),
        ("zoom", "set_bounds", "hb"),
        ("zoom", "set_bounds", "bh"),
        ("single", "warm", "dh"),
        ("single", "key", "cur"),
        ("boundary", "set_range", "lo"),
        ("hide_show", "set_visible", "dl"),
        ("drag", "mouse_up", "out"),
        ("hide", "set_visible", "vis"),
        ("lasso", "mouse_move", "moved"),
        ("frame", "warm", "warm"),
        ("frame", "prepare", "leases"),
        ("frame", "complete", "st"),
        ("frame", "retire", "tret"),
        ("release", "release", "consumer"),
        ("release", "release", "crel"),
        ("unsubscribe", "unsubscribe", "subscribed"),
        ("unsubscribe", "observe", "stale"),
    ]
    mutant = root / "mutant.itf.json"
    for fixture, op, key in cases:
        trace = json.loads((root / f"{fixture}_run.itf.json").read_text())
        i, row = next((i, s) for i, s in enumerate(trace["states"]) if s["op"] == op)
        obj = row if key == "out" else row["s"]
        if key in ("leases", "st"):
            obj = obj["tks"][0]
        old = obj[key]
        obj[key] = not old if isinstance(old, bool) else {"#bigint": "0" if old["#bigint"] != "0" else "1"}
        mutant.write_text(json.dumps(trace))
        result = run([root / "replay", mutant], capture_output=True, text=True, timeout=30)
        log = result.stdout + result.stderr
        if result.returncode != 1 or f"step {i} action {op} kind STATE_MISMATCH" not in log:
            raise AssertionError((fixture, op, key, result.returncode, log))
    print(f"Reader replay rejected {len(cases)} mismatches at the expected transition")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
