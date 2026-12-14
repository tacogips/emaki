"""Compare both Odin builds against Rust, including the exact tie breaks."""
from subprocess import run
from reference import HERE, WORK, generate

cases = generate()
for mode in ('none', 'speed'):
    exe = WORK / f'odin-diff-{mode}'
    run(['odin', 'build', HERE, '-vet', f'-o:{mode}', f'-out:{exe}'], check=True)
    run([exe, cases], check=True)
