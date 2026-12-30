"""Validate the exact source anchors used by deliberate fault controls."""
from pathlib import Path

import check_modes

ROOT = Path(__file__).resolve().parents[1]


class AnchorError(Exception):
    """At least one fault control no longer matches its source."""


def anchors(table, root=ROOT):
    root = Path(root)
    sources = {}
    names = set()
    failures = []
    count = 0
    for name, file, text, *counts in table:
        count += 1
        expected = counts[0] if counts else 1
        prefix = f"fault control {name}: "
        if name in names:
            failures.append(prefix + "duplicate name")
        names.add(name)
        if not text or expected < 1:
            failures.append(prefix + "empty text or nonpositive count")
            continue
        path = root / file
        if path not in sources:
            try:
                sources[path] = path.read_text()
            except OSError as error:
                sources[path] = error
        source = sources[path]
        if isinstance(source, OSError):
            failures.append(prefix + f"cannot read {file}: {source.strerror}")
            continue
        found = source.count(text)
        if found != expected:
            failures.append(prefix + f"text occurs {found} times in {file}, expected {expected}")
    if not count:
        failures.append("fault control table is empty")
    if failures:
        raise AnchorError("\n".join(failures))
    return count


def wanted(task, table, root=ROOT, *, report=None):
    count = anchors(table, root)
    enabled = check_modes.controls()
    if not enabled:
        notice = (f"{task}: {count} fault controls left out; run them with "
                  f"{check_modes.CONTROLS_ENV}=1 mise run {task}")
        if report is None:
            print(notice, flush=True)
        else:
            report(notice)
    return enabled
