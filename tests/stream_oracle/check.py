"""Replay stream against the stored answers."""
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
    assert len(actions) == 4096 and sum(row.startswith(b"0,") for row in actions) == 32
    seed, step = -1, 0
    for row, want, got in zip(actions, expected.splitlines(), actual.splitlines(), strict=True):
        if row.startswith(b"0,"):
            seed, step = seed + 1, 0
        assert want == got, f"seed {seed} step {step} {row!r}\nRust {want!r}\nOdin {got!r}"
        step += 1


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        files = recorded.unpack(HERE / "recorded", tmp)
        expected = files['rust.txt'].read_bytes()
        actions = files["actions.csv"].read_bytes().splitlines()
        for mode in check_modes.modes():
            exe = Path(tmp) / f"compare-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
            actual = check_output([exe, files["actions.csv"]])
            compare(expected, actual, actions)
            print(f"Matched {len(actual.splitlines())} stored rows (-o:{mode})")
        recorded.reject_changed_answer(lambda data: compare(data, actual, actions), expected,
                                       rb"\A-1:(\d)", 'seed 0 step 0')
