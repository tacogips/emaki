"""Forced failures for the unattended wake replay: corrupted expectations must be rejected."""
import copy
import json
from pathlib import Path
import subprocess
import sys


def replay(exe, trace):
    return subprocess.run([str(exe), str(trace)], stdin=subprocess.DEVNULL, capture_output=True, timeout=60).returncode


def big(value, delta):
    if isinstance(value, dict):
        return {"#bigint": str(int(value["#bigint"]) + delta)}
    return value + delta


def first(states, predicate):
    return next(i for i, s in enumerate(states) if predicate(s))


def main(exe, root):
    root = Path(root)
    work = root / "wake-controls"
    work.mkdir(exist_ok=True)
    good = {name: json.loads((root / f"{name}.itf.json").read_text()) for name in
            ("sweepEarlyTest", "sweepBusyTest", "sweepReplaceTest", "sweepStaleTest", "sweepStopTest", "sweepLateTest")}
    for name in good:
        if replay(exe, root / f"{name}.itf.json") != 0:
            raise SystemExit(f"{name} must replay before it can be corrupted")

    def case(label, name, edit):
        data = copy.deepcopy(good[name])
        edit(data["states"])
        path = work / f"{label}.itf.json"
        path.write_text(json.dumps(data))
        if replay(exe, path) == 0:
            raise SystemExit(f"replay accepted the corrupted trace {label}")

    def drop_dispatch(states):
        i = first(states, lambda s: s["dispatch"])
        states[i]["dispatch"] = False

    def invent_dispatch(states):
        i = first(states, lambda s: s["op"] == "sweep" and not s["dispatch"])
        states[i]["dispatch"] = True

    def move_clock(states):
        i = first(states, lambda s: s["op"] == "sweep" and s["dispatch"])
        states[i]["now"] = big(states[i]["now"], -2)

    def count_twice(states):
        i = first(states, lambda s: s["dispatch"])
        states[i]["deliveries"] = big(states[i]["deliveries"], 1)

    def lose_latch(states):
        i = first(states, lambda s: s["due"])
        states[i]["due"] = False

    def rearm(states):
        i = first(states, lambda s: s["op"] == "sweep")
        states[i]["armed"] = big(states[i]["armed"], 1)

    def relabel(states):
        i = first(states, lambda s: s["op"] == "sweep")
        states[i]["op"] = "poll"

    def revive(states):
        i = first(states, lambda s: not s["live"])
        states[i]["live"] = True

    case("early-drop", "sweepEarlyTest", drop_dispatch)
    case("early-invent", "sweepEarlyTest", invent_dispatch)
    case("early-clock", "sweepEarlyTest", move_clock)
    case("early-count", "sweepEarlyTest", count_twice)
    case("late-clock", "sweepLateTest", move_clock)
    case("busy-latch", "sweepBusyTest", lose_latch)
    case("busy-drop", "sweepBusyTest", drop_dispatch)
    case("replace-rearm", "sweepReplaceTest", rearm)
    case("stale-invent", "sweepStaleTest", invent_dispatch)
    case("stop-revive", "sweepStopTest", revive)
    case("relabel", "sweepEarlyTest", relabel)
    print("WAKE_CONTROLS_OK 11 corrupted traces rejected")


if __name__ == "__main__":
    main(*sys.argv[1:3])
