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
    print(f'Rejected {len(cases)} state corruptions and {len(checked)} invalid failure modes')


if __name__ == '__main__':
    exercise(Path(sys.argv[1]), Path(sys.argv[2]))
