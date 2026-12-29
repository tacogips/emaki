"""Replay vim against the stored answers."""
from pathlib import Path
from subprocess import check_output, run
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parents[1] / "scripts"))
sys.path.append(str(HERE.parent))
import check_modes  # noqa: E402
import recorded  # noqa: E402


def compare(expected, actual, actions):
    for i, (want, got, row) in enumerate(zip(expected.splitlines(), actual.splitlines(), actions, strict=True)):
        assert want == got, f"Event {i} {row!r}\nRust {want!r}\nOdin {got!r}"


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        files = recorded.unpack(HERE / "recorded", tmp)
        expected = files['rust.csv'].read_bytes()
        actions = files["actions.csv"].read_bytes().splitlines()
        for mode in check_modes.modes():
            exe = Path(tmp) / f"compare-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
            actual = check_output([exe, files["actions.csv"]])
            compare(expected, actual, actions)
            print(f"Matched {len(actual.splitlines())} stored rows (-o:{mode})")
        recorded.reject_changed_answer(lambda data: compare(data, actual, actions), expected,
                                       rb"\A\d+,(\d)", 'Event 0 ')
