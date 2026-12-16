"""Stage private bridge tests away from the parent package's test discovery."""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[4]
TESTS = Path(__file__).resolve().parent
REQUIRED_TESTS = frozenset({
    "region_guard_ownership_and_reentry",
    "region_receipt_rejection_preserves_sibling",
})


def test_inventory(sources):
    names = []
    for source in sources:
        names.extend(re.findall(r"(?m)^@\(test\)\s*\n\s*(\w+)\s*::\s*proc\b", source))
    if len(names) != len(set(names)) or not REQUIRED_TESTS.issubset(names):
        raise ValueError("missing or duplicate private bridge test inventory")
    return len(names)


def check_output(output, count, returncode):
    output = re.sub(r"\x1b\[[0-9;]*m", "", output)
    summaries = re.findall(r"\bFinished (\d+) tests?\b", output)
    verdicts = re.findall(r"\b(?:All tests were|The test was) successful\b", output)
    if (returncode or summaries != [str(count)] or len(verdicts) != 1 or
            re.search(r"leaked|bad free|panic", output, re.I) or
            re.search(r"(?im)^\s*(?:\[fail(?:ed)?\]|failed\b)", output)):
        raise ValueError("private bridge tests failed")


def run_test_command(command, destination, count):
    started = time.monotonic()
    try:
        result = subprocess.run(command, cwd=destination, text=True, capture_output=True, timeout=900)
    except subprocess.TimeoutExpired as error:
        def captured(value):
            return value.decode(errors="replace") if isinstance(value, bytes) else value or ""
        print("argv:", command, "\nstdout:\n", captured(error.stdout),
              "\nstderr:\n", captured(error.stderr), "\nexit: timeout",
              "duration:", time.monotonic() - started, flush=True)
        raise
    except OSError as error:
        print("argv:", command, "\nlaunch error:", error, "\nexit: not started",
              "duration:", time.monotonic() - started, flush=True)
        raise
    print("argv:", command, "\nstdout:\n", result.stdout, "\nstderr:\n", result.stderr,
          "\nexit:", result.returncode, "duration:", time.monotonic() - started, flush=True)
    check_output(result.stdout + "\n" + result.stderr, count, result.returncode)


def run(destination):
    destination.mkdir()
    shutil.copytree(ROOT / "odin", destination / "odin")
    (destination / "vendor").mkdir()
    shutil.copytree(ROOT / "vendor/gekko", destination / "vendor/gekko")
    package = destination / "odin/video_source"
    for source in TESTS.glob("*_test.odin"):
        target = package / source.name
        if target.exists():
            raise ValueError(f"private test collision: {source.name}")
        shutil.copyfile(source, target)
    if not (package / "guard_test.odin").is_file():
        raise ValueError("missing private bridge test inventory")
    count = test_inventory(file.read_text() for file in package.glob("*.odin"))
    for mode in ("none", "speed"):
        command = ["odin", "test", str(package), "-o:" + mode, "-vet", "-strict-style",
                   "-warnings-as-errors", "-define:VIDEO_SOURCE_COUNTERS=true",
                   "-define:PIXEL_BUFFER_COUNTERS=true", "-define:ODIN_TEST_THREADS=1",
                   "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                   "-out:" + str(destination / ("private-" + mode))]
        run_test_command(command, destination, count)


if __name__ == "__main__":
    target = Path(sys.argv[1])
    if not target.is_absolute() or not target.parent.resolve().is_relative_to((ROOT / ".raven").resolve()):
        raise ValueError("expected new directory under .raven")
    run(target)
