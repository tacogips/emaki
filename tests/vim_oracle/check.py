"""Compare controller effects, consumption and snapshot after every host event."""
from subprocess import check_output, run
from reference import HERE, WORK, generate

generate()
actions = WORK / "actions.csv"
expected = (WORK / "rust.csv").read_bytes().splitlines()
for mode in ("none", "speed"):
    exe = WORK / f"odin-vim-{mode}"
    run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
    results = check_output([exe, actions]).splitlines()
    for i, (rust, odin, row) in enumerate(zip(expected, results, actions.read_bytes().splitlines(), strict=True)):
        if rust != odin:
            raise SystemExit(f"Event {i} {row!r}\nRust {rust!r}\nOdin {odin!r}")
    print(f"Matched {len(results)} Rust controller responses (-o:{mode})")
