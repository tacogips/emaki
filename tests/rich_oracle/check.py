"""Compare Rust mappings, f32 metrics and playback against both Odin builds."""
from subprocess import run
from reference import HERE, WORK, generate
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

cases = generate()
for mode in check_modes.modes():
    exe = WORK / f'odin-rich-{mode}'
    run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
    run([exe, cases], check=True)
