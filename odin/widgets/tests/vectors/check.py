"""Compare keyed Lean answers to production widgets given only the input columns."""
from pathlib import Path
import re
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[4] / "scripts"))
import check_modes  # noqa: E402

COUNT = 1584
UINT = re.compile(r"(?:0|[1-9][0-9]*)")
INT = re.compile(r"(?:0|-?[1-9][0-9]*)")


def fields(line):
    cols = line.split(" ")
    if any(not value for value in cols):
        raise ValueError("empty field")
    return cols


def parse(line):
    cols = fields(line)
    if len(cols) < 2 or not UINT.fullmatch(cols[0]):
        raise ValueError("invalid key")
    key = int(cols[0])
    if cols[1:] == ["Range"]:
        return key, ("Range",)
    if len(cols) < 3 or cols[1] != "None" or cols[2] not in ("0", "1", "2"):
        raise ValueError(f"bad admission at {key}")
    n = int(cols[2])
    schema = ("u" + ("uiiiibiiiiuuuu" * n) + "uubuu")
    values = cols[2:]
    if len(values) != len(schema):
        raise ValueError(f"wrong field count at {key}")
    typed = ["None"]
    for kind, value in zip(schema, values):
        if kind == "b" and value in ("true", "false"):
            typed.append(value == "true")
        elif kind == "i" and INT.fullmatch(value) and abs(int(value)) <= 8388608:
            typed.append(int(value))
        elif kind == "u" and UINT.fullmatch(value) and int(value) < 2**64:
            typed.append(int(value))
        else:
            raise ValueError(f"invalid field {value!r} at {key}")
    return key, tuple(typed)


def index(lines):
    rows = {}
    for line in lines:
        key, value = parse(line)
        if key in rows:
            raise ValueError(f"duplicate key {key}")
        rows[key] = value
    if rows.keys() != set(range(COUNT)):
        raise ValueError("missing or extra vector keys")
    return rows


def main(out):
    oracle = Path("odin/widgets/proofs/Oracle.lean")
    lean = Path(subprocess.check_output(["mise", "where", "github:leanprover/lean4"], text=True).strip()) / "bin/lean"
    data = subprocess.check_output([lean, "-DwarningAsError=true", "--run", oracle], text=True)
    (out / "oracle.txt").write_text(data)
    inputs, answers = [], []
    for line in data.splitlines():
        raw, answer = line.split("|")
        args = fields(raw)
        if len(args) != 15 or not all(INT.fullmatch(arg) for arg in args) or args[0] != fields(answer)[0]:
            raise ValueError(f"bad input or mismatched key {line!r}")
        inputs.append(raw)
        answers.append(answer)
    expected = index(answers)
    src = out / "inputs.txt"
    src.write_text("\n".join(inputs) + "\n")
    for mode in check_modes.modes():
        binary = out / ("compare-" + mode)
        subprocess.run(["odin", "build", "odin/widgets/tests/vectors", "-collection:emaki=odin",
                        "-vet", "-o:" + mode, f"-out:{binary}"], check=True)
        result = subprocess.check_output([binary, src], text=True)
        (out / (mode + ".txt")).write_text(result)
        actual = index(result.splitlines())
        for key, want in expected.items():
            if want != actual[key]:
                raise ValueError(f"{mode} vector {key}: expected {want}, got {actual[key]}")
        print(mode, "matched", len(expected), "widget vectors", flush=True)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
