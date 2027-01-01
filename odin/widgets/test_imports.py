#!/usr/bin/env python3
"""Audit direct imports in the two production widget packages."""
from pathlib import Path
import re
import sys

from test_directives import without_comments

ROOT = Path(__file__).resolve().parent
IMPORT = re.compile(r'^[ \t]*import[ \t]+(?:[A-Za-z_][A-Za-z_0-9]*[ \t]+)?"([^"\n]+)"[ \t]*$', re.MULTILINE)
IMPORT_LINE = re.compile(r'^[ \t]*import\b', re.MULTILINE)
ALLOWED = {
    '.': {'../gekko/ui', '../controls'},
    'paint': {'..', '../../controls', '../../controls/measure', '../../decor', '../../gekko/text', '../../gekko/shapes',
              '../../gekko/atlas', '../../gekko/gpu'},
}


def violations(package, source):
    source = without_comments(source)
    # Discover declarations with literals masked, then parse the original
    # line so an import-looking line inside a raw string cannot become one.
    declarations = list(IMPORT_LINE.finditer(without_comments(source, mask_strings=True)))
    errors = []
    for declaration in declarations:
        match = IMPORT.match(source, declaration.start())
        if match is None:
            errors.append('unrecognized import syntax')
            continue
        path = match.group(1)
        if not (path.startswith('core:') or path.startswith('base:') or path in ALLOWED[package]):
            errors.append('forbidden import ' + path)
    return errors


def main():
    failures = []
    for package in ALLOWED:
        directory = ROOT if package == '.' else ROOT / package
        files = sorted(p for p in directory.glob('*.odin') if not p.name.endswith('_test.odin'))
        if not files:
            failures.append(f'{package}: no production files')
        for path in files:
            failures.extend(f'{path.relative_to(ROOT)}: {error}'
                            for error in violations(package, path.read_text(encoding='utf-8')))
    for failure in failures:
        print('FAIL: ' + failure, file=sys.stderr)
    if failures:
        return 1
    print('Widget production direct import audit passed')
    return 0


if __name__ == '__main__':
    sys.exit(main())
