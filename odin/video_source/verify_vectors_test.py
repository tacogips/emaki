"""Run against a completed, pristine verify_vectors.py evidence directory."""
from pathlib import Path
import sys
from verify_vectors import parse, compare, audit
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402


def rejects(fn, *args):
    try:
        fn(*args)
    except ValueError:
        return
    raise AssertionError(f"{fn.__name__} accepted a corrupt record")


def test_controls(work):
    proof = (work / "axioms").read_text()
    audit(proof)
    rejects(audit, proof.split("\n", 1)[1])
    rejects(audit, proof.replace("propext", "sorryAx", 1))
    rows = (work / "oracle").read_text()
    expected = parse(rows)
    for mode in check_modes.modes():
        compare(expected, parse((work / ("rows-"+mode)).read_text()))
    head, rest = rows.split("\n", 1)
    rejects(parse, rest)
    rejects(parse, rows + head + "\n")
    rejects(parse, head.replace("route ", "route 0 ", 1) + "\n" + rest)
    rejects(parse, head.replace("route ", "route 18446744073709551616", 1) + "\n" + rest)
    rejects(parse, "\n".join(line for line in rows.splitlines() if not line.startswith("opacity ")))
    altered = dict(expected)
    key = next(iter(expected))
    altered[key] = " ".join("1" if value == "0" else "0"
                            for value in expected[key].split())
    rejects(compare, expected, altered)
    altered["route 0"] = altered.pop(key)
    rejects(compare, expected, altered)
    print("9 negative controls rejected after clean proof and both clean builds")


if __name__ == "__main__":
    test_controls(Path(sys.argv[1]))
