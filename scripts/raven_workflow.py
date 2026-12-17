"""Prepare verification storage before any Riela command opens its first log."""
import os
from pathlib import Path
import subprocess


def prepare_raven(timeout=6500):
    env = dict(os.environ, MISE_JOBS="1")
    build = ["mise", "run", "build:port-raven"]
    result = subprocess.run(build, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, timeout=timeout)
    if result.returncode:
        raise ValueError(result.stdout or "Raven build failed")
    home = subprocess.run([".raven/raven", "home"], env=env, capture_output=True,
                          text=True, timeout=30)
    lines = (home.stdout or "").splitlines()
    if home.returncode or len(lines) != 1 or not Path(lines[0]).is_absolute():
        raise ValueError(home.stderr or "invalid Raven home")
    base = Path(lines[0]).resolve(strict=True)
    if not base.is_dir():
        raise ValueError("Raven home is not a directory")
    return base, result.stdout or ""
