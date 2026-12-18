#!/usr/bin/env python3
"""Executable controls for odin/font_catalog (design.md gate 4).

Usage: python -B odin/font_catalog/controls.py <fresh-evidence-directory>

Everything (logs, binaries, the isolated mirror) is written inside the one
evidence directory. Stages:
  1. passing baseline consumer run on an isolated mirror, with the
     FONT_VECTOR line compared against the Lean differential oracle;
  2. three independent single-site mutations, each compiled separately and
     required to fail with its precise consumer label (alias precedence,
     missing-family fallback, shaped Menlo), with no success marker;
  3. a restored passing run after each mutation.
Prints FONT_RESOLUTION_CONTROLS_OK only after every stage passes.
"""

import difflib
import hashlib
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PKG = "odin/font_catalog"
EVIDENCE: Path
MIRROR: Path
ODIN_BIN: str
LEAN_BIN: str


def resolve_tool(name):
    # The mise shim only resolves pinned tools inside the checkout, while the
    # builds below run with the isolated mirror as cwd. Resolve each pinned
    # binary to an absolute path from the (trusted) checkout first, exactly
    # like the sibling controls scripts, and run it directly in the mirror.
    mise = shutil.which("mise")
    if mise is not None:
        try:
            proc = subprocess.run(
                [mise, "which", name], cwd=str(ROOT),
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, timeout=120, check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            proc = None
        if proc is not None and proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip()
    found = shutil.which(name)
    expect(found is not None, f"cannot resolve pinned tool {name!r}")
    return found


class ControlError(RuntimeError):
    pass


def expect(cond, msg):
    if not cond:
        raise ControlError(msg)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(name, cmd, cwd=None):
    text = "$ " + " ".join(str(c) for c in cmd) + "\n"
    try:
        proc = subprocess.run(
            [str(c) for c in cmd],
            cwd=str(cwd or ROOT),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=900,
            env=dict(os.environ, MISE_JOBS="1", MTL_DEBUG_LAYER="1"),
        )
        out = proc.stdout or ""
        code = proc.returncode
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        code = 124
    text += out + f"\nexit={code}\n"
    (EVIDENCE / (name + ".log")).write_text(text, encoding="utf-8")
    print(f"stage {name}: exit={code} (log {name}.log)", flush=True)
    return code, out


def build_consumer(name, binary):
    return run(
        name + "-build",
        [ODIN_BIN, "build", PKG + "/consumer",
         "-vet", "-o:none", "-collection:emaki=odin", f"-out:{binary}"],
        cwd=MIRROR,
    )


def run_consumer(name, binary):
    return run(name + "-run", [binary], cwd=MIRROR)


def check_baseline(name, binary):
    code, out = build_consumer(name, binary)
    expect(code == 0, f"{name}: consumer build failed:\n{out[-3000:]}")
    code, out = run_consumer(name, binary)
    expect(code == 0, f"{name}: baseline consumer run failed:\n{out[-3000:]}")
    expect(len(re.findall(r"^FONT_RESOLUTION_CONSUMER_OK$", out, re.M)) == 1,
           f"{name}: expected exactly one success marker")
    expect("FONT_RESOLUTION_CONSUMER_FAIL" not in out, f"{name}: unexpected failure label")
    return out


def parse_vector(out):
    lines = [ln for ln in out.splitlines() if ln.startswith("FONT_VECTOR=")]
    expect(len(lines) == 1, f"expected one FONT_VECTOR line, got {len(lines)}")
    return parse_list(lines[0].split("=", 1)[1], "consumer vector")


def parse_list(value, label):
    expect(re.fullmatch(r"\[\s*\d+(?:\s*,\s*\d+)*\s*\]", value) is not None,
           f"malformed {label}: {value!r}")
    numbers = [int(x) for x in re.findall(r"\d+", value)]
    expect(len(numbers) == 14, f"{label} has {len(numbers)} elements")
    return numbers


def break_link(path):
    # Never write through a symlink into the original sources.
    if path.is_symlink():
        target = path.read_bytes()
        path.unlink()
        path.write_bytes(target)


MUTATIONS = [
    (
        "alias",
        "odin/font_catalog/catalog.odin",
        "\t\tif is_system {",
        "\t\tif is_system && key == \"never-a-system-alias\" {",
        "FONT_RESOLUTION_CONSUMER_FAIL alias precedence: system-ui stops before Menlo",
    ),
    (
        "missing",
        "odin/font_catalog/catalog.odin",
        "\t\tif pos, found := find_by_key(c, buf[:n]); found {\n\t\t\thit := styled\n\t\t\thit.kind = .Installed\n\t\t\thit.index = pos\n\t\t\treturn hit, .None\n\t\t}\n\t}\n\treturn styled, .None\n}",
        "\t\tif pos, found := find_by_key(c, buf[:n]); found {\n\t\t\thit := styled\n\t\t\thit.kind = .Installed\n\t\t\thit.index = pos\n\t\t\treturn hit, .None\n\t\t}\n\t\treturn styled, .None // MUTANT: miss terminates\n\t}\n\treturn styled, .None\n}",
        "FONT_RESOLUTION_CONSUMER_FAIL missing-family fallback: Missing, Menlo resolves Menlo",
    ),
    (
        "shaped-menlo",
        "odin/rich_layout/native.odin",
        "\t\tif sel.kind == .Installed {",
        "\t\tnf.selection.kind = .System // MUTANT: shape using system\n\t\tif sel.kind == .Installed && nf.selection.kind == .Installed {",
        "FONT_RESOLUTION_CONSUMER_FAIL shaped Menlo: faces at 13 are Menlo",
    ),
]


def main():
    global EVIDENCE, MIRROR, ODIN_BIN, LEAN_BIN
    if len(sys.argv) != 2:
        print("usage: controls.py <fresh-evidence-directory>", file=sys.stderr)
        return 2
    EVIDENCE = Path(sys.argv[1]).resolve()
    if EVIDENCE.exists() and any(EVIDENCE.iterdir()):
        print(f"evidence directory must be fresh: {EVIDENCE}", file=sys.stderr)
        return 2
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    if EVIDENCE.is_relative_to(ROOT) and not EVIDENCE.is_relative_to(ROOT / ".raven"):
        print(f"evidence directory must be outside the checkout (or under .raven): {EVIDENCE}", file=sys.stderr)
        return 2
    MIRROR = EVIDENCE / "mirror"
    evidence_resolved = EVIDENCE

    def ignore(dirpath, names):
        skipped = []
        for n in names:
            p = Path(dirpath) / n
            if p.resolve() == evidence_resolved or n in (".git", ".raven"):
                if Path(dirpath).resolve() == ROOT:
                    skipped.append(n)
        return skipped

    try:
        ODIN_BIN = resolve_tool("odin")
        LEAN_BIN = resolve_tool("lean")
        shutil.copytree(ROOT, MIRROR, symlinks=True, ignore=ignore)
        expect((MIRROR / PKG / "consumer" / "main.odin").is_file(), "mirror is incomplete")

        # Differential oracle from the audited Lean source (in the mirror).
        code, out = run(
            "lean-vectors",
            [LEAN_BIN, "-DwarningAsError=true", "--run",
             PKG + "/proofs/FontResolution.lean"],
            cwd=MIRROR,
        )
        expect(code == 0, f"lean oracle failed:\n{out[-3000:]}")
        lean_vector = parse_list(out.strip(), "lean vector")

        baseline_bin = EVIDENCE / "consumer-baseline"
        out = check_baseline("baseline", baseline_bin)
        expect(parse_vector(out) == lean_vector,
               f"consumer vector {parse_vector(out)} != lean vector {lean_vector}")

        originals = {}
        for name, rel, old, new, label in MUTATIONS:
            src = ROOT / rel
            originals[rel] = src.read_bytes()

        for name, rel, old, new, label in MUTATIONS:
            target = MIRROR / rel
            break_link(target)
            text = target.read_text(encoding="utf-8")
            expect(text.count(old) == 1,
                   f"{name}: mutation site occurs {text.count(old)} times in {rel}")
            mutated = text.replace(old, new)
            target.write_text(mutated, encoding="utf-8")
            diff = "".join(difflib.unified_diff(
                text.splitlines(keepends=True), mutated.splitlines(keepends=True),
                fromfile=rel + " (original)", tofile=rel + " (mutant)"))
            expect(diff.strip() != "", f"{name}: mutation produced no diff")
            (EVIDENCE / (name + "-mutation.diff")).write_text(diff, encoding="utf-8")

            binary = EVIDENCE / f"consumer-{name}"
            code, out = build_consumer(name, binary)
            expect(code == 0, f"{name}: mutant must compile:\n{out[-3000:]}")
            code, out = run_consumer(name, binary)
            expect(code == 1, f"{name}: expected predicted assertion exit 1, got {code}:\n{out[-3000:]}")
            expect(label in out.splitlines(), f"{name}: expected label {label!r} in output:\n{out[-3000:]}")
            expect("FONT_RESOLUTION_CONSUMER_OK" not in out,
                   f"{name}: success marker present on mutant run")
            expect("panic" not in out and "Segmentation" not in out,
                   f"{name}: mutant crashed instead of asserting:\n{out[-3000:]}")

            # Restore byte for byte and require a passing run again.
            target.write_bytes(originals[rel])
            expect(sha256(target) == sha256(ROOT / rel), f"{name}: restore mismatch")
            restored_bin = EVIDENCE / f"consumer-{name}-restored"
            out = check_baseline(f"{name}-restored", restored_bin)
            expect(parse_vector(out) == lean_vector, f"{name}: restored vector mismatch")

        for rel, blob in originals.items():
            expect((ROOT / rel).read_bytes() == blob, f"original source changed: {rel}")
    except ControlError as exc:
        print(f"FONT_RESOLUTION_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("FONT_RESOLUTION_CONTROLS_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
