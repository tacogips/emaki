#!/usr/bin/env python3
"""Regression: the video gate keeps HOME/TMP isolated yet pins Raven's configured root."""
import importlib.util
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parents[1] / "scripts"))
import check_jobs  # noqa: E402
spec = importlib.util.spec_from_file_location("video_source_check", HERE / "check.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)
ROOT = check.ROOT

# Configured placement as Raven reports it, resolved before any HOME change.
expected = Path(subprocess.check_output(
    [sys.executable, "-I", "-B", str(ROOT / "vendor/raven/cli/build_paths.py"), "--project", str(ROOT), "--print-path"],
    text=True, cwd=ROOT, timeout=check_jobs.TIMEOUT).strip())
assert expected.is_absolute()
assert check.configured_raven_root() == expected.parent
assert expected.parent / expected.name == expected  # hashed <name>-<hash> directory is the child

# Run directory with spaces, private to this test (TMPDIR is honored by tempfile).
with tempfile.TemporaryDirectory(prefix="video env ") as scratch:
    run = Path(scratch).resolve() / "run dir"
    run.mkdir()
    real_home = os.environ.get("HOME", "")
    env = check.environment(run)
    assert env["RAVEN_BUILD_ROOT"] == str(expected.parent)
    for key in ("HOME", "TMPDIR", "TMP", "TEMP"):
        assert Path(env[key]).is_relative_to(run), key
    for key in ("XDG_CACHE_HOME", "XDG_CONFIG_HOME"):
        assert Path(env[key]).is_relative_to(Path(env["HOME"])), key
    assert env["HOME"] != real_home
    # The child resolver, run with the isolated environment, agrees with the configured path.
    child = subprocess.check_output(
        [sys.executable, "-I", "-B", str(ROOT / "vendor/raven/cli/build_paths.py"), "--project", str(ROOT), "--print-path"],
        text=True, cwd=ROOT, env=env, timeout=check_jobs.TIMEOUT).strip()
    assert child == str(expected), (child, expected)

    # Misplaced/invalid resolver output is rejected, not guessed.
    bad = Path(scratch) / "bad resolver.py"
    for body, label in (("print('relative/path')", "relative"), ("", "empty"), ("raise SystemExit(3)", "failure")):
        bad.write_text(body + "\n")
        try:
            check.configured_raven_root(bad)
        except ValueError:
            continue
        raise AssertionError(f"accepted {label} resolver output")

print("PASS video environment isolation and configured Raven root")
