"""Compare canonical bytes, rejection offsets and messages with Rust."""
from subprocess import check_output, run
from reference import HERE, WORK, generate, dump, envelope
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402


def compare(wanted, actual):
    expected, got = wanted.split(b'\n'), actual.split(b'\n')
    assert len(expected) == len(got), (len(expected), len(got))
    for i, (left, right) in enumerate(zip(expected, got), 1):
        if left != right:
            pos = next((p for p, (a, b) in enumerate(zip(left, right)) if a != b),
                       min(len(left), len(right)))
            area = slice(max(0, pos-32), pos+72)
            raise AssertionError((i, pos, left[area], right[area]))


reference, source, expected = generate()
for mode in check_modes.modes():
    exe = WORK / f'odin-codec-{mode}'
    run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
    edited = check_output([exe, source, '--edit'])
    original = source.read_bytes().split(b'\n', 1)[0]+b'\n'
    compare(check_output([reference, '--edit'], input=original), edited)
    compare(edited, check_output([reference], input=edited[3:]))
    print(f'{mode}: live text insertion, arrow, undo, redo, save and reopen match Rust')
    result = check_output([exe, source])
    compare(expected.read_bytes(), result)
    good = [r for r in result.split(b'\n') if r.startswith(b'ok\t')]
    reopened = check_output([reference], input=b''.join(r[3:]+b'\n' for r in good))
    compare(b''.join(r+b'\n' for r in good), reopened)
    # Odin has an explicit number-token budget. Check the intentional
    # difference at the first out-of-budget byte, including unknown keys.
    base = dump(envelope()).encode()
    limits = WORK / 'limits.jsonl'
    probes = []
    for marker in (b'"panX":', b'"unknown":'):
        template = base if marker in base else b'{"unknown":1,' + base[1:]
        offset = template.index(marker) + len(marker)
        for n in (1025, 1500):
            oversized = template[:offset] + b'1.' + b'0'*(n-2) + template[offset+1:]
            probes.append((oversized, offset))
    limits.write_bytes(base+b'\n'+b''.join(row+b'\n' for row, _ in probes))
    assert check_output([reference], input=limits.read_bytes()).count(b'ok\t') == 5
    rejected = check_output([exe, limits]).split(b'\n')[1:-1]
    assert rejected == [f'error\t{offset}\tlimit exceeded'.encode() for _, offset in probes], rejected
    print(f'{mode}: exact in-budget codec match, Rust reopen, four explicit budget rejections')
