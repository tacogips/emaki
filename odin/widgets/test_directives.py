#!/usr/bin/env python3
"""Check widget test files declare Odin's test build constraint before package."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent
PACKAGE = re.compile(r'^\s*package\s+\w+', re.MULTILINE)
TEST = re.compile(r'^\s*#\+test\s*$', re.MULTILINE)


def violation(source):
    package = PACKAGE.search(source)
    directive = TEST.search(source)
    return package is None or directive is None or directive.start() >= package.start()


def main():
    files = sorted(ROOT.rglob('*_test.odin'))
    if not files:
        print('FAIL: no widget test files found', file=sys.stderr)
        return 1
    bad = [path.relative_to(ROOT) for path in files if violation(path.read_text(encoding='utf-8'))]
    if bad:
        for path in bad:
            print(f'FAIL: {path}: missing #+test before package', file=sys.stderr)
        return 1
    print(f'Widget test files with #+test before package: {len(files)}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
