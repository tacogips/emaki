"""Run the editor video arithmetic proofs and the publication negative control."""
from pathlib import Path
import hashlib
import os
import re
import subprocess
import tempfile

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home

ROOT = Path(__file__).resolve().parents[2]
PROOFS = Path(__file__).resolve().parent / "proofs"
REQUIRED = {
    "Publication": {"publication_contract", "publication_revoked"},
    "Geometry": {"destination_axis", "clip_axis", "nonempty_clip_axis", "intersect_axis", "intersect_clipped_axis", "visible_source_offsets"},
    "Seek": {"seek_zero", "seek_empty_duration", "seek_endpoint", "seek_bound", "seek_rounding", "seek_exact", "seek_monotone", "seek_duration_monotone", "seek_product_fits_u128"},
}


def prove(source, expected, env):
    cmd = [str(raven_home.raven()), "lean", "prove", str(source)]
    print(*cmd, flush=True)
    result = subprocess.run(cmd, env=env, cwd=ROOT, text=True, timeout=300,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(result.stdout, flush=True)
    result.check_returncode()
    reported = set(re.findall(r"^'([^']+)' (?:depends on axioms: |does not depend on any axioms)",
                              result.stdout, re.M))
    if (not expected <= reported or "axiom audit ok:" not in result.stdout
            or "sorryAx" in result.stdout):
        raise RuntimeError(f"incomplete Raven audit for {source}: {expected - reported}")


def check_mutation(result, path, line):
    diagnostics = [row for row in result.stdout.splitlines() if "error:" in row]
    if (result.returncode != 1 or len(diagnostics) != 1
            or not re.search(rf"{re.escape(path.name)}:{line}:\d+: error: Tactic .decide. proved", diagnostics[0])
            or "publication true true true false = true" not in result.stdout
            or "is false" not in result.stdout):
        raise RuntimeError("missing exact false publication case or unexpected Lean failure")


RECEIPT_ANCHOR = "live && current && terminal && receipt"


def run():
    enabled = fault_controls.wanted("test:inline-video", [
        ("publication-receipt", PROOFS / "Publication.lean", RECEIPT_ANCHOR),
    ], ROOT)
    base = raven_home.output_dir()
    base.mkdir(exist_ok=True)
    scratch = Path(tempfile.mkdtemp(prefix="editor-video-proofs.", dir=base))
    print("proof scratch", scratch, flush=True)
    env = dict(os.environ, RAVEN_LEAN_OLEAN=str(scratch / "olean"),
               RAVEN_LEAN_SRC=str(scratch), LEAN_PATH=str(scratch / "olean"))
    lean = Path(subprocess.check_output(["mise", "which", "lean"], cwd=ROOT, text=True).strip())
    if not lean.is_absolute() or not lean.is_file() or not os.access(lean, os.X_OK):
        raise RuntimeError("missing pinned Lean compiler")
    env["PATH"] = str(lean.parent) + os.pathsep + env.get("PATH", "")
    print(lean, subprocess.check_output([lean, "--version"], env=env, text=True).strip(), flush=True)
    sources = {name: (PROOFS / (name + ".lean")).read_bytes() for name in REQUIRED}
    for name, original in sources.items():
        path = scratch / (name + ".lean")
        print(name, hashlib.sha256(original).hexdigest(), flush=True)
        path.write_bytes(original)
        formal_part.proved(PROOFS / path.name)
        prove(path, REQUIRED[name], env)
    if enabled:
        path = scratch / "Publication.lean"
        original = sources["Publication"]
        expr = RECEIPT_ANCHOR.encode()
        if original.count(expr) != 1:
            raise RuntimeError("publication predicate changed")
        mutant = original.replace(expr, b"live && current && terminal && (receipt || true)")
        line, = [i for i, row in enumerate(mutant.splitlines(), 1) if b"decide" in row]
        path.write_bytes(mutant)
        try:
            result = subprocess.run([lean, str(path)], env=env, cwd=ROOT, timeout=180,
                                    text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            print(result.stdout, flush=True)
            check_mutation(result, path, line)
        finally:
            path.write_bytes(original)
        prove(path, REQUIRED["Publication"], env)
    for name, original in sources.items():
        if (PROOFS / (name + ".lean")).read_bytes() != original:
            raise RuntimeError(f"{name} changed during verification")
    detail = ", receipt counterexample and restored audit passed" if enabled else ""
    print(f"editor video: {sum(map(len, REQUIRED.values()))} required theorems{detail}")


if __name__ == "__main__":
    run()
