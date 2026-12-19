"""Audit the inventory and its local references. Never infer behavioral parity."""
from collections import Counter
from pathlib import Path
import re
import subprocess

from migration_sources import PINS, ROOT

ROW = re.compile(r"^- \[([ x])\] `([^`]+)`(.*)$")
LINK = re.compile(r"\[([^\]]+)\]\(([^)]+)\)")


def audit(text, expected, tracked):
    errors = []
    seen = Counter()
    checked = 0
    implementations = {p for p in tracked if p.startswith("odin/") and p.endswith(".odin")
                       and not p.endswith("_test.odin") and "/tests/" not in p}
    for number, line in enumerate(text.splitlines(), 1):
        if not line.startswith("- ["):
            continue
        row = ROW.fullmatch(line)
        if not row:
            errors.append(f"line {number}: malformed inventory entry")
            continue
        mark, name, notes = row.groups()
        seen[name] += 1
        links = LINK.findall(notes)
        for _, url in links:
            path = url.partition("#")[0]
            if path not in tracked and not (path.endswith("/") and any(p.startswith(path) for p in tracked)):
                errors.append(f"{name}: missing tracked evidence {url}")
        if mark == "x":
            checked += 1
            if not any("review" in label.lower() and path.endswith(".md") for label, path in links):
                errors.append(f"{name}: no review link")
            if not any("test" in label.lower() or "test" in path or "oracle" in path for label, path in links):
                errors.append(f"{name}: no test link")
            if not any(path in implementations or
                       (path.endswith("/") and any(p.startswith(path) for p in implementations))
                       for _, path in links):
                errors.append(f"{name}: no Odin implementation link")
    errors.extend(f"{name}: duplicate entry" for name, count in seen.items() if count > 1)
    errors.extend(f"{name}: absent from inventory" for name in sorted(expected - seen.keys()))
    errors.extend(f"{name}: absent from Rust tree" for name in sorted(seen.keys() - expected))
    if errors:
        raise ValueError("\n".join(errors))
    return checked


def paths(*args):
    return set(subprocess.check_output(["git", *args], cwd=ROOT).decode().split("\0")) - {""}


if __name__ == "__main__":
    text = (ROOT / "ODIN-PARITY.md").read_text()
    base = PINS["emaki"]
    if f"Baseline `{base}`" not in text:
        raise SystemExit("Inventory must name the pinned Emaki reference")
    expected = {p for p in paths("ls-tree", "-rz", "--name-only", base) if p.endswith(".rs")}
    tracked = paths("ls-files", "-z") - paths("ls-files", "-dz")
    try:
        checked = audit(text, expected, tracked)
    except ValueError as error:
        raise SystemExit(str(error))
    print(f"{len(expected)} Rust files indexed, {checked} marked reviewed, {len(expected)-checked} open")
