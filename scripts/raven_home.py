"""Locate Raven and ask it for the output directory of a checkout."""

import os
from pathlib import Path
import shutil
import subprocess

from check_jobs import TIMEOUT

ROOT = Path(__file__).resolve().parents[1]


def raven(checkout=ROOT):
    for candidate in (Path(checkout) / "bin/raven", ROOT / "bin/raven"):
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return candidate.resolve()
    installed = shutil.which("raven")
    if installed:
        return Path(installed).resolve()
    raise ValueError("raven not found; run mise run build:cli")


def _directory(command, checkout, env, *, create=False, resolve=True):
    checkout = Path(checkout).resolve()
    try:
        result = subprocess.run(
            [raven(checkout), *command, "--project", checkout],
            env=env, capture_output=True, text=True, timeout=TIMEOUT,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ValueError(str(error)) from error
    if result.returncode:
        raise ValueError(result.stderr.strip() or f"raven exited {result.returncode}")
    lines = result.stdout.splitlines()
    if len(lines) != 1 or not Path(lines[0]).is_absolute():
        raise ValueError(f"raven did not print one absolute path: {result.stdout!r}")
    directory = Path(lines[0])
    if resolve:
        directory = directory.resolve()
    if create and not directory.is_dir():
        raise ValueError(f"raven output is not a directory: {directory}")
    return directory


def output_dir(checkout=ROOT, env=None):
    return _directory(("home", "--create"), checkout, env, create=True)


def active_dir(checkout=ROOT, env=None):
    return _directory(("home",), checkout, env)


def configured_dir(checkout=ROOT, env=None):
    return _directory(("builds", "path"), checkout, env, resolve=False)
