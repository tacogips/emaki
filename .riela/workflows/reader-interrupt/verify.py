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
import raven_home

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
from raven_workflow import prepare_raven
sys.path.insert(0, str(HERE.parent / 'document-host'))
from evidence import snapshot, unchanged
import check_modes  # noqa: E402

PKG = 'odin/media_playback/reader_guard'
DESIGN = ('design.md', 'proofs/ReaderGuard.lean', 'interrupt.qnt')
INPUTS = ('odin', 'vendor/gekko', '.riela/workflows/document-host/evidence.py', 'vendor/raven', 'scripts', 'mise.toml',
          '.agents/skills/odin-package-design', '.riela/workflows/reader-interrupt')


def contract():
    return {name: hashlib.sha256((ROOT / PKG / name).read_bytes()).hexdigest()
            for name in DESIGN}


def run(log, command, required=None, **extra):
    print('$', *command, file=log, flush=True)
    result = subprocess.run(['mise', 'exec', '--', *command], text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            env={**os.environ, **extra, 'MISE_JOBS':'1'}, timeout=5400)
    print(result.stdout, file=log)
    print('exit', result.returncode, file=log, flush=True)
    if re.search(r'(?i)failed assertion|command buffer error|metal validation error', result.stdout):
        raise ValueError('Metal validation diagnostic')
    if result.returncode or (required and len(re.findall(required, result.stdout, re.M)) != 1):
        raise ValueError(f'failed command or missing evidence: {command}, {required}')


def verify(base, log, prove):
    stamp = base / 'reader-interrupt-contract.json'
    if prove:
        stamp.unlink(missing_ok=True)
    before = snapshot(ROOT, INPUTS)
    inputs = contract()
    if not prove and (stamp.is_symlink() or json.loads(stamp.read_text()) != inputs):
        raise ValueError('contract changed since proof gate, repeat design and review')
    out = Path(tempfile.mkdtemp(dir=base, prefix='reader-interrupt.'))
    print('Evidence', out, file=log, flush=True)
    raven = str(raven_home.raven())
    source = PKG + '/' + DESIGN[1]
    run(log, [raven, 'lean', 'prove', source],
        r'^axiom audit ok: ' + re.escape(source) + r' .*\b[1-9]\d* theorems?\b')
    run(log, [raven, 'quint', 'check', PKG+'/interrupt.qnt'])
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
              PKG+'/consumer', '--require', 'odin/media_playback/avfoundation', '--require', 'odin/media_playback',
              '--forbid-tests-under', 'odin/media_playback'])
    for mode in check_modes.modes():
        flags = ['-vet', '-o:'+mode]
        run(log, ['odin', 'test', PKG, *flags, '-define:ODIN_TEST_RANDOM_SEED=12345',
                  '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:'+str(out / ('unit-'+mode))],
            r'^Finished [1-9]\d* tests? in .*All tests were successful\.')
        run(log, ['odin', 'test', 'odin/media_playback', *flags, '-define:ODIN_TEST_INLINE=true', '-define:ODIN_TEST_THREADS=1',
                  '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:'+str(out / ('session-'+mode))],
            r'^Finished [1-9]\d* tests? in .*All tests were successful\.')
        fixtures = out / ('fixtures-' + mode)
        fixtures.mkdir()
        run(log, ['odin', 'run', PKG+'/consumer', *flags, '-out:'+str(out / ('consumer-'+mode)), '--', str(fixtures)],
            r'^READER_GUARD_CONSUMER_OK seeks=100 reads=[1-9]\d* overlap=0 leaked=0$')
    run(log, [raven, 'quint', 'test', PKG+'/interrupt.qnt', 'safe', '100', '60', '12345'],
        r'^Replayed 100 traces$', RAVEN_RUNNER=PKG+'/replay')
    controls = out / 'controls'
    controls.mkdir()
    run(log, ['python', '-B', PKG+'/controls.py', str(controls)], (r'^READER_GUARD_CONTROLS_OK$' if check_modes.controls() else r'^READER_GUARD_CHECKS_OK$'))
    run(log, ['mise', 'run', 'verify:media-playback'])
    unchanged(before, snapshot(ROOT, INPUTS))


def main(prove):
    os.chdir(ROOT)
    result = dict(passed=False)
    try:
        base, build = prepare_raven()
        if not base.samefile(raven_home.active_dir(ROOT)):
            raise ValueError('Raven home mismatch')
        path = base / ('reader-interrupt-prove.log' if prove else 'reader-interrupt-verify.log')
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
