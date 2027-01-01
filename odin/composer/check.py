"""Run the portable composer proof, model, replay and package gates."""
import json
import os
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import raven_home
import check_modes  # noqa: E402

P = Path('odin/composer')
D = Path(os.environ['RAVEN_RUN_DIR'])
RAVEN = str(raven_home.raven())


def run(*args, env=None):
    print('+', *map(str, args), flush=True)
    subprocess.run(list(map(str, args)), check=True, env=env)


def main():
    deps = '.agents/skills/odin-package-design/scripts/deps.py'
    # The portable closure must exclude the native adapter, the GUI dependency,
    # replay fixtures and the replay package; the dependency checker requires
    # existing directories, so absent optional ones are skipped.
    forbidden = ('odin/composer/native', 'odin/composer/replay', 'vendor/gekko', 'tests/replay/fixtures')
    forbid_args = [arg for path in forbidden if Path(path).is_dir()
                   for arg in ('--forbid', path)]
    run(sys.executable, '-B', deps, P, '--collection', 'emaki=odin',
        *forbid_args, '--forbid-tests-under', 'odin')
    # The native adapter is a consumer of the portable package and the real
    # gekko exports; it may use gekko but never test fixtures or replay code.
    native = P / 'native'
    native_forbid = [arg for path in ('odin/composer/replay', 'tests/replay/fixtures')
                     if Path(path).is_dir() for arg in ('--forbid', path)]
    run(sys.executable, '-B', deps, native, '--collection', 'emaki=odin',
        '--require', 'odin/composer', '--require', 'vendor/gekko/window',
        '--require', 'vendor/gekko/ime', *native_forbid,
        '--forbid-tests-under', 'odin')
    formal_part.proved(P / 'Composer.lean')
    model = P / 'composer.qnt'
    run(RAVEN, 'quint', 'check', model)
    run('quint', 'test', model, '--backend', 'rust', '--seed=12345',
        '--match', '^(submitRetry|interleaved|allocationRetry|growthRetry|cancelUnfocused|finishUser|editRetry)$',
        '--out-itf', D / '{test}.itf.json')
    traces = [D / (name + '.itf.json') for name in
              ('submitRetry', 'interleaved', 'allocationRetry', 'growthRetry', 'cancelUnfocused', 'finishUser', 'editRetry')]
    for trace in traces:
        if not trace.is_file() or not trace.stat().st_size:
            raise RuntimeError(f'missing witness: {trace}')
    replay = D / 'composer-replay'
    run('odin', 'build', P / 'replay', '-collection:emaki=odin', '-vet',
        '-vet-packages:main', f'-out:{replay}')
    run(replay, *traces)
    source = traces[0]
    original = source.read_bytes()
    data = json.loads(original)
    candidates = [(i, row) for i, row in enumerate(data['states'])
                  if row.get('op') == 'submit' and row.get('res', {}).get('event') is True]
    if len(candidates) != 1:
        raise RuntimeError('submit witness must contain exactly one event')
    index, row = candidates[0]
    event_id = row['res']['id']
    if event_id != {'#bigint': '0'}:
        raise RuntimeError('unexpected event ID in submit witness')
    event_id['#bigint'] = '1'
    wrong = D / 'wrong-event-id.itf.json'
    wrong.write_text(json.dumps(data))
    run(replay, source)
    result = subprocess.run([str(replay), str(wrong)], stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True)
    print(result.stdout, end='', flush=True)
    if result.returncode != 1 or f'step {index} action submit kind STATE_MISMATCH' not in result.stdout or 'field res.id: expected 1 actual 0' not in result.stdout:
        raise RuntimeError('wrong event ID did not produce the expected replay mismatch')
    if source.read_bytes() != original:
        raise RuntimeError('pristine witness changed')
    run(replay, source)
    env = dict(os.environ, RAVEN_RUNNER=str(P / 'replay'))
    run(RAVEN, 'quint', 'test', model, 'safe', '100', '60', '12345', env=env)
    for mode in check_modes.modes():
        run('odin', 'test', P, '-collection:emaki=odin', '-vet', f'-o:{mode}',
            '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', f'-out:{D / ("composer-" + mode)}')
    # Native adapter: compile the production package and run its host tests in
    # every selected build with the same checkout flags.
    if sys.platform != 'darwin':
        raise RuntimeError('composer native verification requires macOS')
    for mode in check_modes.modes():
        run('odin', 'test', P / 'native', '-collection:emaki=odin', '-vet', f'-o:{mode}',
            '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
            f'-out:{D / ("composer-native-" + mode)}')
    # Live journey in a real non-activating window for both kinds. It asserts Return,
    # modified Return, marked text commit and discard, pointer focus and scroll routing,
    # and fails if the window ever becomes active or key.
    for mode in check_modes.modes():
        journey = D / f'composer-journey-{mode}'
        run('odin', 'build', P / 'journey', '-collection:emaki=odin', '-vet',
            f'-o:{mode}', '-define:EMAKI_NATIVE_JOURNEY=true', f'-out:{journey}')
        for kind in ('code', 'rich'):
            scratch = D / f'journey-{mode}-{kind}'
            scratch.mkdir()
            run(journey, '--native-composer-journey', kind, scratch)


if __name__ == '__main__':
    main()
