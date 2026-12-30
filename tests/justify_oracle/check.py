"""Compare total-fit and pretty wrapping with the stored answers of the original Rust code."""
from pathlib import Path
from subprocess import run
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parents[1] / "scripts"))
sys.path.append(str(HERE.parent))
import check_modes  # noqa: E402
import recorded  # noqa: E402


def shape(data):
    rows = data.splitlines()
    assert len(rows) == 1024
    for i, row in enumerate(rows):
        fields = list(map(int, row.split()))
        assert fields[0] == i
        pos = 4 + 14*fields[1]
        assert len(fields) == pos + 1 + 2*fields[pos]


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        cases = recorded.unpack(HERE / "recorded", tmp)["cases.txt"]
        shape(cases.read_bytes())
        for mode in check_modes.modes():
            exe = Path(tmp) / f"odin-justify-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
            run([exe, cases], check=True)
        for where, witness in ((rb"^1 (1) ", "paragraph 1 field 1 "), (rb"^1023 .* (\d+)$", "paragraph 1023 field ")):
            recorded.reject_changed_file(cases, where, [exe, cases], witness)
