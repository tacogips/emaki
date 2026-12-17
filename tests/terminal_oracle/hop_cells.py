"""Audit terminal proofs and compare Lean vectors with production Odin decisions."""
import os
from pathlib import Path
import subprocess
import sys

if sys.argv[2:] == ["splice"]:
    namespace, tag, size = "Parity", "splice", 81 ** 2
    test, flag = "splice_vectors", "SPLICE_VECTORS"
    lemma_name, following = "twoRevisions", "structure Ticket"
    guard, weaker = "rev ≤ cap - 2", "rev ≤ cap - 1"
elif sys.argv[2:] == ["strip"]:
    namespace, tag, size = "Parity", "strip", 32 + 14 * 6 + 3 * 5 + 7 * 10 + 2 * 3 * 7
    test, flag = "strip_vectors", "STRIP_VECTORS"
    lemma_name, following = "stripLast", "theorem uniqueStrip"
    guard, weaker = "↔ r - a ≤ 4096", "↔ r - a ≤ 4097"
elif not sys.argv[2:]:
    namespace, tag, size = "HopCells", "cell", 3 * 1024
    test, flag = "hop_disjoint_sweep", "HOP_CELL_VECTORS"
    lemma_name, following = "farRight", "theorem sameSlot"
    guard, weaker = "x / w + 1 < y / w", "x / w < y / w"
else:
    raise SystemExit("expected a work directory and optional splice or strip")
source = Path(f"odin/terminal/parity/{namespace}.lean")
work = Path(sys.argv[1]).resolve() / ("cells" if tag == "cell" else tag)
work.mkdir()
lean = Path(subprocess.check_output(["mise", "which", "lean"], text=True).strip())
env = dict(os.environ, RAVEN_LEAN_OLEAN=str(work / "olean"), LEAN_PATH=str(work / "olean"),
           PATH=str(lean.parent) + os.pathsep + os.environ["PATH"])
proof = [".raven/raven", "lean", "prove"]


def checked(cmd, label):
    # Odin's test runner logs to stderr while the package emits vector
    # fields on stdout. Merging them can splice a diagnostic into a field.
    result = subprocess.run(cmd, env=env, text=True, capture_output=True)
    (work / (label + ".log")).write_text(result.stdout)
    (work / (label + ".stderr")).write_text(result.stderr)
    if result.returncode:
        raise SystemExit(result.stdout + result.stderr)
    return result.stdout if cmd[0] == "odin" else result.stdout + result.stderr


def audit(label):
    output = checked([*proof, str(source)], label)
    if f"axiom audit ok: {source} " not in output:
        raise SystemExit(f"missing {namespace} audit")
    print(output.strip())


original = source.read_text()
audit("original")
if original.count(guard) != 1:
    raise SystemExit(f"unexpected {lemma_name} guard")
mutant = work / source.name
# Mutate an isolated copy so downstream uses cannot fail by type mismatch.
decl = "theorem " + lemma_name
lemma = original[original.index(decl):original.index(following)]
changed = lemma.replace(guard, weaker).replace(decl, decl + "Control")
control = original + f"\nopen {namespace}\n" + changed
mutant.write_text(control)
negative = subprocess.run([*proof, str(mutant)], env=env, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
(work / "negative.log").write_text(negative.stdout)
off = control.index("omega", control.index(decl + "Control"))
line = control.count("\n", 0, off) + 1
column = off - control.rindex("\n", 0, off) - 1
errors = [row for row in negative.stdout.splitlines() if "error:" in row]
if (negative.returncode == 0 or len(errors) != 1 or
        f"{source.name}:{line}:{column}: error: omega could not prove" not in errors[0]):
    raise SystemExit(f"expected only the {lemma_name} proof to fail, got {negative.stdout}")
if source.read_text() != original:
    raise SystemExit("proof changed during control")
audit("restored")


# Pair production tests with specific rows in the audited oracle. The splice
# control weakens twoRevisions, so use this same audit for dispatch and ties.
suites = [(tag, size, "odin/terminal/view", f"terminal_view.{test}", flag)]
entry = "stripVectors" if tag == "strip" else "vectors"
body = f"{namespace}.{entry}"
if tag == "strip":
    body = f"do\n  {body}\n  Parity.geometryVectors"
if tag == "splice":
    body = f"do\n  {body}\n  Parity.admissionVectors\n  Parity.rowVectors"
    suites.extend([
        ("tied", sum(n + 1 for n in (0, 1, 31, 32, 33)), "odin/terminal/app",
         "main.tied_vectors", "TERMINAL_BOUNDARY_VECTORS"),
        ("revision", 2 * 6, "odin/terminal", "emaki_terminal.revision_vectors",
         "TERMINAL_BOUNDARY_VECTORS"),
        ("row", 8 ** 4, "odin/terminal/view", "terminal_view.row_matches_layout",
         "TERMINAL_BOUNDARY_VECTORS"),
    ])

oracle = work / "Oracle.lean"
oracle.write_text(original + f"\ndef main : IO Unit := {body}\n")
rows = checked([str(lean), "-DwarningAsError=true", "--run", str(oracle)], "oracle").splitlines()
if len(rows) != sum(suite[1] for suite in suites):
    raise SystemExit(f"unexpected oracle length {len(rows)}")
offset = 0
for name, count, package, test_name, define in suites:
    expected = rows[offset:offset + count]
    offset += count
    if not all(row.startswith(name + " ") for row in expected):
        raise SystemExit(f"unexpected Lean rows for {name}")
    for mode in ("none", "speed"):
        label = mode if name == tag else f"{name}-{mode}"
        output = checked(["odin", "test", package, "-vet", f"-o:{mode}",
                          f"-define:ODIN_TEST_NAMES={test_name}",
                          f"-define:{define}=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                          f"-out:{work / label}"], label)
        actual = [row for row in output.splitlines() if row.startswith(name + " ")]
        if actual != expected:
            for a, b in zip(actual, expected):
                if a != b:
                    raise SystemExit(f"{label} mismatch {a!r} vs {b!r}")
            raise SystemExit(f"{label} emitted {len(actual)} rows, expected {count}")
        print(f"{namespace} {label} matched {count} Lean decisions", flush=True)
if source.read_text() != original:
    raise SystemExit("proof changed during comparison")
