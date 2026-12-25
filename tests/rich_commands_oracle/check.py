"""Compile the exact display-independent command handlers from the Rust baseline."""
from pathlib import Path
from subprocess import check_output, run
import sys
import tarfile
from io import BytesIO
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

HERE = Path(__file__).resolve().parent
BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
WORK = Path('.raven/rich-commands-oracle')
KIT = 'crates/emaki-gpui/src/kit'
RUST = ['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024', '-Adead_code']


def source(name):
    return check_output(['git', 'show', f'{BASE}:{KIT}/{name}.rs']).decode()


def reference():
    WORK.mkdir(parents=True, exist_ok=True)
    root = check_output(['git', 'rev-parse', '--show-toplevel'], text=True).strip()
    raw = check_output(['git', '-C', root, 'archive', BASE, 'crates/emaki-core/src'])
    with tarfile.open(fileobj=BytesIO(raw)) as tar:
        tar.extractall(WORK, filter='data')
    core = WORK / 'libemaki_core.rlib'
    run([*RUST, '--crate-type=rlib', '--crate-name=emaki_core',
         WORK / 'crates/emaki-core/src/lib.rs', '-o', core], check=True)
    hist = source('rich_editor')
    hist = hist[hist.index('use std::collections::VecDeque;'):].split('#[cfg(test)]')[0]
    ime = source('input')
    ime = (ime[:ime.index('pub fn bytes_range_to_utf16')].rstrip() + '\n'
           + ime[ime.index('pub fn bytes_range_to_utf16'):].split('\n}')[0] + '\n}\n'
           + ime[ime.index('use emaki_core::doc'):ime.index('use emaki_core::editor::EditorEngine;')]
           + 'use emaki_core::editor::EditorEngine;\n'
           + ime[ime.index('pub fn text_for_range'):ime.index('/// IME replacement with synchronous')])
    (WORK / 'input.rs').write_text(ime)
    (WORK / 'history.rs').write_text(hist)
    (WORK / 'commands.rs').write_text(source('rich_editor/commands'))
    (WORK / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = WORK / 'reference'
    run([*RUST, WORK / 'main.rs', '--extern', f'emaki_core={core}', '-o', exe], check=True)
    cases = WORK / 'cases.tsv'
    with cases.open('wb') as output:
        run([exe], stdout=output, check=True)
    return cases


if __name__ == '__main__':
    cases = reference()
    if sys.argv[1:] != ['--reference-only']:
        for mode in check_modes.modes():
            exe = WORK / f'check-{mode}'
            run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
            run([exe, cases], check=True)
