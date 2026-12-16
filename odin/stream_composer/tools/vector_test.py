#!/usr/bin/env python3
"""Generate Odin assertions from the Lean oracle's TSV, failing closed on drift."""
import argparse
from itertools import product
from pathlib import Path

SCHEMA = {
    'submit_gate': (12, 4), 'issue': (4, 4), 'live': (8, 4),
    'settle_submit': (4, 3), 'extent': (6, 4), 'split': (5, 3),
    'clamp_top': (6, 5), 'retire': (32, 6),
}

# The expected inputs are independent of the oracle output.  Counts and row
# numbers alone cannot detect an oracle that silently repeats a boundary case.
MAX64 = 2**64 - 1
LIMIT = (2**63 - 1) // 20
INPUTS = {
    'submit_gate': list(product((0, 1), (0, 1), (0, 1, MAX64))),
    'issue': [(n,) for n in (0, 1, MAX64 - 1, MAX64)],
    'live': list(product((0, 1), repeat=3)),
    'settle_submit': list(product((0, 1), repeat=2)),
    'extent': [(0, 0), (1, 2), (LIMIT - 1, 1), (LIMIT, 1), (1, LIMIT), (MAX64, MAX64)],
    'split': [(n,) for n in (0, 1, 2, 3, 2**32 - 1)],
    'clamp_top': [(0, 0, 0, 0), (7, 5, 9, 0), (2, 10, 3, 0),
                  (8, 10, 3, 0), (2, 10, 3, 1), (MAX64, MAX64, 0, 0)],
    'retire': list(product((0, 1), repeat=5)),
}

def boolean(n):
    if n not in (0, 1):
        raise ValueError('invalid boolean')
    return 'true' if n else 'false'

def assertion(name, v):
    n = lambda x: f'u64({x})'
    b = boolean
    if name == 'submit_gate':
        a, c, size, result = v
        if result not in range(3):
            raise ValueError('invalid gate')
        return f'submit_gate({b(a)}, {b(c)}, {n(size)}) == Gate({result})'
    if name == 'issue':
        a, ident, after, ok = v
        return f'proc() -> bool {{ id, after, ok := issue({n(a)}); return id == {n(ident)} && after == {n(after)} && ok == {b(ok)} }}()'
    if name == 'live':
        a, c, d, result = v
        return f'live({b(a)}, {b(c)}, {b(d)}) == {b(result)}'
    if name == 'settle_submit':
        a, c, result = v
        if result not in range(3):
            raise ValueError('invalid action')
        return f'settle_submit({b(a)}, {b(c)}) == Action({result})'
    if name == 'extent':
        a, c, points, ok = v
        return f'proc() -> bool {{ points, ok := extent({n(a)}, {n(c)}); return points == {n(points)} && ok == {b(ok)} }}()'
    if name == 'split':
        height, upper, lower = v
        if height > 2**32-1 or upper > 2**32-1 or lower > 2**32-1:
            raise ValueError('split overflow')
        return f'proc() -> bool {{ upper, lower := split(u32({height})); return upper == u32({upper}) && lower == u32({lower}) }}()'
    if name == 'clamp_top':
        want, total, viewport, follow, result = v
        return f'clamp_top({n(want)}, {n(total)}, {n(viewport)}, {b(follow)}) == {n(result)}'
    a, c, d, e, f, result = v
    if result not in range(3):
        raise ValueError('invalid release')
    return f'retire({b(a)}, {b(c)}, {b(d)}, {b(e)}, {b(f)}) == Release({result})'

def generate(source):
    counts = dict.fromkeys(SCHEMA, 0)
    lines = ['#+test', 'package decisions', 'import "core:testing"', '@(test)', 'test_lean_vectors :: proc(t: ^testing.T) {']
    for line in source.splitlines():
        fields = line.split('\t')
        name = fields[0]
        if name not in SCHEMA or len(fields) != SCHEMA[name][1] + 2:
            raise ValueError('unknown vector or wrong field count')
        nums = [int(x) for x in fields[1:]]
        if any(x < 0 or x > 2**64-1 for x in nums) or nums[0] != counts[name]:
            raise ValueError('invalid vector number or index')
        if counts[name] >= len(INPUTS[name]):
            raise ValueError('extra vector')
        inputs = INPUTS[name][counts[name]]
        if tuple(nums[1:1 + len(inputs)]) != inputs:
            raise ValueError(f'unexpected inputs for {name} {nums[0]}')
        counts[name] += 1
        lines.append(f'\ttesting.expect(t, {assertion(name, nums[1:])}, "{name} {nums[0]}")')
    if any(counts[k] != v[0] for k, v in SCHEMA.items()):
        raise ValueError(f'incomplete vectors: {counts}')
    return '\n'.join(lines + ['}', ''])

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('vectors', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    args.output.write_text(generate(args.vectors.read_text()))
