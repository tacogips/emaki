"""Worker budget and test binaries of a check that runs its own jobs."""
from contextlib import ExitStack, contextmanager
import fcntl
import os
from pathlib import Path
import subprocess
import threading
import time

from odin_paths import build_dir, in_checkout

LIMIT = 2
TIMEOUT = 1800
UNITS = os.cpu_count() or 1
ROOT = Path(__file__).resolve().parents[1]
_held = threading.local()


@contextmanager
def limited(units=1):
    """Reserve compiler and test capacity across processes and threads."""
    if type(units) is not int or not 1 <= units <= UNITS:
        raise ValueError(f"units must be between 1 and {UNITS}")
    if getattr(_held, "active", False):
        raise RuntimeError("nested job limit")
    directory = build_dir(ROOT) / "limit"
    directory.mkdir(exist_ok=True)
    with ExitStack() as locks:
        with (directory / "queue.lock").open("a") as queue:
            fcntl.flock(queue, fcntl.LOCK_EX)
            available = list(range(UNITS))
            remaining = units
            while remaining:
                for index in available[:]:
                    with (directory / str(index)).open("a") as candidate:
                        try:
                            fcntl.flock(candidate, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        except BlockingIOError:
                            continue
                        # The duplicated descriptor keeps the same lock after candidate closes.
                        locks.callback(os.close, os.dup(candidate.fileno()))
                    available.remove(index)
                    remaining -= 1
                    if not remaining:
                        break
                if remaining:
                    time.sleep(0.05)
        _held.active = True
        try:
            yield
        finally:
            _held.active = False


def command_units(argv):
    """Charge an unconstrained Odin compiler half the shared capacity."""
    args = tuple(map(str, argv))
    for index, arg in enumerate(args[:-1]):
        if Path(arg).name == "odin" and args[index + 1] in ("build", "test", "run"):
            return 1 if "-thread-count:1" in args else max(1, UNITS // 2)
    return 1


def run_limited(argv, units=1, **options):
    with limited(units):
        return subprocess.run(argv, **options)



def workers():
    """At most LIMIT jobs at once, and no more than the caller's MISE_JOBS."""
    value = os.environ.get("MISE_JOBS", "")
    return min(LIMIT, int(value)) if value.isdigit() and int(value) > 0 else LIMIT


def test_binary(package, binary, tests, flags, *, keep=False, **options):
    """Compile the package once with one thread, then select the tests when the binary runs.

    Returns the exit code and the combined output as text. A failed build does not run."""
    options = dict(options, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                   text=True, errors="replace", timeout=TIMEOUT)
    selected = ["-tests:" + ",".join(tests)] if tests else []
    cwd = Path(options.get("cwd") or Path.cwd())
    collections = [flag.split("=", 1)[1] for flag in flags
                   if flag.startswith("-collection:") and "=" in flag]
    env = options.get("env")
    if env is None:
        env = os.environ
    if (not keep and env.get("CHECK_ODIN_DIRECT") != "1"
            and all(in_checkout(cwd / path, ROOT) for path in (package, *collections))):
        seed_prefix = "-define:ODIN_TEST_RANDOM_SEED="
        compiler_flags = [flag for flag in flags if not flag.startswith(seed_prefix)]
        runtime_seed = ["-seed:" + flag.removeprefix(seed_prefix) for flag in flags
                        if flag.startswith(seed_prefix)]
        result = run_limited([ROOT / "bin/raven", "builds", "odin", "test", str(package),
                              "-thread-count:1", *compiler_flags, "--", "-threads:1",
                              *selected, *runtime_seed], units=max(1, UNITS // 2), **options)
        return result.returncode, result.stdout
    build = run_limited(["odin", "build", str(package), "-build-mode:test", "-thread-count:1", *flags,
                            "-define:ODIN_TEST_THREADS=1", f"-out:{binary}"], **options)
    if build.returncode:
        return build.returncode, build.stdout
    run = run_limited([str(binary), *selected], **options)
    return run.returncode, build.stdout + run.stdout
