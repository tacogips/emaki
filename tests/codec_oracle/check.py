"""Compare canonical bytes, rejection offsets and messages with Rust."""
from subprocess import check_output, run
from tempfile import TemporaryDirectory
import sys
from pathlib import Path
HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parents[1] / "scripts"))
sys.path.append(str(HERE.parent))
import check_modes  # noqa: E402
import recorded  # noqa: E402


def compare(wanted, actual):
    expected, got = wanted.split(b'\n'), actual.split(b'\n')
    assert len(expected) == len(got), (len(expected), len(got))
    for i, (left, right) in enumerate(zip(expected, got), 1):
        if left != right:
            pos = next((p for p, (a, b) in enumerate(zip(left, right)) if a != b),
                       min(len(left), len(right)))
            area = slice(max(0, pos-32), pos+72)
            raise AssertionError((i, pos, left[area], right[area]))


def main():
    with TemporaryDirectory() as tmp:
        files = recorded.unpack(HERE / "recorded", tmp)
        expected = files["expected.tsv"].read_bytes()
        accepted = sum(row.startswith(b"ok\t") for row in expected.splitlines())
        assert accepted >= 1041 and len(expected.splitlines()) - accepted > 60
        limits = files["limits.tsv"].read_bytes().splitlines(keepends=True)
        assert len(limits) == 5 and all(row.startswith(b"ok\t") for row in limits)
        limit_answers = limits[0] + b"".join(
            f"error\t{offset}\tlimit exceeded\n".encode() for offset in (1641, 1641, 11, 11))
        rich = HERE.parent / "rich_blocks/recorded"
        rich_source = Path(tmp) / "rich-blocks.jsonl"
        rich_source.write_bytes(recorded.load(rich, "source.json") + b"\n")
        rich_answer = b"ok\t" + recorded.load(rich, "rust-document.json") + b"\n"

        for mode in check_modes.modes():
            exe = Path(tmp) / f"codec-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
            # The original decoder reopened these exact accepted and edited bytes during recording.
            compare(files["edited.tsv"].read_bytes(), check_output([exe, files["source.jsonl"], "--edit"]))
            actual = check_output([exe, files["source.jsonl"]])
            compare(expected, actual)
            compare(limit_answers, check_output([exe, files["limits.jsonl"]]))
            compare(files["window.tsv"].read_bytes(), check_output([exe, files["window.jsonl"]]))
            rich_actual = check_output([exe, rich_source])
            compare_rich(rich_answer, rich_actual)
            print(f"{mode}: {accepted} accepted documents, with edit, window, rich blocks and budget checks")
        recorded.reject_changed_answer(lambda data: compare(data, actual), expected,
                                       rb'\Aok\t\{"forma(t)', "(1, ")
        recorded.reject_changed_answer(lambda data: compare_rich(b"ok\t" + data + b"\n", rich_actual),
                                       rich_answer[3:-1], rb'\A\{"forma(t)', "rich_blocks document")


def compare_rich(expected, actual):
    try:
        compare(expected, actual)
    except AssertionError as error:
        raise AssertionError(f"rich_blocks document: {error}") from error


if __name__ == "__main__":
    main()
