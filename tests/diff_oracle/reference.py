"""Generate exact Myers edit scripts and alignment vectors from pinned Rust."""
from pathlib import Path
from subprocess import check_output, run

HERE = Path(__file__).resolve().parent
WORK = Path('.raven/diff-oracle')
BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'


def generate():
    WORK.mkdir(parents=True, exist_ok=True)
    source = check_output(['git', 'show', f'{BASE}:crates/emaki-core/src/diff.rs'])
    (WORK / 'diff.rs').write_bytes(source)
    (WORK / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = WORK / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024',
         '-O', WORK / 'main.rs', '-o', exe], check=True)
    data = check_output([exe])
    assert data.count(b'D,') == 133**2 and data.count(b'H,') == 6**4
    path = WORK / 'cases.csv'
    path.write_bytes(data)
    return path


if __name__ == '__main__':
    print(generate())
