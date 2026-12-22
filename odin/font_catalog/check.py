"""Run the font_catalog proof, model, replay, mutation and package gates.

Run through `.raven/raven builds run -- python -B odin/font_catalog/check.py` so
RAVEN_RUN_DIR names a private run directory. Every step is a foreground command.
Generated traces, binaries and logs stay under that directory. The sources are
never modified: mutants are built from isolated copies and the originals are
hashed before and after.
"""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

P = Path('odin/font_catalog')
D = Path(os.environ['RAVEN_RUN_DIR'])
RAVEN = '.raven/raven'
MODEL = P / 'catalog.qnt'
LOG = D / 'font-catalog-check.log'
SUMMARY = []


def run(*args, env=None, capture=False, check=True):
    shown = ' '.join(map(str, args))
    print('+', shown, flush=True)
    with LOG.open('a') as log:
        log.write('+ ' + shown + '\n')
    result = subprocess.run(list(map(str, args)), env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    with LOG.open('a') as log:
        log.write(result.stdout)
    print(result.stdout, end='', flush=True)
    if check and result.returncode != 0:
        raise RuntimeError(f'command failed with exit {result.returncode}: {shown}')
    return result


def digest(paths):
    h = hashlib.sha256()
    for path in sorted(paths):
        h.update(str(path).encode())
        h.update(path.read_bytes())
    return h.hexdigest()


def sources():
    return [p for p in P.rglob('*') if p.is_file() and p.suffix in ('.odin', '.qnt', '.lean', '.py')
            ] + [p for p in Path('odin/typography').glob('*.odin')]


def package_checks():
    deps = '.agents/skills/odin-package-design/scripts/deps.py'
    forbidden = ['odin/font_catalog/replay', 'tests/font_catalog', 'odin/rich_layout', 'vendor']
    forbid_args = [a for path in forbidden if Path(path).is_dir() for a in ('--forbid', path)]
    run(sys.executable, '-B', deps, P, '--collection', 'emaki=odin', '--require', 'odin/typography',
        *forbid_args, '--forbid-tests-under', 'odin')
    run(sys.executable, '-B', deps, 'odin/rich_layout', '--collection', 'emaki=odin',
        '--require', 'odin/font_catalog', '--forbid-tests-under', 'odin')
    # Private access must be rejected. A positive control proves the harness compiles.
    neg = D / 'neg'
    neg.mkdir(exist_ok=True)
    (neg / 'main.odin').write_text(
        'package main\nimport fc "emaki:font_catalog"\nmain :: proc() {\n\t_ = fc.count(nil)\n}\n')
    run('odin', 'build', neg, '-collection:emaki=odin', '-vet', f'-out:{D / "neg-ok"}')
    (neg / 'main.odin').write_text(
        'package main\nimport fc "emaki:font_catalog"\nmain :: proc() {\n\t_, _ = fc.find_key(nil, "x")\n}\n')
    result = run('odin', 'build', neg, '-collection:emaki=odin', f'-out:{D / "neg-bad"}', check=False)
    if result.returncode == 0 or 'find_key' not in result.stdout:
        raise RuntimeError('private find_key access was not rejected')
    SUMMARY.append('package boundary: dependency checks and private-access rejection ran')


def count_tests(output):
    found = re.findall(r'Finished (\d+) tests?', output)
    return int(found[-1]) if found else 0


def odin_tests():
    targets = [('font_catalog', P), ('font_catalog_external', Path('tests/font_catalog')),
               ('typography', Path('odin/typography')), ('rich_layout', Path('odin/rich_layout')),
               ('rich_layout_integration', Path('tests/rich_layout_integration'))]
    for name, path in targets:
        for mode in ('-debug', '-o:speed'):
            tag = 'debug' if mode == '-debug' else 'speed'
            result = run('odin', 'test', path, '-collection:emaki=odin', '-vet', mode,
                         '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', f'-out:{D / (name + "-" + tag)}')
            SUMMARY.append(f'odin test {name} {tag}: {count_tests(result.stdout)} tests passed')


def build_replay(root, tag, mode):
    out = D / f'replay-{tag}'
    run('odin', 'build', root / 'odin/font_catalog/replay', f'-collection:emaki={root / "odin"}', '-vet',
        '-vet-packages:main', mode, f'-out:{out}')
    return out


MUTANTS = [
    # name, file, old, new, predicted mismatching field
    ('first-wins', 'catalog.odin', 'return a.ordinal < b.ordinal', 'return a.ordinal > b.ordinal', 'fam'),
    ('system-stop', 'catalog.odin',
     '\tcase "system-ui", "-apple-system", "blinkmacsystemfont", ".applesystemuifont":\n\t\treturn .System, ""',
     '\tcase "system-ui", "-apple-system", "blinkmacsystemfont", ".applesystemuifont":\n\t\treturn .Continue, ""',
     'sys'),
    ('generic-order', 'catalog.odin',
     'SANS_CHAIN := [?]string{"helvetica neue", "inter", "arial", "segoe ui"}',
     'SANS_CHAIN := [?]string{"arial", "inter", "helvetica neue", "segoe ui"}', 'fam'),
    ('nil-handling', 'catalog.odin',
     '\tif catalog == nil {\n\t\tif len(list.names) == 0 {',
     '\tif catalog == nil {\n\t\tif true {', 'fam'),
    ('clamp', 'catalog.odin', 'if weight > 900 {', 'if weight > 1000 {', 'w2'),
    ('channel-order', 'color.odin',
     'r, g, b := f64(color[0]), f64(color[1]), f64(color[2])',
     'r, g, b := f64(color[0]), f64(color[2]), f64(color[1])', 'h12'),
]


def copy_tree(root):
    for rel in ('odin/typography', 'odin/font_catalog', 'vendor/raven/quint-odin'):
        shutil.copytree(rel, root / rel, ignore=shutil.ignore_patterns('replay-*', '.raven', '*.log'))


def mutations(traces):
    mut_root = D / 'mutants'
    summary = []
    for name, filename, old, new, field in MUTANTS:
        root = mut_root / name
        if root.exists():
            shutil.rmtree(root)
        copy_tree(root)
        target = root / 'odin/font_catalog' / filename
        text = target.read_text()
        if text.count(old) != 1:
            raise RuntimeError(f'mutant {name}: pattern must occur exactly once')
        target.write_text(text.replace(old, new))
        # A mutant that fails to compile proves nothing, so compilation must succeed.
        binary = build_replay(root, 'mutant-' + name, '-debug')
        result = run(binary, *traces, check=False)
        if result.returncode == 0:
            raise RuntimeError(f'mutant {name} survived')
        if not re.search(rf'field {field}\b', result.stdout):
            raise RuntimeError(f'mutant {name} did not fail at predicted observation {field}')
        summary.append(f'{name} killed at {field}')
    SUMMARY.append('mutants: ' + '; '.join(summary))


def main():
    LOG.write_text('')
    before = digest(sources())
    package_checks()
    run(RAVEN, 'lean', 'prove', P / 'proofs/Verified.lean')
    SUMMARY.append('lean: Verified.lean accepted (abstract selection and weight decisions only)')
    run(RAVEN, 'quint', 'check', MODEL)
    run('quint', 'test', MODEL, '--backend', 'rust', '--seed=12345', '--match', '_run$',
        '--out-itf', D / '{test}.itf.json')
    traces = sorted(D.glob('*_run.itf.json'))
    if len(traces) < 6:
        raise RuntimeError(f'expected at least six directed witnesses, found {len(traces)}')
    for trace in traces:
        if not trace.stat().st_size:
            raise RuntimeError(f'empty witness: {trace}')
    pristine = {t: t.read_bytes() for t in traces}
    replay = build_replay(Path('.'), 'debug', '-debug')
    run(replay, *traces)
    build_replay(Path('.'), 'speed', '-o:speed')
    run(D / 'replay-speed', *traces)
    SUMMARY.append(f'directed replay: {len(traces)} ITF traces in debug and speed builds')
    mutations(traces)
    # Restoration: sources are byte identical and the pristine replay still passes.
    if digest(sources()) != before:
        raise RuntimeError('sources changed during mutation controls')
    for trace, data in pristine.items():
        if trace.read_bytes() != data:
            raise RuntimeError(f'witness changed: {trace}')
    run(replay, *traces)
    env = dict(os.environ, RAVEN_RUNNER=str(P / 'replay'))
    for seed in ('17', '693747'):
        run(RAVEN, 'quint', 'test', MODEL, 'safe', '100', '30', seed, env=env)
        SUMMARY.append(f'seeded replay: seed {seed}, 100 walks, depth 30')
    run('quint', 'run', MODEL, '--invariant=safe', '--max-samples=1000', '--max-steps=30',
        '--seed=12345', '--backend', 'rust')
    odin_tests()
    if digest(sources()) != before:
        raise RuntimeError('sources changed during the run')
    print('font_catalog summary')
    for line in SUMMARY:
        print(' ', line)
    print('  log', LOG)
    print('Not verified here: bit equivalence with GPUI Into<Hsla>, final pixels, '
          'native matching beyond the installed fonts of the Odin tests, provider font ordering equal to GPUI.')


if __name__ == '__main__':
    main()
