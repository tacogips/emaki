"""Use the exact viewport and heightmap modules and the reader LOD helper."""
from pathlib import Path
from subprocess import check_output, run
from tempfile import TemporaryDirectory
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
HERE = Path(__file__).resolve().parent


def source(crate, name):
    return check_output(['git', 'show', f'{BASE}:crates/emaki-{crate}/src/{name}.rs'])


def generate(root):
    (root / 'viewport.rs').write_bytes(source('pdf-gpui', 'viewport'))
    (root / 'heightmap.rs').write_bytes(source('core', 'heightmap'))
    reader = source('pdf-gpui', 'reader_view')
    start = reader.index(b'pub fn visible_pages(')
    end = reader.index(b'fn clamp_zoom(', start)
    prelude = b"use crate::heightmap::Heightmap; use std::ops::Range; pub struct NormPt {pub x:u16,pub y:u16}\n"
    (root / 'reader_view.rs').write_bytes(prelude + reader[start:end])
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
            exe = root / f'viewport-{mode}'
            run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
            run([exe, cases], check=True)
