"""Generate drawing histories and camera conversions from the original Rust."""
from pathlib import Path
from subprocess import check_output, run

HERE = Path(__file__).resolve().parent
WORK = Path('.raven/drawing-oracle')
BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'


def generate():
    WORK.mkdir(parents=True, exist_ok=True)
    for module in ('palette', 'canvas'):
        data = check_output(['git', 'show', f'{BASE}:crates/emaki-core/src/{module}.rs'])
        (WORK / f'{module}.rs').write_bytes(data)
    (WORK / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = WORK / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024',
         '-O', WORK / 'main.rs', '-o', exe], check=True)
    data = check_output([exe])
    assert data.count(b'H,') == 10**4 * 4
    assert data.count(b'C,') == 7**3
    path = WORK / 'cases.csv'
    path.write_bytes(data)
    return path


if __name__ == '__main__':
    print(generate())
