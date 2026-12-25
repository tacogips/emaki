"""Build a fresh binary fixture from the original crate, then replay both Odin builds."""
from pathlib import Path
from subprocess import check_output, run
from tempfile import TemporaryDirectory
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
HERE = Path(__file__).resolve().parent


def generate(root):
    (root / 'charts').mkdir()
    for name in ('mod.rs', 'scale.rs', 'tooltip.rs', 'arc.rs'):
        path = f'{BASE}:crates/emaki-core/src/charts/{name}'
        (root / 'charts' / name).write_bytes(check_output(['git', 'show', path]))
    (root / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = root / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024',
         '-O', root / 'main.rs', '-o', exe], check=True)
    cases = root / 'cases.bin'
    with cases.open('wb') as output:
        run([exe], stdout=output, check=True)
    return cases


if __name__ == '__main__':
    Path('.raven').mkdir(exist_ok=True)
    with TemporaryDirectory(dir='.raven') as tmp:
        root = Path(tmp)
        cases = generate(root)
        for mode in check_modes.modes():
            exe = root / f'charts-{mode}'
            run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
            run([exe, cases], check=True)
