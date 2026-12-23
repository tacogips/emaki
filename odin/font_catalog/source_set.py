"""Hash the source inputs of the font catalog and rich layout checks.

The roots cover the checked packages, their tests and every local package they
import, so additions, deletions and edits during a run are all visible.
"""
import hashlib
import os
from pathlib import Path

ROOTS = ('odin', 'tests/font_catalog', 'tests/rich_layout_integration', 'vendor/gekko',
         'vendor/raven/quint-odin')
SUFFIXES = ('.odin', '.qnt', '.lean', '.py', '.metal')


def snapshot(base=Path('.')):
    found = {}
    for root in ROOTS:
        if not (base / root).is_dir():
            raise RuntimeError(f'missing source root: {root}')
        for directory, subdirs, names in os.walk(base / root, followlinks=True):
            subdirs[:] = [d for d in subdirs if not d.startswith('.') and d != '__pycache__']
            for name in names:
                path = Path(directory) / name
                if path.suffix in SUFFIXES:
                    found[path.relative_to(base).as_posix()] = hashlib.sha256(path.read_bytes()).hexdigest()
    return found


def require_unchanged(before, after):
    changed = sorted(p for p in before.keys() | after.keys() if before.get(p) != after.get(p))
    if changed:
        raise RuntimeError('sources changed during the run: ' + ', '.join(changed))
