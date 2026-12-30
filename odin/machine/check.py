"""Verify the machine package: proof, model, replay, Rust comparison and boundaries.

Run through `mise run verify:machine`, which provides RAVEN_RUN_DIR.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home
sys.path.append(str(Path(__file__).resolve().parents[2] / "tests"))
import check_modes  # noqa: E402
import recorded  # noqa: E402

P = Path('odin/machine')
D = Path(os.environ['RAVEN_RUN_DIR'])
DEPS = '.agents/skills/odin-package-design/scripts/deps.py'
MODES = check_modes.select(('checked', '-debug'), ('speed', '-o:speed'))
GUI = re.compile(r'/(Metal|MetalKit|AppKit|Cocoa|QuartzCore|AVFoundation|CoreVideo)\.framework/')


def run(*args, env=None, capture=False):
    print('+', *map(str, args), flush=True)
    result = subprocess.run(list(map(str, args)), check=not capture, env=env,
                            stdout=subprocess.PIPE if capture else None,
                            stderr=subprocess.STDOUT if capture else None, text=True)
    if capture:
        print(result.stdout, end='', flush=True)
    return result


def walk(value):
    yield value
    if isinstance(value, dict):
        for item in value.values():
            yield from walk(item)
    elif isinstance(value, list):
        for item in value:
            yield from walk(item)


def number(value):
    if isinstance(value, dict) and '#bigint' in value:
        return int(value['#bigint'])
    return value if isinstance(value, int) and not isinstance(value, bool) else None


def bump(value):
    n = number(value)
    return {'#bigint': str(n + 1)} if isinstance(value, dict) else n + 1


def expect_rejection(replay, trace, step, op, field):
    result = run(replay, trace, capture=True)
    first = f'step {step} action {op} kind STATE_MISMATCH'
    if result.returncode != 1 or first not in result.stdout or f'field {field}:' not in result.stdout:
        raise RuntimeError(f'tampered {field} was not rejected at step {step}')


def tamper_controls(replay, traces):
    # Each control changes only the model's expected state; the implementation
    # is driven from the untouched action fields.
    for name, op, field in (('effectsTest', 'double', 'pending'), ('rolloverTest', 'probe', 'observed')):
        source = traces[name]
        original = source.read_bytes()
        data = json.loads(original)
        index, row = next((i, r) for i, r in enumerate(data['states'])
                          if r['op'] == op and (r['pending'] if field == 'pending' else r['observed']))
        row[field] = [bump(row[field][0])] + row[field][1:] if field == 'pending' else False
        bad = D / f'tampered-{name}.itf.json'
        bad.write_text(json.dumps(data))
        run(replay, source)
        expect_rejection(replay, bad, index, op, field)
        if source.read_bytes() != original:
            raise RuntimeError('pristine witness changed')


def main():
    run(sys.executable, '-B', DEPS, P, '--forbid', 'vendor/gekko', '--forbid', 'vendor/raven',
        '--forbid-tests-under', 'odin')
    run(sys.executable, '-B', DEPS, 'tests/machine/consumer', '--collection', 'emaki=odin',
        '--require', 'odin/machine', '--forbid', 'vendor/gekko', '--forbid', 'vendor/raven')
    for target in ('linux_amd64', 'windows_amd64'):
        run('odin', 'check', P, '-no-entry-point', '-vet', f'-target:{target}')
        run('odin', 'check', 'tests/machine/consumer', '-collection:emaki=odin', '-vet', f'-target:{target}')

    run(str(raven_home.raven()), 'lean', 'prove', P / 'Machine.lean')
    model = P / 'machine.qnt'
    run('bin/raven-quint', 'check', model)
    run('bin/raven-quint', 'check-codegen', P / 'replay/raven.model.json')

    names = ('rolloverTest', 'effectsTest')
    run('quint', 'test', model, '--backend', 'rust', '--seed=12345', '--match', '^(' + '|'.join(names) + ')$',
        '--out-itf', D / '{test}.itf.json')
    traces = {name: D / f'{name}.itf.json' for name in names}
    for seed in (17, 83, 211):
        run('quint', 'run', model, '--invariant=safe', '--backend', 'rust', f'--seed={seed}',
            '--max-samples=50', '--max-steps=40', '--out-itf', D / f'run-{seed}.itf.json')
    witnesses = [*traces.values(), *sorted(D.glob('run-*.itf.json'))]
    if len(witnesses) != 5 or any(not t.is_file() or not t.stat().st_size for t in witnesses):
        raise RuntimeError('missing model witnesses')
    data = {t: json.loads(t.read_text()) for t in witnesses}
    if not any((number(v) or 0) >= 1 << 63 for v in walk(data[traces['rolloverTest']])):
        raise RuntimeError('rollover witness has no value above 2^63')
    seeds = {number(row['generation']) for row in data[traces['rolloverTest']]['states'] if row['op'] == 'init'}
    seeds |= {number(row['generation']) for row in data[traces['effectsTest']]['states'] if row['op'] == 'init'}
    if seeds != {0, (1 << 64) - 2}:
        raise RuntimeError(f'unexpected replay seeds {seeds}')

    replays = {}
    for label, flag in MODES:
        replay = D / f'replay-{label}'
        run('odin', 'build', P / 'replay', '-vet', '-vet-packages:main,machine', flag, f'-out:{replay}')
        run(replay, *witnesses)
        replays[label] = replay
    tamper_controls(replays['checked'], traces)
    env = dict(os.environ, RAVEN_RUNNER=str(P / 'replay'))
    for seed in ('12345', '4242'):
        run(str(raven_home.raven()), 'quint', 'test', model, 'safe', '100', '60', seed, env=env)

    for label, flag in check_modes.select(('none', '-o:none'), ('speed', '-o:speed')):
        run('odin', 'test', P, '-vet', flag, '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
            '-define:ODIN_TEST_TRACK_MEMORY=true', f'-out:{D / ("machine-" + label)}')

    expected = recorded.load(Path("tests/machine/recorded"), "vectors.txt")
    assert len(expected.splitlines()) == 30 + 64 * 13
    for label, flag in MODES:
        consumer = D / f'consumer-{label}'
        run('odin', 'build', 'tests/machine/consumer', '-collection:emaki=odin', '-vet', flag, f'-out:{consumer}')
        actual = subprocess.check_output([consumer])
        compare_vectors(expected, actual)
        if sys.platform == 'darwin':
            for binary in (consumer, replays[label]):
                libs = subprocess.run(['otool', '-L', str(binary)], check=True,
                                      stdout=subprocess.PIPE, text=True).stdout
                if GUI.search(libs):
                    raise RuntimeError(f'{binary} links a GUI framework')

    recorded.reject_changed_answer(lambda data: compare_vectors(data, actual), expected,
                                   rb"\Aseq 0 (\d)", "differs from the stored Rust vectors at row 0")


def compare_vectors(expected, actual):
    for i, (want, got) in enumerate(zip(expected.splitlines(keepends=True), actual.splitlines(keepends=True), strict=True)):
        assert want == got, f"consumer differs from the stored Rust vectors at row {i}: {want!r} != {got!r}"


if __name__ == '__main__':
    main()
