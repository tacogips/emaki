"""Exercise the detached composer through real public actions on two owners.

Run with mise exec -- python -B odin/stream_composer/tools/verify_replay.py
after building the pinned .raven/raven. The native window suite is independent.
"""
from collections import Counter
from contextlib import contextmanager
from pathlib import Path
import json
import os
import re
import subprocess
import sys
import tempfile

PKG = Path(__file__).resolve().parents[1]
ROOT = PKG.parents[1]
RAVEN = ROOT / ".raven/raven"
MODEL = PKG / "stream_composer.qnt"
DIRECTED = {"compositionTest": 12, "atomicTest": 7, "richTest": 8, "interleaveTest": 9, "lifecycleTest": 10, "selectionTest": 15}
OPS = {"init", "hostkey", "mark", "unmark", "insert", "submit", "start", "append", "finish", "focus", "undo", "redo", "close", "open", "select", "selectrev", "selectall", "copy"}


def run(out, label, *args, cwd=ROOT, reject=None):
    log = out / (label + ".log")
    try:
        result = subprocess.run(args, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, timeout=600)
    except (subprocess.TimeoutExpired, OSError) as error:
        output = getattr(error, 'output', None) or ''
        if isinstance(output, bytes):
            output = output.decode('utf-8', errors='replace')
        log.write_text('command: ' + repr([str(arg) for arg in args]) + '\n' +
                       'cwd: ' + str(cwd) + '\n' + output + '\n' + str(error) + '\nexit: unavailable\n')
        raise RuntimeError(f'{label} did not complete, see {log}') from error
    log.write_text('command: ' + repr([str(arg) for arg in args]) + '\n' +
                   'cwd: ' + str(cwd) + '\n' + result.stdout +
                   '\nexit ' + str(result.returncode) + '\n')
    diagnostics = re.search(r'(?i)\b(warning|unavailable|skipped)\b|xcodebuild|mise WARN', result.stdout)
    if reject is None:
        valid = result.returncode == 0 and not diagnostics
    else:
        valid = result.returncode == 1 and result.stdout.count(reject) == 1 and not diagnostics
    if not valid:
        raise RuntimeError(f"{label} exited {result.returncode}, see {log}")
    return result.stdout


def integer(value):
    if type(value) is int:
        return value
    if type(value) is dict and set(value) == {"#bigint"}:
        return int(value["#bigint"])
    raise ValueError("invalid ITF integer")


def inspect_trace(path, length, counts):
    states = json.loads(path.read_bytes())["states"]
    if len(states) != length:
        raise ValueError(f"wrong length for {path}")
    for index, state in enumerate(states):
        if integer(state["steps"]) != index:
            raise ValueError(f"step discontinuity in {path}")
        action, result = state["input"], state["outcome"]
        op = action["op"]
        if op not in OPS or (op == "init") != (index == 0):
            raise ValueError(f"invalid action in {path}")
        counts[op] += 1
        if result["failed"]:
            counts[f"failure-{integer(action['fault'])}"] += 1
        if op == "submit" and result["changed"]:
            counts[f"sent-{integer(action['who'])}"] += 1
        if op == "finish" and integer(action["target"]) == 99:
            counts["unknown-id"] += 1
    counts["states"] += length


def inventory(out):
    directed = out / "directed"
    paths = sorted(directed.glob("*.itf.json"))
    if {p.name for p in paths} != {k + ".itf.json" for k in DIRECTED}:
        raise ValueError("directed inventory mismatch")
    counts = Counter()
    for path in paths:
        inspect_trace(path, DIRECTED[path.name.split(".")[0]], counts)
    for seed in (42, 137):
        samples = sorted((out / f"sim-{seed}").glob(".raven/traces.*/*.itf.json"))
        if len(samples) != 50:
            raise ValueError(f"seed {seed} produced {len(samples)} traces")
        for path in samples:
            inspect_trace(path, 41, counts)
        paths.extend(samples)
    required = OPS | {"failure-1", "failure-2", "sent-0", "sent-1", "unknown-id"}
    if required - counts.keys():
        raise ValueError(f"missing coverage {required - counts.keys()}")
    print(dict(counts), flush=True)
    return paths


