"""Run independent command checks and only admit evidence for unchanged inputs."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(HERE.parent / 'document-host'))
sys.path.insert(0, str(ROOT / 'tests/macos_activation'))
import foreground
sys.path.insert(0, str(ROOT / "tests"))
import workspace_live
from raven_workflow import prepare_raven
from evidence import snapshot, unchanged

PKG = 'odin/workspace_host'
DESIGN = ('design.md', 'proofs/Workspace.lean', 'workspace.qnt')
INPUTS = ('odin', 'vendor/gekko', 'vendor/raven', '.agents/skills/odin-package-design', 'scripts', 'tests/gpu_boundary.py', 'tests/workspace_live.py', 'tests/workspace_replay.py', 'tests/workspace_startup.py', 'tests/workspace_input.py', 'tests/workspace_teardown.py', 'tests/workspace_drain.py', 'tests/workspace_drain', 'tests/macos_activation', 'mise.toml', '.riela/workflows/workspace-host',
          '.riela/workflows/document-host/evidence.py')


def contract():
    return {name: hashlib.sha256((ROOT / PKG / name).read_bytes()).hexdigest()
            for name in DESIGN}


def run(log, command, required=None, **extra):
    print('$', *command, file=log, flush=True)
    result = subprocess.run(['mise', 'exec', '--', *command], text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            env=dict(os.environ, MISE_JOBS='1', **extra), timeout=1800)
    print(result.stdout, file=log)
    print('exit', result.returncode, file=log, flush=True)
    if command[:2] == ['odin', 'run']:
        if 'Metal API Validation Enabled' not in result.stdout or re.search(
                r'failed assertion|command buffer error|metal validation error|GPU (?:fault|hang|timeout|error)',
                result.stdout, re.I):
            raise ValueError('missing or failed native GPU validation')
    if result.returncode or (required and len(re.findall(required, result.stdout, re.M)) != 1):
        raise ValueError(f'failed command or missing evidence: {command}, {required}')


def check_live(log, app, exe):
    print('$', exe, '--smoke', flush=True, file=log)
    result = foreground.run(app, [str(exe), '--smoke'], timeout=300, cwd=ROOT,
                            env=dict(os.environ, MTL_DEBUG_LAYER='1'))
    text = (result.stdout + b'\n' + result.stderr).decode(errors='replace')
    print(text, 'exit', result.returncode, file=log, flush=True)
    markers = re.findall(r'^WORKSPACE_LIVE_OK panes=5 submitted=([1-9]\d*) finished=([1-9]\d*) failed=0 released=5$', text, re.M)
    if (result.returncode or len(markers) != 1 or markers[0][0] != markers[0][1]
            or 'Metal API Validation Enabled' not in text
            or re.search(r'failed assertion|command buffer error|metal validation error|GPU (?:fault|hang|timeout|error)', text, re.I)):
        raise ValueError('incomplete live workspace evidence')
    rejected = workspace_live.check_controls(result.stdout, result.stderr)
    print('Rejected inconsistent workspace reports', rejected, file=log, flush=True)


def verify(base, log, prove):
    stamp = base / 'workspace-host-contract.json'
    if prove:
        stamp.unlink(missing_ok=True)
    before = snapshot(ROOT, INPUTS)
    inputs = contract()
    if not prove and (stamp.is_symlink() or json.loads(stamp.read_text()) != inputs):
        raise ValueError('contract changed since proof gate, repeat design and review')
    out = Path(tempfile.mkdtemp(dir=base, prefix='workspace-host.'))
    print('Evidence', out, file=log, flush=True)
    raven = '.raven/raven'
    source = PKG + '/' + DESIGN[1]
    run(log, [raven, 'lean', 'prove', source],
        r'^axiom audit ok: ' + re.escape(source) + r' .*\b[1-9]\d* theorems?\b')
    run(log, [raven, 'quint', 'check', PKG+'/workspace.qnt'])
    if prove:
        unchanged(before, snapshot(ROOT, INPUTS))
        tmp = out / 'contract.json'
        tmp.write_text(json.dumps(inputs))
        tmp.replace(stamp)
        return
    extension = out / 'StripReturn.lean'
    extension.write_bytes((ROOT / source).read_bytes() +
                          (ROOT / PKG / 'proofs/StripReturn.lean').read_bytes())
    run(log, [raven, 'lean', 'prove', str(extension)],
        r'^axiom audit ok: ' + re.escape(str(extension)) + r' .*\b276 theorems\b')
    for name in ('implementation.md', 'tests.md', 'design-review.md'):
        if not (ROOT / PKG / name).read_text().strip():
            raise ValueError('missing ' + name)
    run(log, ['python', '-B', '.agents/skills/odin-package-design/scripts/deps.py',
              PKG+'/consumer', '--collection', 'emaki=odin', '--require', PKG, '--require', 'odin/rich_editor',
              '--require', 'vendor/gekko/gpu',
              '--require', 'odin/strip_window', '--require', 'odin/editor', '--require', 'odin/document_view',
              '--require', 'odin/drawing', '--require', 'odin/diagram', '--require', 'odin/rich_paint', '--forbid-tests-under', PKG])
    run(log, ['python', '-B', 'tests/gpu_boundary.py'])
    app = foreground.build(out)
    for mode in ('none', 'speed'):
        flags = ['-vet', '-o:'+mode, '-collection:emaki=odin']
        for package in ('decision', 'consumer/options', 'diagram_pane', '', 'consumer'):
            target = PKG + '/' + package if package else PKG
            binary = out / ('unit-' + mode + '-' + (package.replace('/', '-') or 'host'))
            run(log, ['odin', 'test', target, *flags, '-define:ODIN_TEST_RANDOM_SEED=12345',
                      '-define:ODIN_TEST_INLINE=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
                      '-out:' + str(binary)], r'^Finished [1-9]\d* tests? in .*All tests were successful\.$',
                MTL_DEBUG_LAYER='1')
        run(log, ['odin', 'run', PKG+'/consumer', *flags, '-out:'+str(out / ('consumer-'+mode)), '--', '--offscreen'],
            r'^WORKSPACE_HOST_CONSUMER_OK$', MTL_DEBUG_LAYER='1')
        exe = out / mode / 'workspace'
        exe.parent.mkdir()
        run(log, ['odin', 'build', PKG+'/consumer', *flags, '-define:WORKSPACE_QUERY_FIXTURE=true', '-out:'+str(exe)])
        check_live(log, app, exe)
    run(log, [raven, 'quint', 'test', PKG+'/workspace.qnt', 'safe', '100', '60', '12345'],
        r'^Replayed 100 traces$', RAVEN_RUNNER=PKG+'/replay')
    run(log, ['mise', 'run', '--jobs', '1', 'verify:workspace-wake'], r'^Replayed 100 traces$')
    run(log, ['mise', 'run', '--jobs', '1', 'verify:strip-window'], r'^Replayed 100 traces \(window\) leaks=0 bad_frees=0$')
    controls = out / 'controls'
    controls.mkdir()
    run(log, ['python', '-B', PKG+'/controls.py', str(controls)], r'^WORKSPACE_HOST_CONTROLS_OK$')
    unchanged(before, snapshot(ROOT, INPUTS))


def main(prove):
    os.chdir(ROOT)
    result = dict(passed=False)
    try:
        base, build = prepare_raven()
        if not base.samefile('.raven'):
            raise ValueError('Raven home mismatch')
        path = base / ('workspace-host-prove.log' if prove else 'workspace-host-verify.log')
        result['log'] = str(path)
        with path.open('w') as log:
            print(build, file=log)
            try:
                verify(base, log, prove)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                print('FAIL', exc, file=log)
                raise
        result['passed'] = True
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        result['error'] = str(exc)
    print(json.dumps(result))


if __name__ == '__main__':
    main('--prove' in sys.argv)
