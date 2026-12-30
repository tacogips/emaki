"""Independent Lean and Odin processes. The Odin executable receives only inputs."""
from collections import Counter
import os
import json
import time
from pathlib import Path
import re
import subprocess
import tempfile
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import raven_home
import check_modes  # noqa: E402
import check_jobs  # noqa: E402
import lean_tools  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PKG = Path("odin/video_source")
PROOF = PKG / "proofs/Verified.lean"
# input arity, output arity, exact number of unique canonical cases
SCHEMA = {
    "route": (20, 5, 112), "poll": (3, 3, 24), "cancel": (2, 3, 6),
    "receipt": (3, 1, 9216), "preflight": (3, 1, 8), "refs": (2, 2, 170),
    "payload": (3, 1, 1280), "opacity": (1, 1, 512),
}


def parse(text):
    result = {}
    counts = Counter()
    for line in text.splitlines():
        key, sep, out = line.partition(" | ")
        family, _, args = key.partition(" ")
        if family not in SCHEMA or not sep or key in result:
            raise ValueError(f"unknown, malformed or duplicate row {line!r}")
        ni, no, _ = SCHEMA[family]
        for part, n in ((args, ni), (out, no)):
            xs = part.split(" ")
            if len(xs) != n or any(not re.fullmatch("0|[1-9][0-9]*", x) or int(x) >= 2**64 for x in xs):
                raise ValueError(f"invalid {family} fields {part!r}")
        result[key] = out
        counts[family] += 1
    if counts != {k: v[2] for k, v in SCHEMA.items()}:
        raise ValueError(f"missing or extra rows {counts}")
    return result


def compare(expected, actual):
    if expected.keys() != actual.keys():
        raise ValueError(f"key mismatch {next(iter(expected.keys() ^ actual.keys()))}")
    for key, want in expected.items():
        if actual[key] != want:
            raise ValueError(f"{key} expected {want}, got {actual[key]}")


def audit(log):
    source = (ROOT / PROOF).read_text()
    required = re.findall(r"^theorem (\w+)", source, re.M)
    if len(required) < 26 or len(set(required)) != len(required):
        raise ValueError("incomplete theorem set")
    got = []
    for line in log.splitlines():
        m = re.fullmatch(r"'Emaki\.VideoSource\.(\w+)' (?:does not depend on any axioms|depends on axioms: \[([^]]+)\])", line)
        if m:
            got.append(m[1])
            if m[2] and set(m[2].split(", ")) - {"propext", "Classical.choice", "Quot.sound"}:
                raise ValueError(line)
    if sorted(required) != sorted(got):
        raise ValueError("incomplete axiom audit")
    return len(got)


def environment(work, base):
    env = dict(base, LEAN_PATH=str(work))
    lean = env.get("RAVEN_TOOL_LEAN") or lean_tools.from_mise(ROOT, env, check_jobs.TIMEOUT)
    lean_tools.pin(env, lean)
    return env


def verify(work):
    work = work.resolve()
    env = environment(work, os.environ)
    lean = env["RAVEN_TOOL_LEAN"]

    def run(name, *cmd):
        print("+", *cmd, flush=True)
        log = work / name
        start = time.monotonic_ns()
        with log.open("xb") as output:
            try:
                result = subprocess.run(cmd, cwd=ROOT, env=env, stdout=output,
                                        stderr=subprocess.STDOUT, timeout=check_jobs.TIMEOUT)
            except subprocess.TimeoutExpired:
                (work / (name + ".status")).write_text(f"timeout after {check_jobs.TIMEOUT} seconds\n")
                raise
        (work / (name + ".status")).write_text(f"exit {result.returncode}\n")
        record = dict(argv=list(map(str, result.args)), cwd=str(ROOT), exit=result.returncode,
                      duration_ns=time.monotonic_ns() - start)
        (work / (name + ".json")).write_text(json.dumps(record))
        text = log.read_text()
        if result.returncode:
            print(text)
            result.check_returncode()
        return text

    if "version 4.36.0," not in run("version", lean, "--version"):
        raise ValueError("expected Lean 4.36.0")
    formal_part.proved(PROOF)
    proved = run("prove", str(raven_home.raven()), "lean", "prove", PROOF)
    if "axiom audit ok:" not in proved:
        raise ValueError("Raven did not complete axiom audit")
    audit(proved)
    n = audit(run("axioms", lean, "-DwarningAsError=true", "-o", work/"Verified.olean", PROOF))
    print(f"Lean {n} theorems audited")
    expected = parse(run("oracle", lean, "-DwarningAsError=true", "--run", PKG/"proofs/Oracle.lean"))
    inputs = work / "inputs"
    inputs.write_text("".join(key + "\n" for key in expected))
    for mode in check_modes.modes():
        exe = work / f"vectors-{mode}"
        run("build-"+mode, "odin", "build", PKG/"vectors", "-vet", "-strict-style",
            "-warnings-as-errors", "-o:"+mode, "-out:"+str(exe))
        compare(expected, parse(run("rows-"+mode, exe, inputs)))
        print(f"{mode} matched {len(expected)} vectors across {len(SCHEMA)} families", flush=True)


if __name__ == "__main__":
    work = Path(tempfile.mkdtemp(prefix="video-vectors.", dir=raven_home.output_dir()))
    print(work, flush=True)
    verify(work)