def controls(out):
    original = (out / "directed/atomicTest.itf.json").read_bytes()
    bad = {}
    for label, expected in [("missing", "insert kind DECODE"), ("unknown", "invalid kind ACTION_REJECTED"),
                            ("changed", "insert kind STATE_MISMATCH"), ("truncated", None)]:
        trace = json.loads(original)
        state = trace["states"][1]
        if label == "missing":
            del state["owners"][0]["draft"]
        elif label == "unknown":
            state["input"]["op"] = "invalid"
        elif label == "changed":
            state["outcome"]["changed"] = False
        else:
            trace["states"].pop()
        path = out / (label + ".json")
        path.write_text(json.dumps(trace))
        if label == "truncated":
            try:
                inspect_trace(path, DIRECTED["atomicTest"], Counter())
            except ValueError as error:
                if not str(error).startswith("wrong length"):
                    raise
            else:
                raise RuntimeError("truncated trace accepted")
        else:
            bad[path] = "step 1 action " + expected
    return bad


def verify(out=None, quint_only=False):
    if out is None:
        out = Path(tempfile.mkdtemp(prefix="composer-replay.", dir=ROOT / ".raven"))
    print(out, flush=True)
    (out / "directed").mkdir()
    run(out, "check", RAVEN, "quint", "check", MODEL)
    run(out, "typecheck", "quint", "typecheck", MODEL)
    run(out, "directed", "quint", "test", MODEL, "--backend", "rust", "--match", "Test$",
        "--seed=42", "--out-itf", out / "directed/{test}.itf.json")
    for seed in (42, 137):
        cwd = out / f"sim-{seed}"
        cwd.mkdir()
        run(out, f"sim-{seed}", RAVEN, "quint", "simulate", MODEL, "safe", "50", "40", str(seed), cwd=cwd)
    paths = inventory(out)
    bad = controls(out)
    if quint_only:
        print(f"Quint inventory: {len(paths)} traces; truncated control rejected", flush=True)
        return
    for mode, flags in [("debug", ["-o:none", "-debug"]), ("speed", ["-o:speed"])]:
        exe = out / ("replay-" + mode)
        run(out, "build-" + mode, "odin", "build", PKG / "replay", "-collection:emaki=odin",
            "-vet", *flags, f"-out:{exe}")
        for phase in ("clean", "restored"):
            report = run(out, f"{mode}-{phase}", exe, *paths)
            if report.strip() != f"Replayed {len(paths)} traces (stream_composer) leaks=0 bad_frees=0":
                raise RuntimeError(f"unexpected replay result {report}")
            print(mode, phase, report.strip(), flush=True)
            if phase == "clean":
                for path, expected in bad.items():
                    run(out, f"{mode}-{path.stem}", exe, path, reject=expected)


@contextmanager
def isolated_scratch():
    """Create a private run directory under the checkout build root.

    Sandboxed workers may not write there; fall back to a private run
    directory under the checkout's .raven, still cleaned up on exit and
    still pointed to by TMPDIR/TMP/TEMP for the duration of the run.
    Only creation failures fall back, never failures inside the run.
    """
    base = subprocess.check_output([sys.executable, "-B", "scripts/odin_paths.py"],
                                   cwd=ROOT, text=True).strip()
    selected = None
    failure = None
    for parent in (base, str(ROOT / ".raven")):
        try:
            selected = tempfile.TemporaryDirectory(prefix="run.", dir=parent)
            break
        except OSError as error:
            failure = error
    if selected is None:
        raise failure
    with selected as scratch:
        os.environ.update(TMPDIR=scratch, TMP=scratch, TEMP=scratch)
        yield scratch


if __name__ == "__main__":
    if len(sys.argv) not in (1, 3) or (len(sys.argv) == 3 and sys.argv[1] not in ('--quint-only', '--replay')):
        raise SystemExit('usage: verify_replay.py [--quint-only|--replay EMPTY_STAGE_DIR]')
    stage = None
    if len(sys.argv) == 3:
        stage = Path(sys.argv[2])
        if not stage.is_absolute() or not stage.is_dir() or any(stage.iterdir()):
            raise SystemExit('stage must be an absolute empty directory')
    with isolated_scratch():
        verify(stage, quint_only=len(sys.argv) == 3 and sys.argv[1] == '--quint-only')
