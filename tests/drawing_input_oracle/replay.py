"""Require the seeded model run to exercise the real input lifecycle."""
from pathlib import Path
import os
import re
from subprocess import run, PIPE, STDOUT
import sys

result = run(['.raven/raven', 'quint', 'test', 'odin/drawing_input/input.qnt',
              'safe', '100', '60', '12345'],
             env=dict(os.environ, RAVEN_RUNNER='odin/drawing_input/replay'),
             text=True, stdout=PIPE, stderr=STDOUT)
print(result.stdout, end='', flush=True)
result.check_returncode()
match = re.search(r'^ITF directory (\.raven/traces\.\d+) ', result.stdout, re.MULTILINE)
if not match:
    raise RuntimeError('Raven did not identify the current replay directory')
traces = Path(match[1])
if len(list(traces.glob('*.itf.json'))) != 100:
    raise RuntimeError(f'Incomplete input coverage in {traces}')
run([sys.executable, '-I', 'odin/drawing_input/coverage.py', traces], check=True)
