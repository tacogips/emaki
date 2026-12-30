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
from evidence import snapshot, unchanged

PKG = 'odin/media_playback/audio_tail'
DESIGN = ('design.md', 'proofs/Tail.lean')
INPUTS = ('odin', 'vendor/gekko', 'vendor/raven', '.agents/skills/odin-package-design', 'scripts', 'mise.toml', '.riela/workflows/audio-tail',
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
    if result.returncode or (required and not re.search(required, result.stdout, re.M)):
        raise ValueError(f'failed command or missing evidence: {command}, {required}')


def verify(base, log, prove):
    stamp = base / 'audio-tail-contract.json'
    if prove:
        stamp.unlink(missing_ok=True)
    before = snapshot(ROOT, INPUTS)
    inputs = contract()
    if not prove and (stamp.is_symlink() or json.loads(stamp.read_text()) != inputs):
        raise ValueError('contract changed since proof gate, repeat design and review')
    out = Path(tempfile.mkdtemp(dir=base, prefix='audio-tail.'))
    print('Evidence', out, file=log, flush=True)
    raven = str(raven_home.raven())
    source = PKG + '/' + DESIGN[1]
    run(log, [raven, 'lean', 'prove', source],
        r'^axiom audit ok: ' + re.escape(source) + r' .*\b[1-9]\d* theorems?\b')
    run(log, [raven, 'quint', 'check', 'odin/media_playback/lifecycle.qnt'])
    if prove:
        unchanged(before, snapshot(ROOT, INPUTS))
        tmp = out / 'contract.json'
        tmp.write_text(json.dumps(inputs))
        tmp.replace(stamp)
        return
    for name in ('implementation.md', 'tests.md', 'design-review.md'):
        if not (ROOT / PKG / name).read_text().strip():
            raise ValueError('missing ' + name)
    run(log, ['python', '-B', str(HERE / 'native.py'), str(out)], r'^AUDIO_TAIL_NATIVE_OK$')
    controls = out / 'controls'
    controls.mkdir()
    run(log, ['python', '-B', PKG+'/controls.py', str(controls)], (r'^AUDIO_TAIL_CONTROLS_OK$' if check_modes.controls() else r'^AUDIO_TAIL_CHECKS_OK$'))
    run(log, ['python', '-B', 'odin/media_playback/check.py'], r'^summary: steps=[1-9][0-9]* failures=0 seed=[0-9]+ vector_rows=[1-9][0-9]* theorems=[1-9][0-9]* directed=[1-9][0-9]* random=[1-9][0-9]*$', timeout=10800)
    unchanged(before, snapshot(ROOT, INPUTS))


def main(prove):
    os.chdir(ROOT)
    result = dict(passed=False)
    try:
        base, build = prepare_raven()
        if not base.samefile(raven_home.active_dir(ROOT)):
            raise ValueError('Raven home mismatch')
        path = base / ('audio-tail-prove.log' if prove else 'audio-tail-verify.log')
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
