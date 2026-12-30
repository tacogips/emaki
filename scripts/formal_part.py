"""Check that a standalone task's Lean proof is covered by the formal suite."""
import json
from pathlib import Path
import re
import sys
import tomllib

ROOT = Path(__file__).resolve().parents[1]


def proved(path, *, report=None):
    source = (ROOT / path).resolve()
    if not source.is_relative_to(ROOT) or not source.is_file():
        raise ValueError(f"missing formal proof: {path}")
    relative = source.relative_to(ROOT)
    config = json.loads((ROOT / "raven.json").read_text())
    if any(relative.is_relative_to(skip) for skip in config.get("skip", [])):
        raise ValueError(f"proof is skipped in raven.json: {path}")
    if not re.search(r"(?m)^\s*(?:private\s+)?theorem\s+", source.read_text()):
        raise ValueError(f"file contains no theorem: {path}")
    tasks = tomllib.loads((ROOT / "mise.toml").read_text())["tasks"]
    if "verify:formal" not in tasks.get("test", {}).get("depends", []):
        raise ValueError("test must depend on verify:formal")
    notice = f"{relative}: proved by verify:formal; alone: bin/raven lean prove {relative}"
    if report is None:
        print(notice, flush=True)
    else:
        report(notice)


if __name__ == "__main__":
    proved(sys.argv[1])
