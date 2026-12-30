"""Compare production video decisions to Lean with separate, fresh tool outputs."""
from collections import Counter
from pathlib import Path
import hashlib
import os
import subprocess
import tempfile
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home
import check_modes  # noqa: E402

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
EXPECTED = {"seek": 48, "publish": 16, "axis": 900}


def check(data, oracle=None):
    lines = data.splitlines()
    counts = Counter(line.split(" ", 1)[0] for line in lines)
    if counts != EXPECTED or len(set(lines)) != len(lines):
        raise ValueError(f"incorrect or duplicate vectors: {counts}")
    if oracle is not None and data != oracle:
        for i, (actual, expected) in enumerate(zip(lines, oracle.splitlines()), 1):
            if actual != expected:
                raise ValueError(f"vector {i}: {actual!r} != {expected!r}")
        raise ValueError("vector stream framing mismatch")


def main():
    base = raven_home.output_dir()
    base.mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="editor-video-vectors.", dir=base))
    env = dict(os.environ, LEAN_PATH=str(work))
    print("vectors", work, flush=True)

    def run(label, command):
        print(label, *command, flush=True)
        result = subprocess.run(command, cwd=work, env=env, timeout=300, capture_output=True)
        (work / (label + ".stdout")).write_bytes(result.stdout)
        (work / (label + ".stderr")).write_bytes(result.stderr)
        print("exit", result.returncode, flush=True)
        if result.returncode or result.stderr:
            raise RuntimeError((result.stdout + result.stderr).decode(errors="replace")[-2000:])
        return result.stdout.decode()

    lean = Path(subprocess.check_output(["mise", "which", "lean"], cwd=ROOT, text=True).strip())
    odin = Path(subprocess.check_output(["mise", "which", "odin"], cwd=ROOT, text=True).strip())
    files = [HERE / "proofs" / (name + ".lean") for name in ("Seek", "Publication", "ExactVectors")]
    files.extend(sorted((HERE / "decisions").glob("*.odin")))
    files.append(HERE / "tests/exact_vectors/main.odin")
    snapshot = {p: p.read_bytes() for p in files}
    for p, data in snapshot.items():
        print(p.relative_to(ROOT), hashlib.sha256(data).hexdigest())
    for p in files[:3]:
        (work / p.name).write_bytes(snapshot[p])
    for name in ("Seek", "Publication"):
        run(name, [lean, "-o", name + ".olean", name + ".lean"])
    expected = run("oracle", [lean, "--run", "ExactVectors.lean"])
    check(expected)
    for mode in check_modes.modes():
        binary = work / ("vectors-" + mode)
        run("build-" + mode, [odin, "build", HERE / "tests/exact_vectors", "-vet",
                              "-o:" + mode, "-out:" + str(binary)])
        check(run(mode, [binary]), expected)
        print(mode, EXPECTED, "matched", flush=True)
    if any(p.read_bytes() != data for p, data in snapshot.items()):
        raise RuntimeError("inputs changed during vector comparison")


if __name__ == "__main__":
    main()
