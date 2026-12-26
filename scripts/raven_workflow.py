"""Prepare verification storage before any Riela command opens its first log."""
import os
from pathlib import Path
import signal
import subprocess
import time

import check_jobs

# Seconds between SIGTERM and SIGKILL of expired or interrupted work.
GRACE = 10
# The real class: run_bounded substitutes its own for the length of one call.
Popen = subprocess.Popen
terminated = False


def groups_of(child):
    """Process groups of a child and its descendants; only its own group if they cannot be listed.

    A tool such as `mise run` gives each task a group of its own, so one group is not the tree."""
    found = {child}
    try:
        with Popen(["ps", "-A", "-o", "pid=,ppid=,pgid="], stdout=subprocess.PIPE, text=True) as listing:
            try:
                rows = listing.communicate(timeout=60)[0]
            except BaseException:
                listing.kill()
                raise
        if listing.returncode:
            return found
        below = {}
        for pid, parent, group in (map(int, row.split()) for row in rows.splitlines()):
            below.setdefault(parent, []).append((pid, group))
    except (OSError, ValueError, subprocess.SubprocessError):
        return found
    pending = [child]
    while pending:
        for pid, group in below.pop(pending.pop(), []):
            found.add(group)
            pending.append(pid)
    return found - {os.getpgrp()}


def signal_group(group, number):
    """False when the group has nothing left to signal (macOS says EPERM for zombies only)."""
    try:
        os.killpg(group, number)
    except (ProcessLookupError, PermissionError):
        return False
    return True


def end_tree(child, grace):
    """Terminate, then kill, and reap a child that leads its own group, with its descendants.

    SIGTERM comes first so that a nested run_bounded, or mise, can end groups of its own."""
    groups = {child.pid}
    try:
        # Listed while the child still holds its descendants.
        groups = groups_of(child.pid) | groups
        for group in groups:
            signal_group(group, signal.SIGTERM)
        deadline = time.monotonic() + grace
        while time.monotonic() < deadline:
            child.poll()  # an unreaped leader keeps its group
            if not any([signal_group(group, 0) for group in groups]):
                break
            time.sleep(0.05)
    finally:
        for group in groups:
            signal_group(group, signal.SIGKILL)
        child.wait()


class Owned(Popen):
    """subprocess.run calls kill() on expiry or any other exception, before it reaps the child."""

    def __init__(self, *args, **options):
        super().__init__(*args, start_new_session=True, **options)

    def kill(self):
        # A forwarded SIGTERM leaves the outer run half its grace to see this one finish.
        end_tree(self, GRACE / 2 if terminated else GRACE)


def terminate(number, frame):
    global terminated
    terminated = True
    raise SystemExit(128 + number)


def run_bounded(command, *, timeout, **options):
    """subprocess.run whose expiry, interrupt or SIGTERM ends the command's whole tree.

    Only for a single-threaded caller. The command gets its own session, so it reads no terminal."""
    options.setdefault("stdin", subprocess.DEVNULL)
    handler = signal.signal(signal.SIGTERM, terminate)
    original, subprocess.Popen = subprocess.Popen, Owned
    try:
        # Looked up at call time: a test that replaces subprocess.run starts no process.
        return subprocess.run(command, timeout=timeout, **options)
    finally:
        subprocess.Popen = original
        signal.signal(signal.SIGTERM, handler)


def prepare_raven(timeout=6500):
    timeout = max(timeout, check_jobs.TIMEOUT)
    env = dict(os.environ, MISE_JOBS="1")
    build = ["mise", "run", "build:port-raven"]
    result = run_bounded(build, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         text=True, timeout=timeout)
    if result.returncode:
        raise ValueError(result.stdout or "Raven build failed")
    home = run_bounded([".raven/raven", "home"], env=env, capture_output=True,
                       text=True, timeout=check_jobs.TIMEOUT)
    lines = (home.stdout or "").splitlines()
    if home.returncode or len(lines) != 1 or not Path(lines[0]).is_absolute():
        raise ValueError(home.stderr or "invalid Raven home")
    base = Path(lines[0]).resolve(strict=True)
    if not base.is_dir():
        raise ValueError("Raven home is not a directory")
    return base, result.stdout or ""


def prepare_storage():
    """Configure .raven for checks that need a log before building the CLI."""
    import json
    try:
        result = run_bounded(["mise", "run", "builds:prepare"], capture_output=True,
                             text=True, timeout=check_jobs.TIMEOUT)
        if result.returncode:
            raise ValueError(result.stderr or result.stdout or "storage setup failed")
        if not Path(".raven").is_dir():
            raise ValueError("storage setup did not prepare .raven")
    except subprocess.TimeoutExpired as error:
        print(json.dumps(dict(passed=False, incomplete=str(error))))
        raise SystemExit(0)
    except (OSError, ValueError) as error:
        print(json.dumps(dict(passed=False, error=str(error))))
        raise SystemExit(0)


def scratch_run():
    """Private mock data for route and evidence tests, without a Raven build."""
    from tempfile import TemporaryDirectory
    from odin_paths import build_dir
    return TemporaryDirectory(dir=build_dir(Path(__file__).resolve().parents[1]), prefix="run.")
