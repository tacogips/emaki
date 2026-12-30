"""Compare rich with the stored answers of the original Rust code."""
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
        cases = files['cases.csv']
        for mode in check_modes.modes():
            exe = Path(tmp) / f"compare-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
            run([exe, cases], check=True)
        recorded.reject_changed_file(cases, rb"^S(?:,\d+){7},([2-9])$", [exe, cases], 'got == s')
        recorded.reject_changed_file(cases, rb"^E(?:,\d+){4},([2-9])$", [exe, cases], 'u64(got.pos) + 1 == v[4]')
        recorded.reject_changed_file(cases, rb"^M(?:,\d+){5},(\d+)$", [exe, cases], 'm == rich.Element_Metrics')
        recorded.reject_changed_file(cases, rb"^P(?:,\d+){9},(\d+),", [exe, cases], 'rich.position_ms(p) == v[9]')
