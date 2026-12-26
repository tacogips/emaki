"""The pinned Quint's Rust evaluator, taken from the configured offline cache.

Quint downloads a missing evaluator. A check instead resolves the one release its pinned Quint
runs, from QUINT_HOME or HOME/.quint, copies only that into a private QUINT_HOME and points its
Quint children there. A missing or unusable evaluator fails before anything is evaluated.

Usage: quint_evaluator.py DIR  (stages into DIR and prints it as the QUINT_HOME to export)
"""
import mmap
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

RELEASE = re.compile(rb"""QUINT_EVALUATOR_VERSION\s*=\s*["'](v\d+\.\d+\.\d+)["']""")


class EvaluatorError(ValueError):
    pass


def pinned_quint(cwd=None):
    """The Quint the checkout pins, as mise resolves it."""
    done = subprocess.run(["mise", "which", "quint"], cwd=cwd, capture_output=True, text=True,
                          stdin=subprocess.DEVNULL, timeout=1800)
    path = done.stdout.strip()
    if done.returncode or not Path(path).is_absolute() or not Path(path).is_file():
        raise EvaluatorError(f"cannot resolve the pinned quint: {done.stderr.strip()!r}")
    return path


def release(quint):
    """The evaluator release compiled into this Quint."""
    with open(quint, "rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as image:
        found = set(RELEASE.findall(image))
    if len(found) != 1:
        raise EvaluatorError(f"cannot derive one evaluator release from {quint}, found {sorted(found)}")
    return found.pop().decode()


def find(quint, env):
    """The cached evaluator of this Quint's release; other releases are never used."""
    configured = env.get("QUINT_HOME")
    if not configured and not env.get("HOME"):
        raise EvaluatorError("neither QUINT_HOME nor HOME names an evaluator cache")
    home = Path(configured) if configured else Path(env["HOME"]) / ".quint"
    path = home.resolve() / f"rust-evaluator-{release(quint)}" / "quint_evaluator"
    if not path.is_file() or not os.access(path, os.X_OK):
        raise EvaluatorError(f"missing executable Rust evaluator: {path} (checks do not download it)")
    return path


def stage(quint, env, directory):
    """Copy only the required evaluator into `directory` and return it as a QUINT_HOME."""
    return stage_found(find(quint, env), directory)


def stage_found(source, directory):
    """`stage` for a caller that keeps the path `find` returned: the cache is looked up once."""
    directory = Path(directory).resolve()
    target = directory / source.parent.name / source.name
    target.parent.mkdir(parents=True, exist_ok=True)
    if target != source:
        shutil.copy2(source, target)
    return directory


def main():
    try:
        print(stage(pinned_quint(), os.environ, sys.argv[1]))
    except EvaluatorError as err:
        raise SystemExit(str(err))


if __name__ == "__main__":
    main()
