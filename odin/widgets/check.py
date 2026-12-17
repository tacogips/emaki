#!/usr/bin/env python3
"""Fail closed until the independent widget verification harness exists.

The workflow invokes this entry point with a fresh evidence directory. A
manifest must only be written after all required stages have actually passed.
"""
import os
from pathlib import Path
import sys


def main():
    value = os.environ.get("RIELA_WIDGET_EVIDENCE")
    if not value:
        print("FAIL: RIELA_WIDGET_EVIDENCE is required", file=sys.stderr)
        return 1
    path = Path(value)
    if not path.is_absolute() or path.is_symlink() or not path.is_dir():
        print("FAIL: evidence must be an existing absolute directory", file=sys.stderr)
        return 1
    try:
        nonempty = any(path.iterdir())
    except OSError as error:
        print(f"FAIL: cannot inspect evidence directory: {error}", file=sys.stderr)
        return 1
    if nonempty:
        print("FAIL: evidence directory must be empty", file=sys.stderr)
        return 1
    print("FAIL: widget verification is incomplete; no manifest was written", file=sys.stderr)
    print("A partial geometry proof exists, but the required complete Lean and vector evidence is missing.", file=sys.stderr)
    print("Missing: Quint, production replay, debug, speed, dependencies, native, mutations and benchmark evidence", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
