"""Run independent command checks and only admit evidence for unchanged inputs."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes
import raven_home

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(HERE.parent / 'document-host'))
from raven_workflow import prepare_raven
from riela_codex import check_receipt, checkout_binding, input_digest, receipt_skip
from evidence import snapshot, unchanged

PKG = 'odin/pdf_bridge'
DESIGN = ('design.md', 'proofs/PdfBridge.lean', 'bridge.qnt')
INPUTS = ('odin', 'vendor/gekko', 'vendor/raven', '.agents/skills/odin-package-design', 'scripts', 'tests/gpu_boundary.py', 'mise.toml', '.riela/workflows/pdf-bridge',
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


def receipt_dir(base):
    return Path(os.environ.get('RIELA_VERIFICATION_DIR') or base / 'verification')


def write_receipt(base, digest):
    """Publish the passing receipt: workflow, checkout and the digest taken before any check ran."""
    directory = receipt_dir(base)
    directory.mkdir(parents=True, exist_ok=True)
    attempt = Path(tempfile.mkdtemp(prefix='attempt.', dir=directory))
    receipt = dict(passed=True, exitCode=0, workflow=HERE.name, checkout=checkout_binding(ROOT),
                   attempt=attempt.name, inputs=digest, errors=[], missing=[])
    (attempt / 'result.json').write_text(json.dumps(receipt))


def accept():
    """Terminal command: approve only against a passing receipt for the exact current source."""
    os.chdir(ROOT)
    try:
        directory = Path(os.environ['RIELA_VERIFICATION_DIR']) if os.environ.get('RIELA_VERIFICATION_DIR') \
            else (raven_home.output_dir() / 'verification')
        check_receipt(directory, HERE.name, ROOT, receipt_skip(HERE.name))
    except (OSError, ValueError, RuntimeError) as exc:
        print(json.dumps(dict(accepted=False, error=str(exc))))
        raise SystemExit(1)
    print('{"accepted":true}')


def verify(base, log, prove):
    stamp = base / 'pdf-bridge-contract.json'
    if prove:
        stamp.unlink(missing_ok=True)
    digest = input_digest(ROOT, receipt_skip(HERE.name))
    before = snapshot(ROOT, INPUTS)
    inputs = contract()
    if not prove and (stamp.is_symlink() or json.loads(stamp.read_text()) != inputs):
        raise ValueError('contract changed since proof gate, repeat design and review')
    out = Path(tempfile.mkdtemp(dir=base, prefix='pdf-bridge.'))
    print('Evidence', out, file=log, flush=True)
    raven = str(raven_home.raven())
    source = PKG + '/' + DESIGN[1]
    run(log, [raven, 'lean', 'prove', source],
        r'^axiom audit ok: ' + re.escape(source) + r' .*\b[1-9]\d* theorems?\b')
    run(log, [raven, 'quint', 'check', PKG+'/bridge.qnt'])
    if prove:
        unchanged(before, snapshot(ROOT, INPUTS))
        tmp = out / 'contract.json'
        tmp.write_text(json.dumps(inputs))
        tmp.replace(stamp)
        return
    for name in ('implementation.md', 'tests.md', 'design-review.md'):
        if not (ROOT / PKG / name).read_text().strip():
            raise ValueError('missing ' + name)
    run(log, ['python', '-B', '.agents/skills/odin-package-design/scripts/deps.py',
              PKG+'/consumer', '--collection', 'emaki=odin', '--require', PKG, '--require', 'odin/rich_editor',
              '--require', 'vendor/gekko/gpu',
              '--require', 'odin/element_host', '--require', 'odin/rich_paint', '--forbid-tests-under', PKG])
    run(log, ['python', '-B', 'tests/gpu_boundary.py'])
    for mode in ('none', 'speed'):
        flags = ['-vet', '-o:'+mode, '-collection:emaki=odin']
        run(log, ['odin', 'test', PKG, *flags, '-define:ODIN_TEST_RANDOM_SEED=12345',
                  '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:'+str(out / ('unit-'+mode))],
            r'^Finished [1-9]\d* tests? in .*All tests were successful\.')
        run(log, ['odin', 'run', PKG+'/consumer', *flags, '-out:'+str(out / ('consumer-'+mode))],
            r'^PDF_BRIDGE_CONSUMER_OK$', MTL_DEBUG_LAYER='1')
    run(log, [raven, 'quint', 'test', PKG+'/bridge.qnt', 'safe', '100', '60', '12345'],
        r'^Replayed 100 traces$', RAVEN_RUNNER=PKG+'/replay')
    controls = out / 'controls'
    controls.mkdir()
    run(log, ['python', '-B', PKG+'/controls.py', str(controls)], (r'^PDF_BRIDGE_CONTROLS_OK$' if check_modes.controls() else r'^PDF_BRIDGE_CHECKS_OK$'))
    unchanged(before, snapshot(ROOT, INPUTS))
    if input_digest(ROOT, receipt_skip(HERE.name)) != digest:
        raise ValueError('verification inputs changed during the checks')
    write_receipt(base, digest)


def main(prove):
    os.chdir(ROOT)
    result = dict(passed=False)
    try:
        base, build = prepare_raven()
        if not base.samefile(raven_home.active_dir(ROOT)):
            raise ValueError('Raven home mismatch')
        path = base / ('pdf-bridge-prove.log' if prove else 'pdf-bridge-verify.log')
        result['log'] = str(path)
        with path.open('w') as log:
            print(build, file=log)
            try:
                verify(base, log, prove)
            except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
                print('FAIL', exc, file=log)
                raise
        result['passed'] = True
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        result['error'] = str(exc)
    print(json.dumps(result))


if __name__ == '__main__':
    if '--accept' in sys.argv:
        accept()
    else:
        main('--prove' in sys.argv)
