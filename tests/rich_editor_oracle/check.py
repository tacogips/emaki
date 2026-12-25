"""Run the original Rust key map and movement logic as an external oracle."""
import runpy
from pathlib import Path
from subprocess import run
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

HERE = Path(__file__).resolve().parent
WORK = Path(".raven/rich-editor-oracle")
base = runpy.run_path(str(HERE.parent / "rich_commands_oracle/check.py"))
RUST = base["RUST"]


def reference():
    WORK.mkdir(parents=True, exist_ok=True)
    core = WORK / "libemaki_core.rlib"
    # Keep the Rust checkout separate from the command oracle for parallel builds.
    import tarfile
    from subprocess import check_output
    from io import BytesIO
    root = check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip()
    raw = check_output(["git", "-C", root, "archive", base["BASE"], "crates/emaki-core/src"])
    with tarfile.open(fileobj=BytesIO(raw)) as tar:
        tar.extractall(WORK, filter="data")
    run([*RUST, "--crate-type=rlib", "--crate-name=emaki_core",
         WORK/"crates/emaki-core/src/lib.rs", "-o", core], check=True)
    inp = base["source"]("input")
    src = inp[:inp.index("#[cfg(test)]")] + inp[inp.index("use emaki_core::doc"):inp.index("/// Dispatch a command using text supplied")]
    main = WORK/"main.rs"
    main.write_text(src.replace("Range as DocRange, ", "") + (HERE/"reference.rs").read_text())
    exe = WORK/"reference"
    run([*RUST, str(main), "--extern", f"emaki_core={core}", "-o", exe], check=True)
    cases = WORK/"events.bin"
    with cases.open("wb") as output:
        run([exe], stdout=output, check=True)
    assert cases.read_bytes().count(b"\0") == 4096
    return cases


if __name__ == "__main__":
    cases = reference()
    if sys.argv[1:] != ["--reference-only"]:
        for mode in check_modes.modes():
            exe = WORK/f"check-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
            run([exe, cases], check=True)
