"""Pin the Lean executable for a check without exposing its native tools."""
import os
from pathlib import Path
import subprocess


def from_mise(cwd, env, timeout):
    prefix = subprocess.check_output(
        ["mise", "where", "github:leanprover/lean4"],
        cwd=cwd, env=env, text=True, timeout=timeout,
    ).strip()
    return Path(prefix) / "bin" / ("lean.exe" if os.name == "nt" else "lean")


def pin(env, lean):
    """Use the real compiler for direct calls and Raven's kernel audits."""
    executable = Path(lean).resolve()
    if not Path(lean).is_absolute() or not executable.is_file() or not os.access(executable, os.X_OK):
        raise ValueError(f"missing executable pinned Lean compiler: {lean}")
    if "PATH" in env:
        # Keep mise's filtered lean/lake directory and the caller's native tools.
        # Remove the distribution's bin directory even if inherited via a symlink.
        env["PATH"] = os.pathsep.join(
            entry for entry in env["PATH"].split(os.pathsep)
            if Path(entry).resolve() != executable.parent
        )
    env["RAVEN_TOOL_LEAN"] = str(executable)
    return str(executable)
