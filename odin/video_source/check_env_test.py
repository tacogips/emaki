#!/usr/bin/env python3
"""Regression: the video gate keeps HOME/TMP isolated yet pins Raven's configured root."""
import importlib.util
import os
import shutil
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
import verify_vectors

ROOT = check.ROOT

# Configured placement as Raven reports it, resolved before any HOME change.
expected = Path(subprocess.check_output(
    [sys.executable, "-I", "-B", str(ROOT / "scripts/raven_build_paths.py"), "--project", str(ROOT), "--print-path"],
    text=True, cwd=ROOT, timeout=check_jobs.TIMEOUT).strip())
assert expected.is_absolute()
assert check.configured_raven_root() == expected.parent
assert expected.parent / expected.name == expected  # hashed <name>-<hash> directory is the child

# Run directory with spaces, private to this test (TMPDIR is honored by tempfile).
with tempfile.TemporaryDirectory(prefix="video env ") as scratch:
    scratch_root = Path(scratch).resolve()
    run = scratch_root / "run dir"
    run.mkdir()
    real_home = os.environ.get("HOME", "")
    env = check.environment(run)
    assert env["RAVEN_BUILD_ROOT"] == str(expected.parent)
    for key in ("HOME", "TMPDIR", "TMP", "TEMP"):
        assert Path(env[key]).is_relative_to(run), key
    for key in ("XDG_CACHE_HOME", "XDG_CONFIG_HOME"):
        assert Path(env[key]).is_relative_to(Path(env["HOME"])), key
    assert env["HOME"] != real_home
    lean = Path(env["RAVEN_TOOL_LEAN"])
    assert lean.parent not in [Path(entry).resolve() for entry in env["PATH"].split(os.pathsep)]
    # The child resolver, run with the isolated environment, agrees with the configured path.
    child = subprocess.check_output(
        [sys.executable, "-I", "-B", str(ROOT / "scripts/raven_build_paths.py"), "--project", str(ROOT), "--print-path"],
        text=True, cwd=ROOT, env=env, timeout=check_jobs.TIMEOUT).strip()
    assert child == str(expected), (child, expected)

    # Misplaced/invalid resolver output is rejected, not guessed.
    bad = scratch_root / "bad resolver.py"
    for body, label in (("print('relative/path')", "relative"), ("", "empty"), ("raise SystemExit(3)", "failure")):
        bad.write_text(body + "\n")
        try:
            check.configured_raven_root(bad)
        except ValueError:
            continue
        raise AssertionError(f"accepted {label} resolver output")

    # Lean's distribution supplies conflicting native tools. Test PATH as a
    # child build sees it, using a symlink to the raw bin and mise-style links.
    raw, filtered, native = (scratch_root / name for name in ("lean bin", "filtered", "native"))
    for directory in (raw, filtered, native):
        directory.mkdir()
    alias = scratch_root / "lean bin alias"
    alias.symlink_to(raw, target_is_directory=True)
    for name in ("lean", "lake", "clang", "cc", "ld", "ld64.lld"):
        (raw / name).write_text("#!/bin/sh\nexit 1\n")
        (raw / name).chmod(0o755)
    for name in ("lean", "lake"):
        (filtered / name).symlink_to(raw / name)
    for name in ("clang", "cc", "ld"):
        (native / name).write_text("#!/bin/sh\nexit 0\n")
        (native / name).chmod(0o755)
    base = dict(PATH=os.pathsep.join(map(str, (alias, filtered, native))), RAVEN_TOOL_LEAN=str(raw / "lean"))
    vectors_env = verify_vectors.environment(run, base)
    assert vectors_env["RAVEN_TOOL_LEAN"] == str(raw / "lean")
    for name in ("lean", "lake"):
        assert shutil.which(name, path=vectors_env["PATH"]) == str(filtered / name)
    for name in ("clang", "cc", "ld"):
        assert shutil.which(name, path=vectors_env["PATH"]) == str(native / name)
    assert shutil.which("ld64.lld", path=vectors_env["PATH"]) is None

print("PASS video environment isolation, configured Raven root and native tool resolution")
