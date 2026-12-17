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


def prepare_storage():
    """Configure .raven for checks that need a log before building the CLI."""
    import json
    try:
        result = subprocess.run(["mise", "run", "builds:prepare"], capture_output=True,
                                text=True, timeout=120)
        if result.returncode:
            raise ValueError(result.stderr or result.stdout or "storage setup failed")
        if not Path(".raven").is_dir():
            raise ValueError("storage setup did not prepare .raven")
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(json.dumps(dict(passed=False, error=str(error))))
        raise SystemExit(0)


def scratch_run():
    """Private mock data for route and evidence tests, without a Raven build."""
    from tempfile import TemporaryDirectory
    from odin_paths import build_dir
    return TemporaryDirectory(dir=build_dir(Path(__file__).resolve().parents[1]), prefix="run.")
