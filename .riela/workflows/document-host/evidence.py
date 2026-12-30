"""Validate the final report against this invocation's command log."""
import hashlib
import json
import os
import stat
import re

GROUPS = {"lean", "vectors", "odin test", "example", "deps", "quint", "replay",
          "publication_replay", "interaction_replay", "mutations", "native_render", "allocation"}


INPUTS = ("odin", "vendor/gekko", "vendor/raven", "lean-odin", "scripts", "tests",
          ".agents/skills/odin-package-design", ".riela/workflows/document-host",
          ".gitmodules", "mise.toml")


def snapshot(root, paths=INPUTS):
    """Include uncommitted work and file replacements, even with identical bytes."""
    result = {}

    def visit(path):
        before = path.lstat()
        if stat.S_ISDIR(before.st_mode):
            for child in path.iterdir():
                if child.name not in {".git", ".raven", "__pycache__"}:
                    visit(child)
            return
        if stat.S_ISLNK(before.st_mode):
            # The Odin facade and Lean tools point into the vendor trees,
            # whose contents are included separately.
            data = os.fsencode(os.readlink(path))
        elif stat.S_ISREG(before.st_mode):
            data = path.read_bytes()
        else:
            raise ValueError(f"unexpected verification input {path}")
        if path.lstat().st_ctime_ns != before.st_ctime_ns:
            raise ValueError(f"input changed during snapshot {path}")
        result[str(path.relative_to(root))] = (before.st_ino, before.st_ctime_ns,
                                               hashlib.sha256(data).hexdigest())

    for name in paths:
        visit(root / name)
    return result


def unchanged(before, after):
    changed = sorted(key for key in before.keys() | after.keys()
                     if before.get(key) != after.get(key))
    if changed:
        raise ValueError("inputs changed during verification: " + ", ".join(changed[:10]))


def unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("duplicate manifest field")
    return fields


def audit(base, previous, transcript, *, modes=('none', 'speed'), controls=True):
    # A command can print arbitrary JSON during execution. Only the trailing
    # object emitted by check.py describes the whole run.
    end = transcript.rstrip()
    for start in reversed(list(re.finditer(r"(?m)^\{", end))):
        try:
            data = json.loads(end[start.start():], object_pairs_hook=unique_fields)
        except json.JSONDecodeError:
            continue
        break
    else:
        raise ValueError("missing final document-host manifest")
    if data.get("status") != "complete" or data.get("pending") != [] or data.get("skipped", []) != ([] if controls else ["mutations"]):
        raise ValueError("document-host verification incomplete")
    passed = data.get("passed")
    if not isinstance(passed, list) or not all(isinstance(g, str) for g in passed):
        raise ValueError("invalid passed groups")
    if not controls and "mutations" in passed:
        raise ValueError("skipped group reported as passed")
    required = GROUPS if controls else GROUPS - {"mutations"}
    missing = required.difference(passed)
    if len(set(passed)) != len(passed):
        raise ValueError("duplicate passed group")
    if missing:
        raise ValueError("missing groups " + ", ".join(sorted(missing)))
    # A duplicated debug transcript must not stand in for the optimized run.
    blocks = re.split(r"(?m)^\$ ", end)
    for model, count in (("input", 110), ("publication", 117), ("interaction", 104)):
        observed = {}
        for block in blocks:
            command, _, output = block.partition("\n")
            match = re.search(rf"/replay-clean-(none|speed) --model {model} (.+)$", command)
            if not match or not re.search(r"(?m)^Replayed ", output):
                continue
            summary = f"Replayed {count} traces (document_host_{model}) leaks=0 bad_frees=0"
            if (match[1] in observed or re.findall(r"(?m)^Replayed .*", output) != [summary]
                    or not re.search(r"(?m)^exit 0 \(expected 0\) in [\d.]+s \[end of command\]$", output)):
                raise ValueError("missing replay evidence for " + model)
            observed[match[1]] = match[2]
        if set(observed) != set(modes) or len(set(observed.values())) != 1:
            raise ValueError("missing replay evidence for " + model)
    paths = [p for p in base.glob("document-host-*/commands.log")
             if str(p) == data.get("log") and p.parent not in previous
             and not p.is_symlink() and not p.parent.is_symlink() and p.stat().st_nlink == 1]
    if len(paths) != 1 or paths[0].read_text().rstrip() != end:
        raise ValueError("expected a fresh commands.log matching this run")
    exits = re.findall(r"(?m)^exit (-?\d+) \(expected (nonzero|\d+)\) in [\d.]+s \[end of command\]$", end)
    if not exits or type(data.get("commands")) is not int or len(exits) != data["commands"]:
        raise ValueError("incomplete command transcript")
    for code, expected in exits:
        actual = int(code)
        if actual < 0 or (actual == 0 if expected == "nonzero" else actual != int(expected)):
            raise ValueError("unexpected command status " + code + " for " + expected)
    for mode in modes:
        if not re.search(rf"(?m)^tests -o:{mode}: [1-9]\d* tests; vectors ", end):
            raise ValueError("missing Odin test and vector results for " + mode)
