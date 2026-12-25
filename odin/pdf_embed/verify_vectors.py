"""Compare the executable Lean reference of odin/pdf_embed with the public Odin procedures.

Invocation, from the checkout root, with the pinned tools and a private run directory:

    mise exec -- .raven/raven builds run -- sh -e -c "python -B odin/pdf_embed/verify_vectors.py"

RAVEN_RUN_DIR must name the private run directory. Everything is written below it:
Vectors.lean (proofs/Embed.lean plus proofs/Vectors.lean.fragment), lean-rows.txt, the Odin
executables and pdf-embed-vectors.log. Steps:

  1. lean --run prints every row from the proved definitions. Output is validated: known row
     kinds only, an `end N` row with the true row count, no duplicates, every kind covering the
     endpoint, offset, reversed, tiny and limit classes, and a minimum row count per kind.
  2. tests/pdf_embed/vectors is built (checked, plus -o:speed in the release check) from this checkout with -vet and
     run on the rows. It checks every row against the public Odin procedures and reports its
     per kind counts, which must equal the Lean counts.
  3. Controls: a changed result in one row per kind, a dropped end row and a dropped row must
     each fail the Odin executable with the exact line, and the unchanged file passes again.

No Odin output is stored. Any failed step, missing tool or incomplete log fails with status 1.
"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

PKG = Path("odin/pdf_embed")
PROOFS = PKG / "proofs"
VECTORS = Path("tests/pdf_embed/vectors")
COLL = "-collection:emaki=odin"
MODES = check_modes.select(("checked", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
CLASSES = ("endpoint", "offset", "reversed", "tiny", "limit")
KINDS = ("axis", "point", "drag", "abs", "valid")
MIN_ROWS = {"axis": 150, "point": 12, "drag": 10, "abs": 20, "valid": 12}
END_ROW = re.compile(r"end (\d+)")
ODIN_OK = re.compile(r"pdf_embed vectors: ok rows=(\d+) axis=(\d+) point=(\d+) drag=(\d+) abs=(\d+) valid=(\d+)")
FORBIDDEN = re.compile(r"\b(sorry|admit|axiom|native_decide)\b")

if "RAVEN_RUN_DIR" not in os.environ:
    print("GATE FAILED: RAVEN_RUN_DIR is not set; run through .raven/raven builds run")
    raise SystemExit(1)
RUN = Path(os.environ["RAVEN_RUN_DIR"]) / "pdf-embed-vectors"
LOG = RUN / "pdf-embed-vectors.log"


def fail(message):
    print(f"GATE FAILED: {message}; log {LOG}", flush=True)
    raise SystemExit(1)


def run(*args, expect=0, label=None):
    """Run in the foreground, log the complete output, return (status, stdout, stderr)."""
    argv = [str(a) for a in args]
    name = label or argv[0]
    with LOG.open("a") as log:
        log.write("$ " + " ".join(argv) + "\n")
    proc = subprocess.run(argv, text=True, capture_output=True)
    with LOG.open("a") as log:
        log.write(proc.stdout + proc.stderr + f"exit {proc.returncode}\n")
    print(f"+ {name} -> {proc.returncode}", flush=True)
    if re.search(r"\bWarning:", proc.stdout + proc.stderr):
        fail(f"vet warning in {name}")
    if (expect == 0 and proc.returncode != 0) or (expect is None and proc.returncode == 0):
        print((proc.stdout + proc.stderr)[-4000:])
        fail(f"unexpected status {proc.returncode} in {name}")
    return proc.returncode, proc.stdout, proc.stderr


def lean_rows():
    lean = os.environ.get("RAVEN_TOOL_LEAN") or shutil.which("lean")
    if not lean:
        fail("lean is not available; run through mise exec")
    embed = (PROOFS / "Embed.lean").read_text()
    fragment = (PROOFS / "Vectors.lean.fragment").read_text()
    # The proofs themselves are checked by check.py. Escape hatches here would still be wrong.
    stripped = embed.replace("No axioms, `sorry` or `native_decide`.", "")
    if FORBIDDEN.search(stripped) or FORBIDDEN.search(fragment):
        fail("Lean sources contain a forbidden escape hatch")
    source = RUN / "Vectors.lean"
    source.write_text(embed + "\n" + fragment)
    _, out, _ = run(lean, "--run", source, label="lean --run")
    (RUN / "lean-rows.txt").write_text(out)
    return out


def validate_rows(out):
    lines = out.splitlines()
    if not lines or not lines[-1].startswith("end "):
        fail("Lean output has no end row")
    m = END_ROW.fullmatch(lines[-1])
    rows = lines[:-1]
    if not m or int(m.group(1)) != len(rows):
        fail("Lean end row does not match the emitted row count")
    if len(set(rows)) != len(rows):
        fail("Lean emitted duplicate rows")
    counts = {k: 0 for k in KINDS}
    classes = {k: set() for k in KINDS}
    for row in rows:
        fields = row.split()
        if len(fields) < 4 or fields[0] not in KINDS or "=>" not in fields:
            fail(f"unexpected Lean output line: {row!r}")
        counts[fields[0]] += 1
        classes[fields[0]].add(fields[1])
    for kind in KINDS:
        if counts[kind] < MIN_ROWS[kind]:
            fail(f"{kind} has {counts[kind]} rows, expected at least {MIN_ROWS[kind]}")
        missing = [c for c in CLASSES if c not in classes[kind]]
        if missing:
            fail(f"{kind} lacks the classes {missing}")
    return rows, counts


def build(name, flags):
    exe = RUN / f"vectors-{name}"
    run("odin", "build", VECTORS, COLL, "-vet", *flags, f"-out:{exe}", label=f"vectors build {name}")
    return exe


def write_rows(path, rows, with_end=True):
    text = "\n".join(rows) + "\n"
    if with_end:
        text += f"end {len(rows)}\n"
    path.write_text(text)


def compare(exe, rows_file, counts):
    _, out, _ = run(exe, rows_file, label=f"{exe.name} compare")
    m = ODIN_OK.search(out)
    if not m:
        fail(f"{exe.name} did not report ok")
    got = dict(zip(("rows",) + KINDS, map(int, m.groups())))
    want = {"rows": sum(counts.values()), **counts}
    if got != want:
        fail(f"{exe.name} compared {got}, Lean emitted {want}")


def changed(row):
    """The same row with its last result field altered."""
    head, tail = row.rsplit(" ", 1)
    if tail == "none":
        return f"{head} 0"
    if row.startswith("valid "):
        return f"{head} {int(tail) ^ 1}"
    return f"{head} {int(tail) + 1}"


def controls(exe, rows):
    for kind in KINDS:
        index = next(i for i, r in enumerate(rows) if r.startswith(kind + " "))
        mutated = list(rows)
        mutated[index] = changed(rows[index])
        path = RUN / f"rows-{kind}-changed.txt"
        write_rows(path, mutated)
        _, _, err = run(exe, path, expect=None, label=f"control changed {kind}")
        if f"line {index + 1} mismatch" not in err or "FAILED 1 of" not in err:
            fail(f"control changed {kind} failed for another reason")
    path = RUN / "rows-no-end.txt"
    write_rows(path, rows, with_end=False)
    _, _, err = run(exe, path, expect=None, label="control missing end row")
    if "missing end row" not in err:
        fail("control missing end row failed for another reason")
    path = RUN / "rows-dropped.txt"
    text = "\n".join(rows[1:]) + f"\nend {len(rows)}\n"
    path.write_text(text)
    _, _, err = run(exe, path, expect=None, label="control dropped row")
    if f"declares {len(rows)} rows, found {len(rows) - 1}" not in err:
        fail("control dropped row failed for another reason")


def main():
    RUN.mkdir(parents=True, exist_ok=True)
    LOG.write_text("")
    for needed in (PROOFS / "Embed.lean", PROOFS / "Vectors.lean.fragment", VECTORS / "main.odin"):
        if not needed.exists():
            fail(f"missing required file {needed}")
    rows, counts = validate_rows(lean_rows())
    rows_file = RUN / "rows.txt"
    write_rows(rows_file, rows)
    for name, flags in MODES:
        exe = build(name, flags)
        compare(exe, rows_file, counts)
        if name == "checked":
            controls(exe, rows)
            compare(exe, rows_file, counts)
    print(f"pdf_embed vectors complete: {len(rows)} rows {counts}; log {LOG}", flush=True)


main()
