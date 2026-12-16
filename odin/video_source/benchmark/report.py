"""Validate complete paired samples before summarizing monotonic wall times."""
from collections import defaultdict
import math
from pathlib import Path
import statistics as stats
import sys

MODES = ("Software", "Prefer_Native")
STAGES = ("decode", "encode", "completion", "total")
FRAME_BYTES = 1280 * 720 * 4


def need(value, detail):
    if not value:
        raise ValueError(detail)


def summary(values):
    ns = sorted(values)
    return (f"n={len(ns)} median_us={stats.median(ns)/1000:.2f} "
            f"p95_us={ns[math.ceil(.95*len(ns))-1]/1000:.2f}")


def report(text):
    timings = defaultdict(list)
    paths, peaks, device = {}, {}, {}
    lines = text.splitlines()
    need(lines and lines[0].startswith("GPU ") and lines[-1] == "PASS 5 pairs 600 timed frames", "incomplete run")
    for line in lines[1:-1]:
        tag, number, mode, *parts = line.split()
        pair = int(number)
        key = pair, mode
        need(mode in MODES and 0 <= pair <= 5, line)
        if tag == "TIME":
            slot, decode, encode, completion, total = map(int, parts)
            need(pair >= 1 and slot == 10 + len(timings[key]) and slot < 70, line)
            need(min(decode, encode, completion) > 0 and total >= decode + encode + completion, line)
            timings[key].append((decode, encode, completion, total))
        elif tag == "DEVICE":
            point, value = parts
            need(value.startswith("bytes="), line)
            need((key, point) not in device, "duplicate device observation")
            device[key, point] = int(value.split("=")[1])
        elif tag == "PATH":
            need(key not in paths and parts[:2] == ["1280x720", "rotation=0"] and parts[2].startswith("pitch=") and int(parts[2][6:]) >= 5120, line)
            direct = 70 if mode == "Prefer_Native" else 0
            need(parts[3:] == ["frames=70", f"direct={direct}", f"copy={70-direct}",
                               f"upload={FRAME_BYTES*(70-direct)}", f"locks={(70-direct)//2}"], line)
            paths[key] = line
        elif tag == "PEAK":
            need(key not in peaks and parts[-2:] == ["tickets=1", "live=0,0,0,0,0"], line)
            values = {k: int(v) for k, v in (x.split("=") for x in parts[:-2])}
            need(set(values) == {"rgba", "scratch", "upload", "cv"}, line)
            if mode == "Prefer_Native":
                need(values["cv"] >= FRAME_BYTES and values["rgba"] == values["scratch"] == values["upload"] == 0, line)
            else:
                need(values["cv"] >= FRAME_BYTES and values["scratch"] == values["upload"] == FRAME_BYTES and
                     values["rgba"] >= FRAME_BYTES, line)
            peaks[key] = values
        else:
            raise ValueError(line)
    order = [(i, MODES[(i+j)%2]) for i in range(6) for j in range(2)]
    need(list(paths) == list(peaks) == order, "unexpected mode order or missing resource totals")
    need(list(timings) == order[2:] and all(len(t) == 60 for t in timings.values()), "unpaired timing samples")
    required = {(key, point) for key in order for point in ("before", "during", "after")}
    need(set(device) == required and min(device.values()) >= 0, "device sampling incomplete")
    print(lines[0], "1280x720 rate=10 warmup=10 rounds=5 measured=60 per mode per round")
    for mode in MODES:
        frames = [row for i in range(1, 6) for row in timings[i, mode]]
        for j, stage in enumerate(STAGES):
            print(mode, stage, summary([row[j] for row in frames]))
        print(mode, f"throughput_fps={len(frames)*1e9/sum(row[-1] for row in frames):.2f}")
        for name in ("rgba", "scratch", "upload", "cv"):
            print(mode, name, "peak_bytes", max(peaks[i, mode][name] for i in range(1, 6)), "end_bytes 0")
        for point in ("before", "during", "after"):
            print(mode, point, "device_bytes", [device[(i, mode), point] for i in range(1, 6)])
    for j, stage in enumerate(STAGES):
        ratios = [sum(t[j] for t in timings[i, MODES[0]]) / sum(t[j] for t in timings[i, MODES[1]])
                  for i in range(1, 6)]
        print(stage, "software/native", [round(x, 3) for x in ratios],
              f"median={stats.median(ratios):.3f}", "regressions", sum(x < 1 for x in ratios))


if __name__ == "__main__":
    report(Path(sys.argv[1]).read_text())
