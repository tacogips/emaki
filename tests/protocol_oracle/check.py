"""Compare protocol with the stored answers of the original Rust code."""
from pathlib import Path
from subprocess import run
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.append(str(ROOT / "scripts"))
sys.path.append(str(ROOT / "tests"))
import check_modes  # noqa: E402
import recorded  # noqa: E402


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        files = recorded.unpack(HERE / "recorded", tmp)
        cases = files['cases.tsv']
        frames = [line.split(b"\t", 2)[:2] for line in cases.read_bytes().splitlines()]
        assert {bytes.fromhex(frame.decode())[4] for op, frame in frames if op != b"reset"} == set(range(1, 21))
        for mode in check_modes.modes():
            exe = Path(tmp) / f"compare-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
            run([exe, cases], check=True)
        recorded.reject_changed_file(cases, rb"^select\t\w+\tselection\t0\t(\d+)\t", [exe, cases], 'Step 1 Rust')
