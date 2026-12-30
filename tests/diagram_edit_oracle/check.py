"""Compare typed editor observations with the original Rust program's recorded answers."""
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent
sys.path.append(str(ROOT.parents[1] / "scripts"))
sys.path.append(str(ROOT.parent))
import check_modes  # noqa: E402
import recorded  # noqa: E402


def compare_editor(data, actual):
    expected = data.splitlines()
    assert len(expected) == 64 * 48
    for i, (want, got) in enumerate(zip(expected, actual.splitlines(), strict=True)):
        assert want == got, f"seed {i//48} step {i%48}: Rust {want!r} Odin {got!r}"


def check_editor(work, files):
    expected = files["observe.txt"].read_bytes()
    for mode in check_modes.modes():
        exe = work / f"observe-{mode}"
        subprocess.run(["odin", "build", ROOT, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
        actual = subprocess.check_output([exe])
        compare_editor(expected, actual)
        print(f"{64 * 48} editor transitions matched (-o:{mode})")
    recorded.reject_changed_answer(lambda data: compare_editor(data, actual), expected,
                                   rb"\A\S+ -?(\d)", "seed 0 step 0")


def compare_jsonl(expected, actual, pass_number):
    if expected != actual:
        i = next((i for i, (a, b) in enumerate(zip(expected, actual)) if a != b),
                 min(len(expected), len(actual)))
        raise AssertionError(f"pass {pass_number} byte {i}: expected {expected[i:i+80]!r}, got {actual[i:i+80]!r}")


def check_jsonl(work, files):
    expected = files["roundtrip.jsonl"].read_bytes()
    for mode in check_modes.modes():
        exe = work / f"jsonl-{mode}"
        subprocess.run(["odin", "build", ROOT / "jsonl", "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
        actual = subprocess.check_output([exe, files["fixture.jsonl"]])
        compare_jsonl(expected, actual, 1)
        compare_jsonl(expected, subprocess.check_output([exe, files["roundtrip.jsonl"]]), 2)
        print(f"Matched both JSONL passes, {len(actual)} output bytes (-o:{mode})")
    recorded.reject_changed_answer(lambda data: compare_jsonl(data, actual, 1), expected, -1, "pass 1 byte")


if __name__ == "__main__":
    from command.cases import check_commands
    from svg.cases import check_svg

    checks = {"edit": check_editor, "jsonl": check_jsonl, "svg": check_svg, "command": check_commands}
    mode = sys.argv[1] if len(sys.argv) == 2 else "edit"
    if mode not in checks:
        raise SystemExit("expected edit, jsonl, svg or command")
    with TemporaryDirectory() as tmp:
        work = Path(tmp)
        # SVG documents are unpacked under their recorded names for diagnostics.
        files = recorded.unpack(ROOT / "recorded", work)
        checks[mode](work, files)
