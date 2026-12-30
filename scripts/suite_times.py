"""Run or assess a timed mise suite."""
import argparse
import os
from pathlib import Path
import re
import resource
import signal
import subprocess
import tempfile
import time
import tomllib

import check_modes
import raven_home

ROOT = Path(__file__).resolve().parents[1]
LIMIT = 300
REASONS = {
    "verify:formal": ("Every stored result was new after the Raven update (1266 s under load on "
                      "2026-12-31). Later runs repeat only changed parts."),
}
DURATION = re.compile(r"(\d+(?:\.\d+)?)(ms|h|m|s)")
FINISHED = re.compile(r"\[([^\[\]]+)\]\s+Finished in\s+(.+?)\s*$")
ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")


def timings(lines):
    rows = []
    for line in lines:
        match = FINISHED.search(ANSI.sub("", line))
        if not match:
            continue
        name, duration = match.groups()
        parts = DURATION.findall(duration)
        if parts and "".join(number + unit for number, unit in parts) == "".join(duration.split()):
            scale = {"h": 3600, "m": 60, "s": 1, "ms": 0.001}
            rows.append((name, sum(float(number) * scale[unit] for number, unit in parts)))
    return sorted(rows, key=lambda row: row[1], reverse=True)


def judge(lines, tasks, reasons=REASONS):
    enabled = check_modes.controls()
    rows = timings(lines)
    invalid = sorted(name for name, reason in reasons.items() if name not in tasks or not reason.strip())
    for name in invalid:
        print(f"invalid time budget reason: {name}")
    if not rows:
        print("no task completion times")
        return 1
    for name, seconds in rows[:10]:
        print(f"{seconds:9.3f}s  {name}")
    missing = False
    for name, seconds in rows:
        if seconds > LIMIT:
            reason = reasons.get(name)
            print(f"{seconds:9.3f}s  {name}: {reason or 'NO REASON'}")
            missing |= not bool(reason)
    return int(bool(invalid) or (missing and not enabled))


def swap():
    result = subprocess.run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else "unavailable"


def run(jobs):
    check_modes.controls()
    start = time.monotonic()
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    print(f"start load: {os.getloadavg()}, jobs: {jobs}, swap: {swap()}", flush=True)
    with tempfile.NamedTemporaryFile(mode="w", prefix="suite-times.", suffix=".log",
                                     dir=raven_home.output_dir(), delete=False) as log:
        print(f"suite log: {log.name}", flush=True)
        with subprocess.Popen(["mise", "run", "--jobs", str(jobs), "test"], cwd=ROOT,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                              errors="replace") as child:
            try:
                for line in child.stdout:
                    log.write(line)
                    log.flush()
                    print(line, end="", flush=True)
                result = child.wait()
            except KeyboardInterrupt:
                if child.poll() is None:
                    child.send_signal(signal.SIGINT)
                for line in child.stdout:
                    log.write(line)
                    print(line, end="", flush=True)
                result = child.wait()
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    processor = after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime
    print(f"wall: {time.monotonic() - start:.2f}s, processor: {processor:.2f}s, swap: {swap()}")
    print(f"suite exit: {result}, complete log: {log.name}")
    return (128 - result if result < 0 else result), Path(log.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("run").add_argument("--jobs", type=int, default=max(2, 2 * (os.cpu_count() or 1) // 5))
    commands.add_parser("log").add_argument("file", type=Path)
    args = parser.parse_args()
    tasks = tomllib.loads((ROOT / "mise.toml").read_text())["tasks"]
    if args.command == "run":
        if args.jobs < 1:
            parser.error("--jobs must be positive")
        status, path = run(args.jobs)
    else:
        status, path = 0, args.file
    with path.open(errors="replace") as lines:
        verdict = judge(lines, tasks)
    return status or verdict


if __name__ == "__main__":
    raise SystemExit(main())
