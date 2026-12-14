"""Require two independent counter mutations to reach the native field comparison."""
from copy import deepcopy
import json
from pathlib import Path
from subprocess import run, PIPE, STDOUT
import sys

runner = Path(sys.argv[1])
folder = Path(sys.argv[2])
source = json.loads((folder / 'reverse_completion_run.itf.json').read_text())
for field in ('ack', 'inc'):
    mutated = deepcopy(source)
    for step, row in enumerate(mutated['states']):
        st = row['st']
        value = st['ack'] if field == 'ack' else st['slots'][0]['inc']
        if int(value['#bigint']) > 0:
            value['#bigint'] = '0'
            break
    else:
        raise RuntimeError(f'No live {field} value in the reverse completion trace')
    path = folder / f'mutated-{field}.itf.json'
    path.write_text(json.dumps(mutated))
    proc = run([runner, path], stdout=PIPE, stderr=STDOUT, text=True, timeout=15)
    if (proc.returncode <= 0 or f'state_index={step}' not in proc.stdout
            or not any('field ' in line and field in line for line in proc.stdout.splitlines())):
        raise RuntimeError(f'Expected {field} divergence at step {step}, got {proc.stdout}')
    print(f'Detected changed {field} at step {step}')
