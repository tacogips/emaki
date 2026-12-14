"""Compile the unmodified Rust modules and emit independent rich-text cases."""
from pathlib import Path
from subprocess import check_output, run

HERE = Path(__file__).resolve().parent
WORK = Path('.raven/rich-oracle')
BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'


def generate():
    (WORK / 'rich').mkdir(parents=True, exist_ok=True)
    for module in ('doc', 'palette', 'canvas', 'rich', 'rich/playback', 'rich/persist',
                   'rich/persist_canvas', 'rich/json'):
        data = check_output(['git', 'show', f'{BASE}:crates/emaki-core/src/{module}.rs'])
        (WORK / f'{module}.rs').write_bytes(data)
    (WORK / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = WORK / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024',
         '-O', WORK / 'main.rs', '-o', exe], check=True)
    data = check_output([exe])
    # 28 edit ranges, four replacements, both span affinities and seven anchors.
    assert data.count(b'S,') == 28 * 4 * 21 * 2
    assert data.count(b'E,') == 28 * 4 * 7
    assert data.count(b'M,') == 9 ** 3
    assert data.count(b'P,') == 9 * 6 * 20
    path = WORK / 'cases.csv'
    path.write_bytes(data)
    return path


if __name__ == '__main__':
    print(generate())
