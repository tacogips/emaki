"""Run from mise exec -- python3 -B odin/video_source/region/benchmark/run.py."""
from pathlib import Path
import argparse
import json
import os
import re
import statistics
import subprocess
import sys
import tempfile
import time

from inputs import digest, inventory, transcript_hashes

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
import raven_home
sys.path.append(str(ROOT / "scripts"))
import check_jobs  # noqa: E402

ARMS = ("Legacy", "Full", "Clip")
METRICS = ("encode", "commit_wait", "cycle")
TIMEOUT = check_jobs.TIMEOUT


def recorded_command(argv, out, name, env, timeout=TIMEOUT):
    """Retain the complete child output and termination status, even on failure."""
    argv = [str(arg) for arg in argv]
    started = time.monotonic()
    record = {"argv": argv, "cwd": str(ROOT), "timeout_seconds": timeout,
              "environment": {key: env.get(key) for key in
                              ("PATH", "TMPDIR", "TMP", "TEMP", "MTL_DEBUG_LAYER")}}
    with (out / (name + ".stdout")).open("x") as stdout, (out / (name + ".stderr")).open("x") as stderr:
        try:
            result = subprocess.run(argv, cwd=ROOT, env=env, stdout=stdout, stderr=stderr,
                                    timeout=timeout, check=False)
            record["exit_code"] = result.returncode
        except subprocess.TimeoutExpired:
            record["exit_code"] = None
            record["timed_out"] = True
        except OSError as exc:
            record["exit_code"] = None
            record["error"] = str(exc)
        finally:
            record["duration_seconds"] = time.monotonic() - started
            (out / (name + ".json")).write_text(json.dumps(record, indent=2) + "\n")
    if record["exit_code"] != 0:
        raise RuntimeError(f"benchmark command failed; evidence: {out / (name + '.json')}")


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
    if counters == "true":
        for r in range(6):
            for offset in range(3):
                arm = ARMS[(r + offset) % 3]
                expected = (
                    f"BLOCK {r} {arm} samples=120 accounting=ok allocations=0 "
                    "consumers=120/120 mappings=120 wrappers=120/120 inputs=120/120 commands=120/120 "
                    "primitives=120 encoders=120/120 submits=120 polls=120 peak=1 upload_bytes=0"
                )
                if next(lines, "") != expected:
                    raise ValueError("missing or invalid block accounting")
        if next(lines, "") != "AUDIT wrappers=2379 released=2379 calls=0 temp=0":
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
                # Match samples by round and index before calculating ratios;
                # a ratio of marginal percentiles is a different statistic.
                ratios = sorted(
                    samples[k, arm, i][index] / samples[k, "Legacy", i][index]
                    for k in rounds for i in range(120)
                )
                stats["paired_ratio_sd"] = statistics.pstdev(ratios)
                for p in (50, 95):
                    stats[f"paired_ratio_p{p}"] = ratios[(p * len(ratios) + 99) // 100 - 1]
    return result


def run(out, env):
    def info(*args):
        return subprocess.check_output(args, text=True, env=env, cwd=ROOT, timeout=check_jobs.TIMEOUT).strip()

    compiler_root = Path(info("odin", "root")).resolve(strict=True)
    report = dict(os=info("sw_vers"), sdk=info("xcrun", "--show-sdk-version"),
                  odin=info("odin", "version"),
                  gekko_revision=info("git", "-C", "vendor/gekko", "rev-parse", "HEAD"),
                  warmup=12)
    for counters in ("true", "false"):
        mode_env = execution_env(env, counters)
        flags = ["-o:speed", "-vet", "-strict-style", "-warnings-as-errors",
                 "-define:PIXEL_BUFFER_COUNTERS=" + counters, "-define:VIDEO_SOURCE_COUNTERS=" + counters]
        exe = out / counters
        export = out / (counters + "-inputs.json")
        flags.extend(["-export-dependencies:json", "-export-dependencies-file:" + str(export)])
        recorded_command(["odin", "build", HERE, *flags, "-out:" + str(exe)], out, counters + "-build", mode_env)
        if any((out / (counters + "-build." + stream)).stat().st_size for stream in ("stdout", "stderr")):
            raise ValueError("unexpected benchmark build diagnostics")
        sources = inventory(export, compiler_root)
        if sources != report.setdefault("inputs", sources):
            raise ValueError("benchmark inputs changed between builds")
        recorded_command([exe, exe.with_suffix(".mov")], out, counters + "-run", mode_env)
        errors = (out / (counters + "-run.stderr")).read_text().splitlines()
        if (counters == "true" and (len(errors) != 1 or not errors[0].endswith(" Metal API Validation Enabled")) or
                counters == "false" and errors):
            raise ValueError("unexpected validation diagnostics")
        device, memory, frames = read((out / (counters + "-run.stdout")).read_text(), counters)
        if inventory(export, compiler_root) != sources:
            raise ValueError("benchmark inputs changed during measurement")
        report[counters] = dict(device=device, memory=memory, flags=flags,
                                transcripts=transcript_hashes(out, counters),
                                executable_sha256=digest(exe), fixture_sha256=digest(exe.with_suffix(".mov")),
                                validation=counters == "true", rounds=summarize(frames))
    (out / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, help="new evidence directory; use the caller's private temporary directory")
    args = parser.parse_args()
    if args.output is not None:
        output = args.output
        if not output.is_absolute() or not output.parent.resolve().is_relative_to(raven_home.output_dir(ROOT)):
            parser.error("output must be an absolute path under the Raven output directory")
        output.mkdir()
        print(output, flush=True)
        run(output, dict(os.environ, MTL_DEBUG_LAYER="1"))
        raise SystemExit(0)
    root = subprocess.check_output(["python3", "-B", "scripts/odin_paths.py"], cwd=ROOT, text=True, timeout=check_jobs.TIMEOUT).strip()
    home = raven_home.output_dir(ROOT)
    home.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="region-cost.", dir=home))
    print(directory, flush=True)
    with tempfile.TemporaryDirectory(prefix="run.", dir=root) as scratch:
        run(directory, dict(os.environ, TMPDIR=scratch, TMP=scratch, TEMP=scratch, MTL_DEBUG_LAYER="1"))
