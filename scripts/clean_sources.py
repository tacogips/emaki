"""The Odin sources a clean binary was built from: relative paths and digests of a mirror tree."""
import hashlib
import os
from pathlib import Path


class SourcesDiffer(Exception):
    pass


def inventory(root, trees):
    """Every .odin file under the trees of root. Linked directories are not part of a mirror."""
    found = {}
    for tree in trees:
        for folder, _, names in os.walk(Path(root) / tree):
            for name in names:
                if name.endswith(".odin"):
                    path = Path(folder, name)
                    found[path.relative_to(root).as_posix()] = hashlib.sha256(path.read_bytes()).hexdigest()
    return found


def require_same(expected, actual, against):
    for path in sorted(expected.keys() | actual.keys()):
        if path not in actual:
            raise SourcesDiffer(f"missing from the copy, present in {against}: {path}")
        if path not in expected:
            raise SourcesDiffer(f"in the copy but not in {against}: {path}")
        if expected[path] != actual[path]:
            raise SourcesDiffer(f"copy differs from {against}: {path}")


def capture(mirror, production, trees):
    """The snapshot of a first copy, which must hold exactly the production sources."""
    snapshot = inventory(mirror, trees)
    if not snapshot:
        raise SourcesDiffer(f"no sources under {mirror}")
    require_same(inventory(production, trees), snapshot, "production")
    return snapshot


def verify(mirror, production, trees, snapshot):
    """The copy still is the snapshot, and the snapshot still is production."""
    actual = inventory(mirror, trees)
    require_same(snapshot, actual, "the build snapshot")
    require_same(inventory(production, trees), actual, "production")
