"""Compare full history, composer, selection, navigation and IDs after each action."""
from pathlib import Path
from random import Random
from subprocess import check_output, run
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

BASE = "6937479572a8e8fa83aecd514469fa73a44d409d"
ROOT = Path(__file__).resolve().parent
WORK = Path(".raven/stream-oracle")


def inputs(seed):
    rng = Random(seed)
    yield 0,
    yield 6, 99
    yield 2,
    yield 1, 0, 0, 999, 2, "あ🌙"
    yield 1, 1, 3, 0, 0, "invalid boundary"
    yield 1, 3, 7, 1, 4, "い"
    yield 2,
    yield 3,
    yield 3,
    yield 4, 1, 0, 0, 0, "初"
    yield 4, 2, 0, 0, 0, "別"
    yield 6, 99
    yield 5, 1
    yield 4, 1, 0, 0, 0, "late"
    yield 4, 0, 0, 0, 0, "user"
    yield 4, 2, 0, 0, 0, "続"
    for _ in range(112):
        op = rng.choice([1, 1, 1, 2, 3, 4, 4, 4, 5, 6])
        a = rng.choice([0, 0, 1, 2, 3, 8, 999, rng.randrange(16)])
        b = rng.choice([0, a, a + 1, rng.randrange(12)])
        text = rng.choice(["", "x", "日本語", "e\u0301", "\r\n", "\0", "🙂", " ", "abc" * 80])
        yield op, a, b, rng.randrange(32), rng.randrange(32), text


def encode(row):
    op, a, b, anchor, head, text = row + (0, 0, 0, 0, "")[len(row)-1:]
    return f"{op},{a},{b},{anchor},{head},{text.encode().hex()}\n"


def reference(data):
    (WORK / "vim").mkdir(exist_ok=True, parents=True)
    for module in ["doc.rs", "stream.rs", "vim.rs", "vim/motions.rs"]:
        (WORK / module).write_bytes(check_output(["git", "show", f"{BASE}:crates/emaki-core/src/{module}"]))
    (WORK / "reference.rs").write_bytes((ROOT / "reference.rs").read_bytes())
    exe = WORK / "rust-stream"
    run(["mise", "x", "rust@1.100.1", "--", "rustc", "--edition=2024",
         WORK / "reference.rs", "-o", exe], check=True)
    return check_output([exe], input=data).splitlines()


def check():
    cases = [(seed, i, row) for seed in range(32) for i, row in enumerate(inputs(seed))]
    data = "".join(encode(row) for _, _, row in cases).encode()
    path = WORK / "actions.csv"
    expected = reference(data)
    path.write_bytes(data)
    for mode in check_modes.modes():
        exe = WORK / "odin-stream"
        run(["odin", "build", ROOT, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
        actual = check_output([exe, path]).splitlines()
        for case, rust, odin in zip(cases, expected, actual, strict=True):
            if rust != odin:
                raise SystemExit(f"seed/step/input {case!r}\nRust {rust!r}\nOdin {odin!r}")
        print(f"Matched Rust after {len(cases)} stream actions (-o:{mode})")


if __name__ == "__main__":
    check()
