"""Ensure the real ITF consumer detects single-field divergences."""
from copy import deepcopy
import json
from pathlib import Path
from subprocess import run
import sys

def cases(rows):
    for key in ('cfg_n', 'cfg_b'):
        yield key, 1, lambda row: row.update({key: {'#bigint': '99'}})
    yield 'srcs', 1, lambda row: row['srcs'].__setitem__(0, {'#bigint': '2'})
    for key in ('alive', 'vis'):
        yield key, 0, lambda row: row['cons'][0].update({key: False})
    painted = next(i for i, row in enumerate(rows) if row['op'] == 'paint')
    yield 'painted', painted, lambda row: row.update(painted={'#set': []})
    discard = next(i for i, row in enumerate(rows) if row['op'] == 'discard')
    yield 'retirement reason', discard, lambda row: row.update(
        gone=row['discarded'], discarded={'#set': []})
    yield 'live bytes', painted, lambda row: row.update(live={'#bigint': '99'})

def main(directory):
    exe = directory / 'replay'
    fixture = directory / 'close_run.itf.json'
    trace = json.loads(fixture.read_text())
    run([exe, fixture], check=True)
    out = directory / 'mutated.itf.json'
    missed = []
    for label, i, mutate in cases(trace['states']):
        copy = deepcopy(trace)
        mutate(copy['states'][i])
        if trace == copy:
            raise AssertionError(f'No mutation for {label}')
        out.write_text(json.dumps(copy))
        result = run([exe, out], capture_output=True, text=True)
        if not result.returncode:
            missed.append(label)
        elif result.returncode != 1 or f'step {i} action' not in result.stdout + result.stderr:
            raise AssertionError((label, result.returncode, result.stdout, result.stderr))
    if missed:
        raise AssertionError(f'Accepted divergent traces for {missed}')
    print('All cache replay mutations rejected')

if __name__ == '__main__':
    main(Path(sys.argv[1]))
