"""Compare the checked Hop separation predicate with production bucket decisions."""
import os
from pathlib import Path
import subprocess
import sys

source = Path("odin/terminal/parity/HopCells.lean")
work = Path(sys.argv[1]).resolve() / "cells"
work.mkdir()
lean = Path(subprocess.check_output(["mise", "which", "lean"], text=True).strip())
env = dict(os.environ, RAVEN_LEAN_OLEAN=str(work / "olean"), LEAN_PATH=str(work / "olean"),
           PATH=str(lean.parent) + os.pathsep + os.environ["PATH"])
proof = [".raven/raven", "lean", "prove"]


def checked(cmd, label):
    result = subprocess.run(cmd, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (work / (label + ".log")).write_text(result.stdout)
    if result.returncode:
        raise SystemExit(result.stdout)
    return result.stdout


def audit(label):
    output = checked([*proof, str(source)], label)
    if f"axiom audit ok: {source} " not in output:
        raise SystemExit("missing HopCells audit")
    print(output.strip())


original = source.read_text()
audit("original")
guard = "x / w + 1 < y / w"
if original.count(guard) != 1:
    raise SystemExit("unexpected farRight guard")
mutant = work / source.name
# Mutate an isolated copy so downstream uses cannot fail by type mismatch.
lemma = original[original.index("theorem farRight"):original.index("theorem sameSlot")]
changed = lemma.replace(guard, "x / w < y / w").replace("theorem farRight", "theorem farRightControl")
control = original + "\n" + changed
mutant.write_text(control)
negative = subprocess.run([*proof, str(mutant)], env=env, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
(work / "negative.log").write_text(negative.stdout)
off = control.index("omega", control.index("theorem farRightControl"))
line = control.count("\n", 0, off) + 1
column = off - control.rindex("\n", 0, off) - 1
errors = [row for row in negative.stdout.splitlines() if "error:" in row]
if (negative.returncode == 0 or len(errors) != 1 or
        f"HopCells.lean:{line}:{column}: error: omega could not prove" not in errors[0]):
    raise SystemExit(f"expected only the farRight proof to fail, got {negative.stdout}")
if source.read_text() != original:
    raise SystemExit("proof changed during control")
audit("restored")

# Append only a main entry point to the exact audited source, without imports.
oracle = work / "Oracle.lean"
oracle.write_text(original + "\ndef main : IO Unit := HopCells.vectors\n")
expected = checked([str(lean), "-DwarningAsError=true", "--run", str(oracle)], "oracle").splitlines()
if len(expected) != 3 * 1024:
    raise SystemExit(f"unexpected oracle length {len(expected)}")
for mode in ("none", "speed"):
    output = checked(["odin", "test", "odin/terminal/view", "-vet", f"-o:{mode}",
                      "-define:ODIN_TEST_NAMES=terminal_view.hop_disjoint_sweep",
                      "-define:HOP_CELL_VECTORS=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                      f"-out:{work / mode}"], mode)
    actual = [row for row in output.splitlines() if row.startswith("cell ")]
    if actual != expected:
        for a, b in zip(actual, expected):
            if a != b:
                raise SystemExit(f"{mode} mismatch {a!r} vs {b!r}")
        raise SystemExit(f"{mode} emitted {len(actual)} rows, expected {len(expected)}")
    print(f"Hop cells {mode} matched {len(expected)} Lean decisions")
