"""Run from mise exec -- python3 -B odin/video_source/region/benchmark/run.py."""
from pathlib import Path
import argparse
import json
import os
import re
import statistics
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
ARMS = ("Legacy", "Full", "Clip")
METRICS = ("encode", "commit_wait", "cycle")


def execution_env(env, counters):
    result = dict(env)
    if counters == "true":
        result["MTL_DEBUG_LAYER"] = "1"
    elif counters == "false":
        result.pop("MTL_DEBUG_LAYER", None)
    else:
        raise ValueError("invalid counter mode")
    return result


def read(log, counters):
    if counters not in ("true", "false"):
        raise ValueError("invalid counter mode")
    lines = iter(log.splitlines())
    device = next(lines, "")
    match = re.fullmatch(r"DEVICE (\S(?:.*\S)?) pitch=([0-9]+) queue=1 depth=1 coverage=921600,921600,518400 counters=" + counters, device)
    if not match or not 1280 * 4 <= int(match.group(2)) <= 2**64 - 1:
        raise ValueError("missing device or coverage")
    if counters == "true" and next(lines, "") != "AUDIT wrappers=2379 released=2379 calls=0 temp=0":
        raise ValueError("unbalanced accounting")
    memory = next(lines, "")
    match = re.fullmatch(r"MEMORY device_rss before=\[([0-9]+), ([0-9]+)\] peak=\[([0-9]+), ([0-9]+)\] drained=\[([0-9]+), ([0-9]+)\]", memory)
    if not match:
        raise ValueError("missing memory samples")
    gpu, rss, high, resident, drained, drained_rss = map(int, match.groups())
    if max(gpu, rss, high, resident, drained, drained_rss) > 2**64 - 1 or high < gpu or resident < rss or drained > gpu or drained_rss > resident:
        raise ValueError("inconsistent memory or retained GPU storage")
    samples = {}
    for r in range(6):
        for arm in ARMS:
            for i in range(120):
                fields = next(lines, "").split()
                if len(fields) != 7 or fields[:4] != ["FRAME", str(r), arm, str(i)]:
                    raise ValueError(f"unexpected sample at {r} {arm} {i}")
                if any(not re.fullmatch(r"[0-9]+", value) for value in fields[4:]):
                    raise ValueError("invalid duration encoding")
                times = tuple(map(int, fields[4:]))
                if min(times) <= 0 or max(times) > 2**64 - 1 or sum(times[:2]) > times[2]:
                    raise ValueError("invalid duration")
                samples[r, arm, i] = times
    if next(lines, None) is not None:
        raise ValueError("unexpected trailing output")
    return device, memory, samples


def summarize(samples):
    result = {}
    for r in [*range(6), "pooled"]:
        rounds = range(6) if r == "pooled" else [r]
        row = result[str(r)] = {}
        for arm in ARMS:
            frames = [samples[k, arm, i] for k in rounds for i in range(120)]
            row[arm] = {"count": len(frames)}
            for index, metric in enumerate(METRICS):
                values = sorted(frame[index] for frame in frames)
                stats = row[arm][metric] = {"sd_ns": statistics.pstdev(values)}
                for p in (50, 95):
                    key = f"p{p}_ns"
                    value = stats[key] = values[(p * len(values) + 99) // 100 - 1]
                    base = row["Legacy"][metric][key]
                    stats[f"p{p}_ratio"] = value / base
                    stats[f"p{p}_slower"] = value > base
    return result


def run(out, env):
    def info(*args):
        return subprocess.check_output(args, text=True, env=env, cwd=ROOT).strip()

    report = dict(os=info("sw_vers"), sdk=info("xcrun", "--show-sdk-version"),
                  odin=info("odin", "version"),
                  gekko_revision=info("git", "-C", "vendor/gekko", "rev-parse", "HEAD"),
                  warmup=12)
    for counters in ("true", "false"):
        mode_env = execution_env(env, counters)
        flags = ["-o:speed", "-vet", "-strict-style", "-warnings-as-errors",
                 "-define:PIXEL_BUFFER_COUNTERS=" + counters, "-define:VIDEO_SOURCE_COUNTERS=" + counters]
        exe = out / counters
        subprocess.run(["odin", "build", HERE, *flags, "-out:" + str(exe)], cwd=ROOT, env=mode_env, check=True)
        with exe.with_suffix(".log").open("w") as stdout, exe.with_suffix(".err").open("w") as stderr:
            subprocess.run([exe, exe.with_suffix(".mov")], cwd=ROOT, env=mode_env,
                           stdout=stdout, stderr=stderr, check=True)
        errors = exe.with_suffix(".err").read_text().splitlines()
        if (counters == "true" and (len(errors) != 1 or not errors[0].endswith(" Metal API Validation Enabled")) or
                counters == "false" and errors):
            raise ValueError("unexpected validation diagnostics")
        device, memory, frames = read(exe.with_suffix(".log").read_text(), counters)
        report[counters] = dict(device=device, memory=memory, flags=flags,
                                validation=counters == "true", rounds=summarize(frames))
    (out / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, help="new evidence directory; use the caller's private temporary directory")
    args = parser.parse_args()
    if args.output is not None:
        output = args.output
        if not output.is_absolute() or output.parent.resolve() != (ROOT / ".raven").resolve() and (ROOT / ".raven").resolve() not in output.parent.resolve().parents:
            parser.error("output must be an absolute path under .raven")
        output.mkdir()
        print(output, flush=True)
        run(output, dict(os.environ, MTL_DEBUG_LAYER="1"))
        raise SystemExit(0)
    root = subprocess.check_output(["python3", "-B", "scripts/odin_paths.py"], cwd=ROOT, text=True).strip()
    (ROOT / ".raven").mkdir(exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="region-cost.", dir=ROOT / ".raven"))
    print(directory, flush=True)
    with tempfile.TemporaryDirectory(prefix="run.", dir=root) as scratch:
        run(directory, dict(os.environ, TMPDIR=scratch, TMP=scratch, TEMP=scratch, MTL_DEBUG_LAYER="1"))
