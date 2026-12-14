"""Generate deterministic Vim controller inputs and expected per-event Rust replies.

Selection and document are host inputs. Keep text fixed in each sequence to
isolate the controller and compare the returned effect before host application.
"""
from pathlib import Path
from random import Random
from subprocess import check_output, run

BASE = "6937479572a8e8fa83aecd514469fa73a44d409d"
WORK = Path(".raven/vim-oracle")
HERE = Path(__file__).resolve().parent
TEXTS = ["", "\n\n", "one\ntwo\nthree", "é_中！🙂\nβ", " 日本語\r\n\tあ\n",
         "e\u0301\u2003𐐀\x00。", "x\u00a0_9\n  \nZ", "aa\n日 日\naa"]
KEYS = list("hjklwbe0^$GgHMLiIaAroORxXudcyYpPvVnN:/?1239_!日🙂") + [
    "enter", "backspace", "escape", "left", "space", "unknown", "ctrl-r", "ctrl-["]


def events():
    rng = Random(6937479)
    for text in TEXTS:
        offsets = [len(text[:i].encode()) for i in range(len(text) + 1)]
        for head in offsets:
            for key in KEYS:
                yield 0, 0, head, head, "", text
                yield 1, key.startswith("ctrl-"), head, head, key.removeprefix("ctrl-"), text
        for script in ["2dd", "d2d", "c2w", "yypP", "vllx", "Vjy", "ggG", "2g", "99999l",
                       ":w foo", "/日", "?aa", "g2g", "ywP", "10l", "R"]:
            yield 0, 0, 0, 0, "", text
            for key in [*script, "enter", "n", "N", "escape"]:
                yield 1, 0, 0, 0, key, text
        for _ in range(16):
            yield 0, 0, 0, 0, "", text
            for _ in range(64):
                op = rng.choice([1] * 26 + [2, 3, 4, 5])
                key = rng.choice(KEYS)
                yield (op, key.startswith("ctrl-"), rng.choice(offsets), rng.choice(offsets),
                       key.removeprefix("ctrl-"), text)


def generate():
    (WORK / "vim").mkdir(exist_ok=True, parents=True)
    for module in ["doc.rs", "vim.rs", "vim/motions.rs"]:
        (WORK / module).write_bytes(check_output(["git", "show", f"{BASE}:crates/emaki-core/src/{module}"]))
    (WORK / "reference.rs").write_bytes((HERE / "reference.rs").read_bytes())
    exe = WORK / "rust-vim"
    run(["mise", "x", "rust@1.100.1", "--", "rustc", "--edition=2024",
         WORK / "reference.rs", "-o", exe], check=True)
    data = "".join(f"{op},{int(ctrl)},{a},{h},{k.encode().hex()},{t.encode().hex()}\n"
                   for op, ctrl, a, h, k, t in events()).encode()
    result = check_output([exe], input=data)
    if len(result.splitlines()) != len(data.splitlines()):
        raise ValueError("incomplete reference output")
    (WORK / "actions.csv").write_bytes(data)
    (WORK / "rust.csv").write_bytes(result)
    print(f"Generated {len(result.splitlines())} Rust controller replies from {BASE}")


if __name__ == "__main__":
    generate()
