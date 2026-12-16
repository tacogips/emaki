"""Validate sampled ownership and report device and process memory separately."""
from pathlib import Path
import statistics
import sys

from report import FRAME_BYTES, MODES, need

FIELDS = "device resident cv rgba scratch upload tickets wrappers textures commands".split()
STEPS = ("delivered", "encoded", "closed", "retired")
START = ("before", "target", "stream")
END = ("decoder_closed", "bridge_destroyed", "target_released", "joined")


def parse(text):
    lines = text.splitlines()
    need(lines and lines[0].startswith("GPU ") and lines[-1] == "PASS 5 pairs 600 profiled frames", "missing run")
    need(not any(s.startswith(("TIME ", "FAIL")) for s in lines), "contaminated run")
    rows = iter(line.split() for line in lines if line.startswith("MEM "))
    result = {}
    phases = [(-1, point) for point in START]
    phases += [(i, point) for i in range(70) for point in STEPS]
    phases += [(-1, point) for point in END]
    for run in range(1, 6):
        for j in (0, 1):
            mode = MODES[(run+j) % 2]
            direct = mode == "Prefer_Native"
            for slot, point in phases:
                row = next(rows, [])
                key = (run, mode, slot, point)
                need(row[:5] == ["MEM", str(run), mode, str(slot), point], key)
                pairs = [part.partition("=") for part in row[5:]]
                need([k for k, _, _ in pairs] == FIELDS, key)
                need(all(eq and v.isascii() and v.isdecimal() for _, eq, v in pairs), key)
                values = {k: int(v) for k, _, v in pairs}
                need(values["device"] > 0 and values["resident"] > 0, key)
                outstanding = int(point in ("encoded", "closed"))
                copy = outstanding if not direct else 0
                need(values["tickets"] == values["commands"] == outstanding, key)
                need(values["textures"] == copy and values["wrappers"] == outstanding-copy, key)
                need(values["upload"] == FRAME_BYTES*copy, key)
                need(values["scratch"] == FRAME_BYTES*copy, key)
                if direct:
                    need(values["rgba"] == 0, key)
                elif point in END:
                    need(values["cv"] == 0, key)
                elif 0 <= slot < 68:
                    # One lookahead sample until the final two output slots.
                    need(values["cv"] >= FRAME_BYTES, key)
                if point in START or point == "joined":
                    need(values["cv"] == values["rgba"] == 0, key)
                if slot >= 0:
                    need(values["cv" if direct else "rgba"] >= FRAME_BYTES, key)
                result[key] = values
    need(next(rows, None) is None, "extra observation")
    return result


def report(text):
    rows = parse(text)
    print(text.splitlines()[0], len(rows), "observations including warmup")
    for mode in MODES:
        for point in (*START, *STEPS, *END):
            samples = [r for (_, m, _, p), r in rows.items() if m == mode and p == point]
            device = [r["device"] for r in samples]
            print(mode, point, "device_min_median_max", min(device), int(statistics.median(device)),
                  max(device), "resident_max", max(r["resident"] for r in samples))
        for run in range(1, 6):
            group = {key[2:]: r for key, r in rows.items() if key[:2] == (run, mode)}
            high = max(group, key=lambda key: group[key]["device"])
            print(mode, run, "largest_observation", high, group[high]["device"], "drained_delta",
                  group[-1, "joined"]["device"] - group[-1, "before"]["device"])


if __name__ == "__main__":
    report(Path(sys.argv[1]).read_text())
