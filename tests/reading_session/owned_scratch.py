"""Owned, self-cleaning scratch for verification runners.

A runner creates exactly one run.XXXXXXXX directory under the checkout's
hashed Odin build root, points the disposable Raven project's build root at a
private subdirectory of it, and removes only that run on exit. Cleanup is
verified: a failure to remove the run is reported to the caller, which must
fail verification and withhold its manifest.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
import re


def build_root(repo: Path) -> Path:
    out = subprocess.run(
        [sys.executable, "-B", str(repo / "scripts" / "odin_paths.py")],
        stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60, check=True)
    root = Path(out.stdout.strip())
    if not root.is_absolute() or not root.is_dir():
        raise ValueError("missing checkout-specific build directory")
    return root.resolve()


def make_run(repo: Path) -> Path:
    """Create run.XXXXXXXX in the build root (or in $TMPDIR when that is a
    private directory inside the build root). Never escapes to a bare /tmp."""
    root = build_root(repo)
    try:
        return Path(tempfile.mkdtemp(prefix="run.", dir=root)).resolve()
    except OSError:
        tmpdir = Path(os.environ.get("TMPDIR") or tempfile.gettempdir()).resolve()
        if not tmpdir.is_relative_to(root):
            raise
        return Path(tempfile.mkdtemp(prefix="run.", dir=tmpdir)).resolve()


def raven_env(run: Path, name: str = "raven-build") -> dict[str, str]:
    """Environment for subprocesses of the isolated project only."""
    private = run / name
    private.mkdir(mode=0o700, exist_ok=True)
    return {"RAVEN_BUILD_ROOT": str(private)}


def link_problem(proj: Path, run: Path, name: str = "raven-build") -> str | None:
    """Accept direct output or an older link into the owned Raven root."""
    link = proj / ".raven"
    if not link.is_symlink() and not link.exists():
        private = run / name
        if private.is_dir() and any(
            item.is_dir() and not item.is_symlink()
            and re.fullmatch(re.escape(proj.resolve().name) + r"-[0-9a-f]{16}", item.name)
            for item in private.iterdir()
        ):
            return None
        return "isolated project has no output directory under the owned scratch"
    target = link.resolve()
    if not target.is_relative_to((run / name).resolve()):
        return "isolated project the Raven output directory does not resolve under the owned scratch"
    return None


def remove_run(run: Path | None, root: Path) -> str | None:
    """Remove only an owned run.* directory directly inside root. Returns an
    error description, or None once the directory verifiably no longer exists."""
    if run is None:
        return None
    try:
        if not run.name.startswith("run.") or run.is_symlink():
            return "refusing to remove a directory that is not an owned run"
        real = run.resolve()
        if real.parent != root.resolve() and not real.is_relative_to(root.resolve()):
            return "refusing to remove a directory outside the build root"
        if real == root.resolve():
            return "refusing to remove the build root"
        if not real.exists():
            return None
        errors: list[str] = []
        shutil.rmtree(real, onerror=lambda f, p, e: errors.append(type(e[1]).__name__))
        if errors or real.exists():
            return f"scratch cleanup failed ({len(errors)} errors)"
    except OSError as exc:
        return f"scratch cleanup failed ({type(exc).__name__})"
    return None
