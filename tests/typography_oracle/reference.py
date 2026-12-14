"""Build the original typography module without fetching crates."""
from pathlib import Path
from subprocess import check_output, run

BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
HERE = Path(__file__).resolve().parent
WORK = Path('.raven/typography-oracle')


def generate():
    WORK.mkdir(parents=True, exist_ok=True)
    for name in ('typography.rs',):
        src = check_output(['git', 'show', f'{BASE}:crates/emaki-core/src/{name}'])
        (WORK / name).write_bytes(src)
    (WORK / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = WORK / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024',
         '-O', WORK / 'main.rs', '-o', exe], check=True)
    data = check_output([exe])
    path = WORK / 'cases.bin'
    path.write_bytes(data)
    return path


if __name__ == '__main__':
    generate()
