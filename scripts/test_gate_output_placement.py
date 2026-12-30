"""Controls for durable evidence and Raven-owned gate scratch placement."""
import ast
import json
import os
from pathlib import Path
from unittest.mock import patch

import checkout_simulation as simulation

import raven_home

ROOT = Path(__file__).resolve().parents[1]


def check_child(source):
    tree = ast.parse(source)
    assignments = {target.id: node.value for node in tree.body
                   if isinstance(node, ast.Assign) for target in node.targets
                   if isinstance(target, ast.Name)}
    def matches(name, expression):
        assert ast.dump(assignments[name]) == ast.dump(ast.parse(expression, mode='eval').body), name
    matches('MANAGED_RUN', 'Path(os.environ["RAVEN_RUN_DIR"])')
    matches('EVIDENCE', 'Path(os.environ["EMAKI_GATE_EVIDENCE"])')
    matches('LOG', 'EVIDENCE / "commands.log"')
    calls = [n for n in ast.walk(assignments['OUT']) if isinstance(n, ast.Call)
             and isinstance(n.func, ast.Attribute) and n.func.attr == 'mkdtemp']
    assert len(calls) == 1
    assert any(k.arg == 'dir' and isinstance(k.value, ast.Name) and k.value.id == 'MANAGED_RUN'
               for k in calls[0].keywords)


for gate in ('markup', 'element_host', 'document_view', 'document_host'):
    source = (ROOT / 'odin' / gate / 'check.py').read_text()
    check_child(source)
    for old, new in (('os.environ["EMAKI_GATE_EVIDENCE"]', 'os.environ["RAVEN_RUN_DIR"]'),
                     ('LOG = EVIDENCE / "commands.log"', 'LOG = OUT / "commands.log"'),
                     ('dir=MANAGED_RUN', 'dir=RAVEN_HOME')):
        assert old in source
        try:
            check_child(source.replace(old, new, 1))
        except AssertionError:
            pass
        else:
            raise AssertionError(f'{gate}: misplaced output accepted: {old}')

# Run the real home lookup; intercept only the Raven wrapper launch.
home = simulation.prepared_home(ROOT)
real_run = simulation.subprocess.run
observed = []
def launch(argv, **kwargs):
    if argv[1] == 'home' or argv[1:3] == ['builds', 'path']:
        return real_run(argv, **kwargs)
    evidence = Path(kwargs['env']['EMAKI_GATE_EVIDENCE'])
    assert evidence.is_dir() and evidence.parent.samefile(home)
    assert evidence.name.startswith('gate-')
    assert (evidence / 'commands.log').is_file()
    assert kwargs['env']['EMAKI_GATE_MANAGED'] == '1'
    assert kwargs['cwd'] == ROOT
    assert argv == [str(raven_home.raven()), 'builds', 'run', '--', 'child']
    observed.append(evidence)
    return type('Result', (), {'returncode': 0})()
with patch.object(simulation.subprocess, 'run', side_effect=launch):
    assert simulation.managed_entry(ROOT, ['child']) == 0
assert len(observed) == 1
manifest = json.loads((observed[0] / 'manifest.json').read_text())
assert manifest['status'] == 'complete' and manifest['exit_status'] == 0
assert manifest['log'] == str(observed[0] / 'commands.log')
assert Path(manifest['log']).is_file()
print('gate output placement: ok')

# Refusal to resolve the prepared checkout must stop before allocating evidence
# or launching a child; a successful mock child cannot mask that refusal.
with patch.object(simulation, 'prepared_home', side_effect=ValueError('unprepared')), \
        patch.object(simulation.tempfile, 'mkdtemp') as allocate, \
        patch.object(simulation.subprocess, 'run') as child:
    try:
        simulation.managed_entry(ROOT, ['child'])
    except ValueError as error:
        assert str(error) == 'unprepared'
    else:
        raise AssertionError('unprepared checkout accepted')
    allocate.assert_not_called()
    child.assert_not_called()
