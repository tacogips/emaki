"""Stage private bridge tests away from the parent package's test discovery."""
import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / "scripts"))
import raven_home
sys.path.append(str(Path(__file__).resolve().parents[4] / "scripts"))
import check_modes  # noqa: E402
import check_jobs  # noqa: E402

TESTS = Path(__file__).resolve().parent
REQUIRED_TESTS = frozenset({
    "region_guard_ownership_and_reentry",
    "region_receipt_rejection_preserves_sibling",
    "region_cancel_refusal_preserves_receipts",
    "region_real_ticket_cancel_retry",
    "region_import_failure_recovery",
})


def mask_noncode(source):
    """Hide Odin comments and strings while preserving line boundaries."""
    chars = list(source)
    i = 0
    depth = 0
    quote = None
    while i < len(source):
        if depth:
            if source.startswith('/*', i):
                chars[i:i + 2] = '  '
                depth += 1
                i += 2
            elif source.startswith('*/', i):
                chars[i:i + 2] = '  '
                depth -= 1
                i += 2
            else:
                if source[i] != '\n':
                    chars[i] = ' '
                i += 1
        elif quote:
            if source[i] == '\\' and quote != '`' and i + 1 < len(source):
                chars[i] = ' '
                if source[i + 1] != '\n':
                    chars[i + 1] = ' '
                i += 2
            else:
                if source[i] == quote:
                    quote = None
                if source[i] != '\n':
                    chars[i] = ' '
                i += 1
        elif source.startswith('//', i):
            end = source.find('\n', i)
            end = len(source) if end < 0 else end
            chars[i:end] = ' ' * (end - i)
            i = end
        elif source.startswith('/*', i):
            chars[i:i + 2] = '  '
            depth = 1
            i += 2
        elif source[i] in ('"', "'", '`'):
            quote = source[i]
            chars[i] = ' '
            i += 1
        else:
            i += 1
    if depth or quote:
        raise ValueError('unterminated comment or literal in private test inventory')
    return ''.join(chars)


def test_inventory(sources):
    names = []
    for source in sources:
        names.extend(re.findall(r"(?m)^@\(test\)\s*\n\s*(\w+)\s*::\s*proc\b", mask_noncode(source)))
    if len(names) != len(set(names)) or not REQUIRED_TESTS.issubset(names):
        raise ValueError("missing or duplicate private bridge test inventory")
    return len(names)


def check_output(output, count, returncode):
    output = re.sub(r"\x1b\[[0-9;]*m", "", output)
    summaries = re.findall(r"(?m)^Finished (\d+) tests? in [^\r\n]+\. (?:All tests were|The test was) successful\.\r?$", output)
    summary_mentions = re.findall(r"\bFinished \d+ tests?\b|\b(?:All tests were|The test was) successful\b", output)
    if (type(returncode) is not int or returncode != 0 or summaries != [str(count)] or
            len(summary_mentions) != 2 or
            re.search(r"leaked|bad free|panic", output, re.I) or
            re.search(r"(?im)^\s*(?:\[fail(?:ed)?\]|failed\b)", output)):
        raise ValueError("private bridge tests failed")


def run_test_command(command, destination, count):
    started = time.monotonic()
    try:
        result = subprocess.run(command, cwd=destination, text=True, capture_output=True, timeout=check_jobs.TIMEOUT)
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
    combined = result.stdout + "\n" + result.stderr
    banner = (r"(?:[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}"
              r"\.[0-9]{3} [A-Za-z0-9_.-]+\[[0-9]+:[0-9]+\] )?"
              r"Metal API Validation Enabled")
    if (not any(re.fullmatch(banner, line) for line in combined.splitlines()) or
            re.search(r"validation (?:error|failure|warning)|failed assertion|GPU fault|command buffer error|MTLDebug\w*.*(?:error|invalid|violat)", combined, re.I)):
        raise ValueError("private bridge Metal validation missing or reported failure")
    return result


def prepare(destination):
    destination.mkdir()
    shutil.copytree(ROOT / "odin", destination / "odin", symlinks=True)
    (destination / "vendor").mkdir()
    shutil.copytree(ROOT / "vendor/gekko", destination / "vendor/gekko", symlinks=True)
    package = destination / "odin/video_source"
    for source in TESTS.glob("*_test.odin"):
        target = package / source.name
        if target.exists():
            raise ValueError(f"private test collision: {source.name}")
        shutil.copyfile(source, target)
    if not (package / "guard_test.odin").is_file():
        raise ValueError("missing private bridge test inventory")
    test_inventory(file.read_text() for file in package.glob("*.odin"))
    verify_copy(destination)
    return package


