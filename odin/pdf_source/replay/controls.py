"""Corrupt both sides of the transition so the previous-state check alone cannot catch it."""
import json
from pathlib import Path
from subprocess import run
import sys


def exercise(exe, folder):
    cases = sorted(folder.glob('*_run.itf.json'))
    assert len(cases) >= 4
    checked = set()
    for case in cases:
        proc = run([exe, '--mutate', case], capture_output=True, timeout=30)
        assert proc.returncode == 0, (case.name, proc.stderr[-400:])
        trace = json.loads(case.read_bytes())
        states = trace['states']
        for i, row in enumerate(states):
            op = row['op']
            if op in checked or op not in ('acquire_text', 'acquire_images', 'render'):
                continue
            if row['s']['fail'] != 'none':
                continue
            row['s']['fail'] = 'invalid'
            if i+1 < len(states):
                states[i+1]['p']['fail'] = 'invalid'
            mutant = folder / f'bad-{op}.itf.json'
            mutant.write_text(json.dumps(trace))
            proc = run([exe, mutant], capture_output=True, timeout=30)
            assert proc.returncode in (1, 2), (case.name, op, i, proc.returncode, proc.stderr[-400:])
            row['s']['fail'] = 'none'
            if i+1 < len(states):
                states[i+1]['p']['fail'] = 'none'
            checked.add(op)
    assert checked == {'acquire_text', 'acquire_images', 'render'}, checked
    outline_mutants = exercise_outline(exe, folder, cases)
    print(f'Rejected {len(cases)} state corruptions, {len(checked)} invalid failure modes and {outline_mutants} outline expectation mutants')


def _inc(obj, key):
    # ITF encodes integers as {"#bigint": "<decimal>"}.
    obj[key] = {'#bigint': str(int(obj[key]['#bigint']) + 1)}


def _bump(state):
    _inc(state, 'orows')


def _status(state):
    state['result'] = 'work_limit'


def _rows(state):
    _inc(state['ol'], 'n')


def _title(state):
    state['ol']['first'] = 'Other'


def _unresolved(state):
    _inc(state['ol'], 'unres')


def _retained(state):
    state['ol']['held'] = False


OUTLINE_MUTATIONS = {
    'orows': _bump,
    'status': _status,
    'rows': _rows,
    'title': _title,
    'unresolved': _unresolved,
    'retained': _retained,
}


def exercise_outline(exe, folder, cases):
    """Corrupt one expected outline fact of a successful call at a time; each mutant must be
    rejected by the replay, which derives every fact from the real calls."""
    rejected = 0
    seen = set()
    for case in cases:
        original = case.read_bytes()
        states = json.loads(original)['states']
        for i, row in enumerate(states):
            if row['op'] != 'outline' or row['s']['result'] != 'ok' or not row['s']['ol']['held']:
                continue
            for name, change in OUTLINE_MUTATIONS.items():
                trace = json.loads(original)
                change(trace['states'][i]['s'])
                if i + 1 < len(trace['states']):
                    change(trace['states'][i + 1]['p'])
                mutant = folder / f'bad-outline-{name}.itf.json'
                mutant.write_text(json.dumps(trace))
                proc = run([exe, mutant], capture_output=True, timeout=30)
                assert proc.returncode in (1, 2), (case.name, name, i, proc.returncode, proc.stderr[-400:])
                seen.add(name)
                rejected += 1
            break
    assert seen == set(OUTLINE_MUTATIONS), seen
    return rejected


if __name__ == '__main__':
    exercise(Path(sys.argv[1]), Path(sys.argv[2]))
