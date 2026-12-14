"""Compare the compiled motion classifiers with Rust for every Unicode scalar."""
from pathlib import Path
from subprocess import run

work = Path(".raven/vim-unicode")
work.mkdir(parents=True, exist_ok=True)
root = Path(__file__).resolve().parent
rust = work / "reference"
expected = work / "class.bin"
table = work / "unicode_ranges.odin"
run(["mise", "x", "rust@1.100.1", "--", "rustc", "--edition=2024",
     root / "reference.rs", "-o", rust], check=True)
with table.open("wb") as out:
    run([rust, expected], stdout=out, check=True)
exe = work / "classify"
run(["odin", "build", root, "-vet", f"-out:{exe}"], check=True)
run([exe, expected], check=True)
