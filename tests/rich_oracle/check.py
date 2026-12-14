"""Compare Rust mappings, f32 metrics and playback against both Odin builds."""
from subprocess import run
from reference import HERE, WORK, generate

cases = generate()
for mode in ('none', 'speed'):
    exe = WORK / f'odin-rich-{mode}'
    run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
    run([exe, cases], check=True)
