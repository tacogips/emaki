"""Compare 1,024 card routes with the stored routes of the original Rust code."""
from pathlib import Path
from subprocess import check_output, run
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parents[1] / "scripts"))
sys.path.append(str(HERE.parent))
import check_modes  # noqa: E402
import recorded  # noqa: E402


def compare(data, actual):
    want, got = ([line.split() for line in text.decode().splitlines()] for text in (data, actual))
    assert len(want) == len(got) == 1024, (len(want), len(got))
    for n, (a, b) in enumerate(zip(want, got)):
        # ports, two rectangles and the number of points; then points, directions, label and bounds
        assert a[:2] == b[:2] and list(map(float, a[2:11])) == list(map(float, b[2:11])), f"row {n}: {a[:11]} {b[:11]}"
        assert len(a) == len(b) == 11 + 2 * int(a[10]) + 10, f"row {n}: {len(a)} and {len(b)} fields"
        for i, (x, y) in enumerate(zip(a[11:], b[11:])):
            assert abs(float(x) - float(y)) <= 1e-9, f"row {n}, component {i}: Rust {x} Odin {y}"
    assert len({tuple(row[:2]) for row in want}) == 16


if __name__ == "__main__":
    rows = recorded.load(HERE / "recorded", "routes.txt")
    with TemporaryDirectory() as tmp:
        for mode in check_modes.modes():
            exe = Path(tmp) / mode
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True, timeout=1800)
            actual = check_output([exe], timeout=1800)
            compare(rows, actual)
            print(f"1024 routes agree with Rust across 16 ordered port pairs (-o:{mode})", flush=True)
    recorded.reject_changed_answer(lambda data: compare(data, actual), rows, rb"\A(?:\S+ ){11}-?(\d)", "row 0, component 0")