def verify_copy(destination):
    """Reject mismatches in either the staged source set or the file bytes."""
    for folder in ("odin/video_source", "odin/media_playback", "odin/document", "odin/rich", "vendor/gekko"):
        source = ROOT / folder
        staged = destination / folder
        def hashes(base):
            return {p.relative_to(base): hashlib.sha256(p.read_bytes()).digest()
                    for p in base.rglob("*") if p.suffix in (".odin", ".metal")}
        expected = hashes(source)
        if folder == "odin/video_source":
            for test in TESTS.glob("*_test.odin"):
                expected[Path(test.name)] = hashlib.sha256(test.read_bytes()).digest()
        actual = hashes(staged)
        if actual != expected:
            changed = sorted(str(path) for path in actual.keys() | expected.keys()
                             if actual.get(path) != expected.get(path))
            raise ValueError(f"staged {folder} sources differ: {changed}")


def expected_names(package):
    names = []
    for path in package.glob("*.odin"):
        code = mask_noncode(path.read_text())
        names.extend(re.findall(r"(?m)^@\(test\)\s*\n\s*(\w+)\s*::\s*proc\b", code))
    if not names or len(set(names)) != len(names):
        raise ValueError(f"missing or duplicate test names in {package}")
    return {package.name + "." + name for name in names}


def test_command(package, target, mode):
    args = ["odin", "test", str(package), "-o:" + mode, "-vet", "-strict-style",
            "-warnings-as-errors", "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_RANDOM_SEED=73",
            "-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true", "-define:ODIN_TEST_TRACK_MEMORY=true",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-out:" + str(target)]
    if mode == "none":
        args.append("-debug")
    if package.name == "video_source":
        args.extend(["-define:VIDEO_SOURCE_COUNTERS=true", "-define:PIXEL_BUFFER_COUNTERS=true"])
    return args


def audit_protocol(stdout, stderr, status, expected, binary=None):
    if stdout or type(status) is not int or status != 0:
        raise ValueError("unexpected Odin test stream or status")
    rows, banners, summaries = [], [], []
    headers = [
        "Starting test runner with 1 thread.",
        "The random seed sent to every test is: 73.",
        "Memory tracking is enabled. Tests will log their memory usage when complete.",
        "< Final Mem/ Total Mem> <  Peak Mem> (#Free/Alloc) :: [package.test_name]",
    ]
    for line in stderr.splitlines():
        if not line.strip():
            continue
        if binary and re.fullmatch(r"\d{4}-\d\d-\d\d [\d:.]+ " + re.escape(binary) +
                                   r"\[\d+:\d+\] Metal API Validation Enabled", line):
            banners.append(line)
        elif re.fullmatch(rf"Finished {len(expected)} tests in [\d.]+(?:ns|µs|ms|s)\. All tests were successful\.", line):
            summaries.append(line)
        elif line.startswith("[INFO ] --- [") and not summaries:
            body = line.split("] ", 2)[-1]
            if headers and body == headers[0]:
                headers.pop(0)
                continue
            m = re.fullmatch(r"<\s*0B/[^>]+> <[^>]+> \(\s*(\d+)/\s*\1\) :: (\w+\.\w+)", body)
            if headers or not m:
                raise ValueError(f"unexpected runner record {body}")
            rows.append(m[2])
        else:
            raise ValueError(f"unexpected Odin diagnostic {line}")
    if (headers or len(banners) != int(binary is not None) or len(summaries) != 1 or
            len(rows) != len(expected) or set(rows) != expected):
        raise ValueError(f"incomplete test protocol missing={expected-set(rows)} extra={set(rows)-expected}")


def run(destination):
    package = prepare(destination)
    names = expected_names(package)
    for mode in check_modes.modes():
        target = destination / ("private-" + mode)
        result = run_test_command(test_command(package, target, mode), destination, len(names))
        audit_protocol(result.stdout, result.stderr, result.returncode, names, target.name)
        verify_copy(destination)


if __name__ == "__main__":
    target = Path(sys.argv[1])
    if not target.is_absolute() or not target.parent.resolve().is_relative_to(raven_home.output_dir(ROOT)):
        raise ValueError("expected new directory under the Raven output directory")
    run(target)
