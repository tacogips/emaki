#!/usr/bin/env python3
"""Check widget test files declare Odin's test build constraint before package."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent
PACKAGE = re.compile(r'^[ \t]*package[ \t]+\w+', re.MULTILINE)
TEST = re.compile(r'^[ \t]*#\+test[ \t]*$', re.MULTILINE)


def without_comments(source, mask_strings=False):
    """Mask comments and optionally literals, preserving lines and offsets."""
    result = list(source)
    depth = 0
    quote = None
    i = 0
    while i < len(source):
        pair = source[i:i + 2]
        if quote:
            if mask_strings and source[i] != '\n':
                result[i] = ' '
            if source[i] == '\\' and quote != '`':
                if mask_strings and i + 1 < len(source) and source[i + 1] != '\n':
                    result[i + 1] = ' '
                i += 2
            elif source[i] == quote:
                quote = None
                i += 1
            else:
                i += 1
        elif not depth and source[i] in ('"', "'", '`'):
            quote = source[i]
            if mask_strings:
                result[i] = ' '
            i += 1
        elif pair == '/*':
            depth += 1
            result[i:i + 2] = '  '
            i += 2
        elif depth and pair == '*/':
            depth -= 1
            result[i:i + 2] = '  '
            i += 2
        elif depth:
            if source[i] != '\n':
                result[i] = ' '
            i += 1
        elif pair == '//':
            end = source.find('\n', i)
            if end < 0:
                end = len(source)
            result[i:end] = ' ' * (end - i)
            i = end
        else:
            i += 1
    return ''.join(result)


def violation(source):
    source = without_comments(source, mask_strings=True)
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
