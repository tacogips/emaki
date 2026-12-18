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
from raven_workflow import prepare_raven
from evidence import snapshot, unchanged

PKG = 'odin/rich_layout/long_text'
DESIGN = ('design.md', 'proofs/LongText.lean', 'ranges.qnt')
INPUTS = ('odin', 'vendor/gekko', 'vendor/raven', '.agents/skills/odin-package-design', 'scripts', 'mise.toml', '.riela/workflows/long-text',
          '.riela/workflows/document-host/evidence.py')


def contract():
    return {name: hashlib.sha256((ROOT / PKG / name).read_bytes()).hexdigest()
            for name in DESIGN}


def run(log, command, required=None, timeout=1800, **extra):
    print('$', *command, file=log, flush=True)
    result = subprocess.run(['mise', 'exec', '--', *command], text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            env=dict(os.environ, MISE_JOBS='1', **extra), timeout=timeout)
    print(result.stdout, file=log)
    print('exit', result.returncode, file=log, flush=True)
    if result.returncode or (required and len(re.findall(required, result.stdout, re.M)) != 1):
        raise ValueError(f'failed command or missing evidence: {command}, {required}')


def verify(base, log, prove):
    stamp = base / 'long-text-contract.json'
    if prove:
        stamp.unlink(missing_ok=True)
    before = snapshot(ROOT, INPUTS)
    inputs = contract()
    if not prove and (stamp.is_symlink() or json.loads(stamp.read_text()) != inputs):
        raise ValueError('contract changed since proof gate, repeat design and review')
    out = Path(tempfile.mkdtemp(dir=base, prefix='long-text.'))
    print('Evidence', out, file=log, flush=True)
    raven = '.raven/raven'
    source = PKG + '/' + DESIGN[1]
    run(log, [raven, 'lean', 'prove', source],
        r'^axiom audit ok: ' + re.escape(source) + r' .*\b[1-9]\d* theorems?\b')
    run(log, [raven, 'quint', 'check', PKG+'/ranges.qnt'])
    if prove:
        unchanged(before, snapshot(ROOT, INPUTS))
        tmp = out / 'contract.json'
        tmp.write_text(json.dumps(inputs))
        tmp.replace(stamp)
        return
    for name in ('implementation.md', 'tests.md', 'design-review.md'):
        if not (ROOT / PKG / name).read_text().strip():
            raise ValueError('missing ' + name)
    run(log, ['mise', 'run', 'test:rich-layout'], timeout=7200)
    run(log, [raven, 'quint', 'test', PKG+'/ranges.qnt', 'safe', '100', '60', '12345'],
        r'^Replayed 100 traces$', RAVEN_RUNNER=PKG+'/replay')
    run(log, ['mise', 'run', 'test:rich-editor'], timeout=10800)
    for mode in ('none', 'speed'):
        run(log, ['odin', 'build', PKG+'/consumer', '-vet', '-o:'+mode,
                  '-out:'+str(out/('consumer-'+mode))], timeout=1800)
        for corpus in ('deseret', 'em-dash'):
            run(log, [str(out/('consumer-'+mode)), corpus, '16777216'],
                r'^LONG_TEXT_OK corpus=' + corpus + r' native_bytes=16777216 views=3 leaks=0$', timeout=900)
    run(log, ['python', '-B', PKG+'/check.py', str(out)], r'^LONG_TEXT_CONTROLS_OK$', timeout=5400)
    unchanged(before, snapshot(ROOT, INPUTS))


def main(prove):
    os.chdir(ROOT)
    result = dict(passed=False)
    try:
        base, build = prepare_raven()
        if not base.samefile('.raven'):
            raise ValueError('Raven home mismatch')
        path = base / ('long-text-prove.log' if prove else 'long-text-verify.log')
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
