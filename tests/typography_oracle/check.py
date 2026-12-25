"""Compare Rust typography against both Odin builds."""
from subprocess import check_output, run
from reference import HERE, WORK, generate
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

cases = generate()
tables = WORK / 'tables'
run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024', '-O',
     HERE / 'tables.rs', '-o', tables], check=True)
if check_output([tables]) != (HERE.parents[1] / 'odin/typography/tables.odin').read_bytes():
    raise RuntimeError(f'Unicode data differs. Regenerate with {tables} > odin/typography/tables.odin')
for mode in check_modes.modes():
    exe = WORK / f'odin-typography-{mode}'
    run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
    run([exe, cases], check=True)
