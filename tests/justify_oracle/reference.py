"""Build the original total-fit solver without fetching crates."""
from pathlib import Path
from subprocess import check_output, run

BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
HERE = Path(__file__).resolve().parent
WORK = Path('.raven/justify-oracle')


def generate():
    (WORK / 'justify').mkdir(parents=True, exist_ok=True)
    for name in ('justify.rs', 'justify/pretty.rs', 'justify/solve.rs'):
        src = check_output(['git', 'show', f'{BASE}:crates/emaki-core/src/{name}'])
        (WORK / name).write_bytes(src)
    (WORK / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = WORK / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024',
         '-O', WORK / 'main.rs', '-o', exe], check=True)
    data = check_output([exe])
    rows = data.splitlines()
    assert len(rows) == 1024
    lines = 0
    for i, row in enumerate(rows):
        fields = list(map(int, row.split()))
        assert fields[0] == i
        lines += fields[1]
        pos = 4 + 14*fields[1]
        assert len(fields) == pos + 1 + 2*fields[pos]
    print(f'Rust total-fit: {len(rows)} paragraphs, {lines} lines')
    path = WORK / 'cases.txt'
    path.write_bytes(data)
    return path


if __name__ == '__main__':
    generate()
