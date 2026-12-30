"""Compare exact formatting and UTF-8 offsets against the pre-port version."""
from collections import Counter
import json
from pathlib import Path
import subprocess as sp
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parent))
sys.path.append(str(HERE.parents[1] / "scripts"))
import check_modes  # noqa: E402
import recorded  # noqa: E402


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


def compare(data, odin):
    counts = Counter()
    for number, (lang, text, status, value) in enumerate(json.loads(data), 1):
        expected = status, value.encode() if status == "ok" else value
        counts[lang, status] += 1
        if lang == "json" and status == "ok":
            assert json.loads(text) == json.loads(expected[1])
        actual = run(odin, lang, text, number)
        assert expected == actual, (lang, text, expected, actual)
    assert counts["json", "error"] == 22 and counts["json", "ok"] == 75
    assert sum(counts.values()) == 285
    print(sum(counts.values()), "cases", counts)


def main():
    mode, = sys.argv[1:]
    if mode not in check_modes.modes():
        raise ValueError(mode)
    data = recorded.load(HERE / "recorded", "cases.json")
    with tempfile.TemporaryDirectory() as tmp:
        odin = Path(tmp) / "odin"
        sp.run(["odin", "build", "odin/format/oracle", "-vet", f"-o:{mode}", f"-out:{odin}"], check=True)
        check_cli(odin)
        compare(data, odin)
        rows = json.loads(data)
        rows[0][3] = "x"
        try:
            compare(json.dumps(rows), odin)
        except AssertionError as error:
            assert "'plain', ''" in str(error), error
            print(f"changed answer refused: {error}")
        else:
            raise AssertionError("changed format answer was accepted")


if __name__ == "__main__":
    main()
