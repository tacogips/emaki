"""Run independent command checks and only admit evidence for unchanged inputs."""
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / 'scripts'))
sys.path.insert(0, str(HERE.parent / 'document-host'))
sys.path.insert(0, str(ROOT / 'tests/macos_activation'))
import foreground
from raven_workflow import prepare_raven
from evidence import snapshot, unchanged

PKG = 'odin/video_host'
DESIGN = ('design.md', 'proofs/VideoHost.lean', 'host.qnt')
INPUTS = ('odin', 'tests/macos_activation', 'vendor/gekko', 'vendor/raven', '.agents/skills/odin-package-design', 'scripts', 'mise.toml', '.riela/workflows/video-host',
          '.riela/workflows/document-host/evidence.py')


def contract():
    return {name: hashlib.sha256((ROOT / PKG / name).read_bytes()).hexdigest()
            for name in DESIGN}


def supervised(log, command, timeout, *, launcher=None, **extra):
    print('$', *command, file=log, flush=True)
    deadline = time.monotonic() + timeout
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          env=dict(os.environ, MISE_JOBS='1', **extra),
                          start_new_session=True) as proc:
        try:
            if launcher is not None:
                # Keep the target PID unreaped until the single activation handoff ends.
                subprocess.run(['/usr/bin/open', '-W', '-n', launcher, '--args', str(proc.pid)],
                               check=True, timeout=min(12, deadline - time.monotonic()))
            raw, _ = proc.communicate(timeout=deadline - time.monotonic())
        except BaseException as exc:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            raw, _ = proc.communicate()
            print(raw.decode('utf-8', 'replace'), file=log)
            print('timeout' if isinstance(exc, subprocess.TimeoutExpired) else 'launch failed',
                  timeout, file=log, flush=True)
            raise
        text = raw.decode('utf-8', 'replace')
        print(text, file=log)
        print('exit', proc.returncode, file=log, flush=True)
        return subprocess.CompletedProcess(command, proc.returncode, text)


GPU_ERROR = re.compile(
    r'validate[^\n]*error|failed assertion|GPU[^\n]*(?:Fault|Hang|Timeout|Error)|'
    r'Command buffer[^\n]*(?:failed|aborted|error)', re.I)


def run(log, command, required=None, **extra):
    result = supervised(log, ['mise', 'exec', '--', *command], 1800, **extra)
    if result.returncode or (required and not re.search(required, result.stdout, re.M)):
        raise ValueError(f'failed command or missing evidence: {command}, {required}')


def consumer(log, binary, live):
    command = [str(binary)] + (['--live'] if live else [])
    launcher = Path(binary).parent / 'Focus.app' if live else None
    result = supervised(log, command, 60, launcher=launcher, MTL_DEBUG_LAYER='1')
    text = result.stdout
    if result.returncode or 'Metal API Validation Enabled' not in text or GPU_ERROR.search(text):
        raise ValueError('video consumer failed or lacks Metal validation')
    if not live:
        if text.split('\n').count('VIDEO_HOST_CONSUMER_OK') != 1:
            raise ValueError('missing or ambiguous offscreen evidence')
        return
    lines = [line for line in text.split('\n') if 'VIDEO_HOST_WINDOW_OK' in line]
    match = re.fullmatch(
        r'VIDEO_HOST_WINDOW_OK first=([0-9]+) second=([0-9]+) submitted=([0-9]+) '
        r'finished=([0-9]+) failed=0 detached=1', lines[0]) if len(lines) == 1 else None
    if not match:
        raise ValueError('missing or ambiguous native video window evidence')
    first, second, submitted, finished = map(int, match.groups())
    if first == second or max(first, second) >= 2**64 or not 2 <= submitted < 2**32 or finished != submitted:
        raise ValueError('native playback did not advance or retire all commands')


def verify(base, log, prove):
    stamp = base / 'video-host-contract.json'
    if prove:
        stamp.unlink(missing_ok=True)
    before = snapshot(ROOT, INPUTS)
    inputs = contract()
    if not prove and (stamp.is_symlink() or json.loads(stamp.read_text()) != inputs):
        raise ValueError('contract changed since proof gate, repeat design and review')
    out = Path(tempfile.mkdtemp(dir=base, prefix='video-host.'))
    print('Evidence', out, file=log, flush=True)
    raven = '.raven/raven'
    source = PKG + '/' + DESIGN[1]
    run(log, [raven, 'lean', 'prove', source],
        r'^axiom audit ok: ' + re.escape(source) + r' .*\b[1-9]\d* theorems?\b')
    run(log, [raven, 'quint', 'check', PKG+'/host.qnt'])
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
              PKG+'/consumer', '--collection', 'emaki=odin', '--require', PKG, '--require', 'odin/video_pass', '--require', 'odin/editor_video',
              '--require', 'odin/rich_editor', '--forbid-tests-under', PKG])
    foreground.build(out, compile_odin=lambda argv: run(log, argv))
    for mode in ('none', 'speed'):
        flags = ['-vet', '-o:'+mode, '-collection:emaki=odin']
        run(log, ['odin', 'test', PKG, *flags, '-define:ODIN_TEST_RANDOM_SEED=12345', '-define:ODIN_TEST_THREADS=1', '-define:ODIN_TEST_INLINE=true',
                  '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:'+str(out / ('unit-'+mode))],
            r'^Finished [1-9]\d* tests? in .*All tests were successful\.')
        for package in ('odin/editor_video', 'odin/rich_editor', 'odin/video_pass', 'odin/video_pass/editor'):
            run(log, ['odin', 'test', package, *flags, '-define:ODIN_TEST_THREADS=1', '-define:ODIN_TEST_INLINE=true',
                      '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
                      '-out:'+str(out / (package.replace('/', '-')+'-'+mode))],
                r'^Finished [1-9]\d* tests? in .*All tests were successful\.', MTL_DEBUG_LAYER='1')
        binary = out / ('native-' + mode)
        run(log, ['odin', 'build', PKG+'/consumer', *flags, '-out:'+str(binary)])
        consumer(log, binary, False)
        consumer(log, binary, True)
    run(log, [raven, 'quint', 'test', PKG+'/host.qnt', 'safe', '100', '60', '12345'],
        r'^Replayed 100 traces$', RAVEN_RUNNER=PKG+'/replay')
    controls = out / 'controls'
    controls.mkdir()
    run(log, ['python', '-B', PKG+'/controls.py', str(controls)], r'^VIDEO_HOST_CONTROLS_OK$')
    unchanged(before, snapshot(ROOT, INPUTS))


def main(prove):
    os.chdir(ROOT)
    result = dict(passed=False)
    try:
        base, build = prepare_raven()
        if not base.samefile('.raven'):
            raise ValueError('Raven home mismatch')
        path = base / ('video-host-prove.log' if prove else 'video-host-verify.log')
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
