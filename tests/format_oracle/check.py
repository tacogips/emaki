"""Compare exact formatting and UTF-8 offsets against the pre-port version."""
from collections import Counter
import json
from pathlib import Path
import random
import subprocess as sp
import sys
import tempfile

BASE = "6937479572a8e8fa83aecd514469fa73a44d409d"


def corpus():
    rng = random.Random(73021)
    for mode in ("plain", "markdown", "rust", "typescript"):
        for text in ("", "\n", "\n\n\n", "\t", "a \t\nb\t\n", "章📚  \n\t\n\n\n次", "a\r\nb\r\n"):
            yield mode, text
        lines = ["", " ", "見出し", "e\u0301", "# 新章", "文 📚", "\t\t"]
        if mode in ("rust", "typescript"):
            lines += ["if (a) {", "} else {", "}", "x = [", "];", "foo(", "));",
                      '// {', 's = "{\\"}";', "x = '}'", "work(); // }"]
        for _ in range(40):
            yield mode, "\n".join(rng.choice(["", "\t", "  "]) + rng.choice(lines)
                                  + rng.choice([" ", "\t", ""]) for _ in range(rng.randrange(1, 25)))
    for item in ('null', 'true', 'false', '-0', '-12.34e+56', ' [ ] ', '{ }', '"\\u3042"',
                 '{"キー":"\\\\ \\" { , ]","数":-3E-7}', '{"a":1,"a":2}', "[" * 48 + "0" + "]" * 48):
        yield "json", item
    for i in range(64):
        obj = {"見出し": [i, [None, True, False], {}, []],
               "文": "".join(rng.choices(' 📖あ\t\n"\\[]{}:,', k=i))}
        yield "json", json.dumps(obj, ensure_ascii=i % 2 == 0, indent=i % 4)
    for bad in ("", " ", "-", "01", "1.", "1e-", "1 2", "fals", "nullx", "[,]", "[1,]",
                "[1 2]", '{"a":}', '{"a" 1}', '"\\q"', '"\\u12G4"', '"a\nb"', '"未完',
                '{"書籍📚":1,}', '{"🔍": [0, 1e+]}', '["本"] あ', '["本",\x00]'):
        yield "json", bad


TIMEOUT_SECONDS = 120


def invoke(exe, args, data, case):
    try:
        return sp.run([exe, *args], input=data, capture_output=True, timeout=TIMEOUT_SECONDS)
    except sp.TimeoutExpired:
        mode = args[0] if args else "<missing>"
        sys.exit(f"format oracle: {exe} mode {mode} input {case} timed out after {TIMEOUT_SECONDS} s")


def run(exe, mode, text, case):
    r = invoke(exe, [mode], text.encode(), case)
    if r.returncode == 0 and not r.stderr:
        r.stdout.decode()
        return "ok", r.stdout
    if r.returncode == 2 and not r.stdout and r.stderr.strip().isdigit():
        offset = int(r.stderr)
        if offset <= len(text.encode()) and r.stderr == f"{offset}\n".encode():
            return "error", offset
    raise RuntimeError((exe, mode, text, r.returncode, r.stdout[:100], r.stderr[:200]))


def check_cli(odin):
    # These inputs cannot be passed to the Rust &str interface.
    prefix = '["日本'.encode()
    for number, bad in enumerate((b"\x80", b"\xc0\xaf", b"\xed\xa0\x80", b"\xf4\x90\x80\x80", b"\xe3\x81"), 1):
        for mode in ("plain", "json", "markdown", "rust", "typescript"):
            r = invoke(odin, [mode], prefix + bad, f"invalid UTF-8 {number}")
            assert not r.stdout and r.stderr, (mode, bad, r)
            if mode == "json":
                assert (r.returncode, r.stderr) == (2, f"{len(prefix)}\n".encode()), r
            else:
                assert r.returncode == 1, r
    for number, args in enumerate(([], ["JSON"], ["plain", "extra"]), 1):
        r = invoke(odin, args, b"{}", f"invalid CLI {number}")
        assert r.returncode == 1 and not r.stdout and r.stderr, r
    # Truncated arrays exercise the validator stack without expanding output.
    assert run(odin, "json", "[" * 65536, "CLI 1") == ("error", 65536)
    assert run(odin, "plain", "A\x00B \n", "CLI 2") == ("ok", b"A\x00B\n")


def main():
    root = Path(sp.check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip())
    Path(".raven").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=".raven") as tmp:
        dest = Path(tmp)
        src = dest / "reference.rs"
        src.write_bytes(Path(__file__).with_name("reference.rs").read_bytes())
        (dest / "format.rs").write_bytes(sp.check_output([
            "git", "-C", root, "show", BASE + ":crates/emaki-core/src/format.rs"]))
        rust = dest / "rust"
        odin = dest / "odin"
        sp.run(["mise", "x", "rust@1.100.1", "--", "rustc", "--edition=2024", src, "-o", rust], check=True)
        mode = sys.argv[1]
        if mode not in ("reference", "none", "speed"):
            raise ValueError(mode)
        if mode != "reference":
            sp.run(["odin", "build", "odin/format/oracle", "-vet", "-o:" + mode, "-out:" + str(odin)], check=True)
            check_cli(odin)
        counts = Counter()
        for number, (lang, text) in enumerate(corpus(), 1):
            expected = run(rust, lang, text, number)
            counts[lang, expected[0]] += 1
            if lang == "json" and expected[0] == "ok":
                assert json.loads(text) == json.loads(expected[1])
            if mode != "reference":
                actual = run(odin, lang, text, number)
                if expected != actual:
                    raise AssertionError((lang, text, expected, actual))
        assert counts["json", "error"] == 22 and counts["json", "ok"] == 75
        assert sum(counts.values()) == 285
        print(mode, sum(counts.values()), "cases", counts)


if __name__ == "__main__":
    main()
