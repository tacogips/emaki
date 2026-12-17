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

def check_withdrawal(directory, name, step, key, fields):
    """Check the recorded effect of withdrawal against the real cache replay."""
    exe = directory / 'replay'
    source = directory / (name + '_run.itf.json')
    probe = directory / (name + '-probe.json')
    original = source.read_bytes()
    trace = json.loads(original)
    row = trace['states'][step]
    if row['op'] != 'withdraw_demand' or len(row[key]['#set']) != 1:
        raise AssertionError(f'{name} no longer witnesses withdrawal of {key}')
    row[key] = {'#set': []}
    changed = json.dumps(trace).encode()
    for stage, data in [('pristine', original), ('tamper', changed), ('restored', original)]:
        probe.write_bytes(data)
        result = run([exe, probe], capture_output=True, text=True, timeout=60)
        lines = [line.strip() for line in (result.stdout + result.stderr).splitlines()]
        if stage == 'tamper':
            valid = (
                result.returncode == 1 and len(lines) == 5 + len(fields)
                and lines[0] == f'{probe} step {step} action withdraw_demand kind STATE_MISMATCH'
                and lines[1] == f'trace: source=odin/pdf_cache/cache.qnt state_index={step}'
                and lines[2].startswith('action: Action{op = "withdraw_demand",')
                and lines[3] == 'detail: implementation state differs from the model'
                and lines[4:-1] == fields
                and lines[-1] == f'replay: {exe} {probe}'
            )
        else:
            valid = result.returncode == 0 and lines == ['Replayed 1 traces (pdf_cache) leaks=0 bad_frees=0']
        if not valid or probe.read_bytes() != data or source.read_bytes() != original:
            raise AssertionError((name, stage, result.returncode, lines))
    print(f'{name} verified {key} mismatch at step {step} and clean restoration')


def main(directory):
    exe = directory / 'replay'
    observation = 'Observation{lookup = "%s", generation = 0, age = 0, bytes = 0, painted = false}'
    check_withdrawal(directory, 'shared_deferred', 6, 'deferred', [
        'field deferred: expected 0 actual 1',
        'field key[0]: expected %s actual %s' % (observation % 'Missing', observation % 'Deferred'),
    ])
    check_withdrawal(directory, 'pending_cancel', 4, 'cancelled',
                     ['field cancelled: expected [] actual [3]'])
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
