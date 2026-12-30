#!/usr/bin/env python3
"""Validate the workflow destination and run the integrated checks."""
import subprocess
import os
from pathlib import Path
import stat
import sys


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import raven_home
# Resolve the configured storage root only. Inspect every supplied component
# below it with lstat so a linked run or ancestor cannot redirect evidence.
def raven_output():
    return raven_home.output_dir(ROOT)



def evidence_directory(value):
    """Validate the destination before any stage may write evidence."""
    if not value or not os.path.isabs(value):
        raise ValueError("evidence destination must be an absolute path")
    if "\0" in value:
        raise ValueError("evidence destination must not contain NUL")
    parts = Path(value).parts
    if any(part in (".", "..") for part in value.split(os.sep)):
        raise ValueError("evidence destination must not contain traversal or aliases")
    path = Path(value)
    if str(path) != value or path == raven_output() or raven_output() not in path.parents:
        raise ValueError("evidence destination must be strictly under the Raven output directory")
    # Inspect every component, including ancestors, without following symlinks.
    current = Path(parts[0])
    for part in parts[1:]:
        current = current / part
        try:
            mode = current.lstat().st_mode
        except OSError as exc:
            raise ValueError(f"cannot inspect evidence destination: {exc}") from exc
        if stat.S_ISLNK(mode) or not stat.S_ISDIR(mode):
            raise ValueError("evidence destination components must be real directories")
    try:
        if any(path.iterdir()):
            raise ValueError("evidence destination must be empty")
    except OSError as exc:
        raise ValueError(f"cannot read evidence destination: {exc}") from exc
    return path


def main():
    from gates import verify
    try:
        verify(evidence_directory(os.environ.get("EMAKI_VIDEO_PASS_EVIDENCE")))
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
