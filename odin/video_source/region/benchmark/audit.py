"""Reopen each completed benchmark artifact and verify the report from raw samples."""
import argparse
import json
import math
from pathlib import Path
import re
import stat
import subprocess

from inputs import digest, inventory, transcript_hashes
from run import HERE, ROOT, TIMEOUT, read, summarize
import sys
sys.path.append(str(Path(__file__).resolve().parents[4] / "scripts"))
import check_jobs  # noqa: E402


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def unique(pairs):
    data = dict(pairs)
    require(len(data) == len(pairs), "duplicate JSON field")
    return data


def validate_command(record, argv, validation):
    require(set(record) == {"argv", "cwd", "timeout_seconds", "environment", "exit_code", "duration_seconds"},
            "missing or unexpected command fields")
    require(record["argv"] == argv and record["cwd"] == str(ROOT), "wrong command")
    require(type(record["exit_code"]) is int and record["exit_code"] == 0, "command did not succeed")
    duration = record["duration_seconds"]
    require(type(duration) in (float, int) and math.isfinite(duration) and
            0 < duration <= TIMEOUT and record["timeout_seconds"] == TIMEOUT, "invalid command time")
    env = record["environment"]
    require(env["MTL_DEBUG_LAYER"] == ("1" if validation else None), "wrong Metal validation mode")
    require(env["PATH"] and env["TMPDIR"] and env["TMPDIR"] == env["TMP"] == env["TEMP"],
            "missing or inconsistent scratch directory")


def artifact(path, start, end, empty=False):
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and
            start <= info.st_mtime_ns <= end and (empty or info.st_size > 0),
            f"stale, linked or incomplete benchmark artifact {path.name}")
    return path


def audit(out, start):
    require(out.is_absolute() and out.resolve(strict=True) == out and out.is_dir(), "invalid output path")
    report = out / "report.json"
    end = report.lstat().st_mtime_ns
    data = json.loads(artifact(report, start, end).read_text(), object_pairs_hook=unique)

    def info(*argv):
        return subprocess.check_output(argv, cwd=ROOT, text=True, timeout=check_jobs.TIMEOUT).strip()

    compiler = Path(info("odin", "root")).resolve(strict=True)
    expected = dict(os=info("sw_vers"), sdk=info("xcrun", "--show-sdk-version"),
                    odin=info("odin", "version"), warmup=12,
                    gekko_revision=info("git", "-C", "vendor/gekko", "rev-parse", "HEAD"))
    require(expected["odin"].startswith("odin version dev-2026-12"), "unexpected Odin version")
    for mode in ("true", "false"):
        validation = mode == "true"
        exe = artifact(out / mode, start, end)
        fixture = artifact(out / (mode + ".mov"), start, end)
        export = artifact(out / (mode + "-inputs.json"), start, end)
        sources = inventory(export, compiler)
        require(sources == expected.setdefault("inputs", sources), "mismatched compiler inputs")
        flags = ["-o:speed", "-vet", "-strict-style", "-warnings-as-errors",
                 "-define:PIXEL_BUFFER_COUNTERS=" + mode, "-define:VIDEO_SOURCE_COUNTERS=" + mode,
                 "-export-dependencies:json", "-export-dependencies-file:" + str(export)]
        for phase, argv in (
            ("build", ["odin", "build", str(HERE), *flags, "-out:" + str(exe)]),
            ("run", [str(exe), str(fixture)]),
        ):
            stem = out / (mode + "-" + phase)
            record = json.loads(artifact(stem.with_suffix(".json"), start, end).read_text(),
                                object_pairs_hook=unique)
            validate_command(record, argv, validation)
            stdout, stderr = (artifact(stem.with_suffix(ext), start, end, empty=True).read_text()
                              for ext in (".stdout", ".stderr"))
            if phase == "build":
                require(not stdout and not stderr, "unexpected build diagnostics")
        require((validation and re.fullmatch(
            r"\d{4}-\d\d-\d\d [\d:.]+ true\[\d+:\d+\] Metal API Validation Enabled\n", stderr))
            or (not validation and not stderr), "missing validation or unexpected diagnostics")
        device, memory, samples = read(stdout, mode)
        expected[mode] = dict(device=device, memory=memory, flags=flags,
                                transcripts=transcript_hashes(out, mode), validation=validation,
                              executable_sha256=digest(exe), fixture_sha256=digest(fixture),
                              rounds=summarize(samples))
    require(expected["true"]["device"].split(" counters=")[0] ==
            expected["false"]["device"].split(" counters=")[0], "device or pitch changed")
    require(json.dumps(data, sort_keys=True, allow_nan=False) ==
            json.dumps(expected, sort_keys=True, allow_nan=False), "report differs from measured data")
    return digest(report)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("output", type=Path)
    parser.add_argument("started_ns", type=int)
    args = parser.parse_args()
    print("PASS 2160 accounting and 2160 timing frames, report SHA-256", audit(args.output, args.started_ns))
