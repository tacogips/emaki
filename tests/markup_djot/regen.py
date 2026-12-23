"""Builds the pinned Rust reference offline and writes CANDIDATE observations under .raven.

    python3 -B tests/markup_djot/regen.py

It never writes under tests/. A reviewer checks the candidate and the pinned module against
`git show 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-markup/src/djot.rs`, then
copies reference.txt and pins.json into tests/markup_djot. Needs cargo and the cached
jotdown 0.10.0 archive. It does not download.
"""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import compare

ROOT = compare.HERE.parents[1]


def output(argv, env=None):
    return subprocess.run(argv, check=True, env=env, stdout=subprocess.PIPE, timeout=600).stdout


def main():
    compare.validate_manifest()
    cargo_home = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo"))
    crates = list(cargo_home.glob("registry/cache/*/jotdown-0.10.0.crate"))
    if not crates or any(compare.digest(c.read_bytes()) != compare.CRATE_SHA256 for c in crates):
        raise SystemExit("the cached jotdown 0.10.0 archive is missing or differs from its pin")
    (ROOT / ".raven").mkdir(exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix="markup-djot-reference-", dir=ROOT / ".raven")).resolve()
    (run / "tmp").mkdir()
    shutil.copytree(compare.HERE / "reference", run / "crate")
    (run / "cases.txt").write_text(compare.case_lines())
    env = {**os.environ, "CARGO_TARGET_DIR": str(run / "target"), "TMPDIR": str(run / "tmp"),
           "TMP": str(run / "tmp"), "TEMP": str(run / "tmp")}
    subprocess.run(["cargo", "build", "--offline", "--release", "--manifest-path", str(run / "crate/Cargo.toml")],
                   check=True, env=env, timeout=600)
    binary = run / "target/release/emaki-djot-reference"
    first, second = (output([str(binary), str(run / "cases.txt")], env) for _ in range(2))
    if first != second:
        raise SystemExit("two reference runs differ")
    compare.check_inventory(compare.parse_records(first.decode()), "candidate")
    (run / "reference.txt").write_bytes(first)
    pins = {"djot.rs": compare.digest(compare.SOURCE.read_bytes()), "jotdown": compare.CRATE_SHA256,
            "reference.txt": compare.digest(first),
            "cargo": output(["cargo", "--version"], env).decode().strip(),
            "rustc": output(["rustc", "--version"], env).decode().strip()}
    (run / "pins.json").write_text(json.dumps(pins, indent=1) + "\n")
    if compare.REFERENCE.is_file() and compare.REFERENCE.read_bytes() != first:
        raise SystemExit(f"candidate differs from the reviewed snapshot, review {run}")
    print(f"candidate observations for review in {run}")


if __name__ == "__main__":
    main()
