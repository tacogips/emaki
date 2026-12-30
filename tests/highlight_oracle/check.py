"""Replay highlight against the stored answers."""
from pathlib import Path
from subprocess import check_output, run
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parents[1] / "scripts"))
sys.path.append(str(HERE.parent))
import check_modes  # noqa: E402
import recorded  # noqa: E402


def compare(expected, actual):
    assert len(expected.splitlines()) > 1500
    for i, (want, got) in enumerate(zip(expected.splitlines(keepends=True), actual.splitlines(keepends=True), strict=True)):
        assert want == got, f"row {i}: Rust {want!r} Odin {got!r}"


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        files = recorded.unpack(HERE / "recorded", tmp)
        expected = files['expected'].read_bytes()
        documents = [files[name] for name in recorded.bundle(HERE / "recorded", "inputs.json")]
        assert len(documents) == 20
        for mode in check_modes.modes():
            exe = Path(tmp) / f"compare-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True, timeout=1800)
            actual = check_output([exe, *documents], timeout=1800)
            compare(expected, actual)
            print(f"Matched {len(actual.splitlines())} stored rows (-o:{mode})")
        recorded.reject_changed_answer(lambda data: compare(data, actual), expected,
                                       rb"\Aedit0 400(\d)", 'row 0')
