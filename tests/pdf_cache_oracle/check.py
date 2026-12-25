"""Compile the original cache policy with inert image handles and observable cancellation."""
from pathlib import Path
from subprocess import check_output, run
from tempfile import TemporaryDirectory
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
HERE = Path(__file__).resolve().parent


def generate(root):
    src = check_output(['git','show',f'{BASE}:crates/emaki-pdf-gpui/src/cache.rs']).decode()
    # The display bridge lives between two CacheCore impl blocks.
    policy = (src[src.index('use std::'):src.index('pub trait AtlasEvictor')]
              + src[src.index('pub enum CacheLookup'):src.index('pub fn rgba_to_render_image')]
              + src[src.index('struct Consumer {'):src.index('pub struct PageBitmapCache')]
              + src[src.rindex('impl CacheCore {'):])
    (root / 'policy.rs').write_text(policy)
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
            exe = root / f'cache-{mode}'
            run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
            run([exe, cases], check=True)
