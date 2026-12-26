"""Worker budget and test binaries of a check that runs its own jobs."""
import os
import subprocess

LIMIT = 2
TIMEOUT = 1800


def workers():
    """At most LIMIT jobs at once, and no more than the caller's MISE_JOBS."""
    value = os.environ.get("MISE_JOBS", "")
    return min(LIMIT, int(value)) if value.isdigit() and int(value) > 0 else LIMIT


def test_binary(package, binary, tests, flags, **options):
    """Compile the package once with one thread, then select the tests when the binary runs.

    Returns the exit code and the combined output as text. A failed build does not run."""
    options = dict(options, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                   text=True, errors="replace", timeout=TIMEOUT)
    build = subprocess.run(["odin", "build", str(package), "-build-mode:test", "-thread-count:1", *flags,
                            "-define:ODIN_TEST_THREADS=1", f"-out:{binary}"], **options)
    if build.returncode:
        return build.returncode, build.stdout
    run = subprocess.run([str(binary), *(["-tests:" + ",".join(tests)] if tests else [])], **options)
    return run.returncode, build.stdout + run.stdout
