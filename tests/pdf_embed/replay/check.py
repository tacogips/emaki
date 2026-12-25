"""Replay the two-slot pdf_embed model through the public Odin API.

Run from the checkout root with RAVEN_RUN_DIR set, normally through a mise task that wraps
`.raven/raven builds run` so the pinned `quint` and `odin` are on PATH. Every step runs in the
foreground with a timeout. Complete output goes to RAVEN_RUN_DIR/pdf-embed-replay/replay.log.

1. `quint test` exports the directed witnesses and `quint run` exports fixed-seed traces, both
   as ITF. Each directed witness must have its exact state count and the directed set must
   cover every action of the model. Seeded traces must be nonempty and start at init.
2. The replay driver is built checked and optimized and replays every trace. Its step and
   per-action counts must equal the counts computed here from the JSON.
3. Five controls copy a pristine witness, corrupt exactly one expected field and require the
   driver to fail with exit 1 at the exact step with the exact field, expected and actual
   values, once with a stable diagnostic on a second run. The pristine witness is then
   byte-identical and replays cleanly again.
4. A divergence in a seeded trace is shrunk with quint-odin/shrink.py and reported with its seed.

Compilation errors, crashes, timeouts, a missing tool or a wrong diagnostic fail the check.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_modes  # noqa: E402

MODEL = Path("odin/pdf_embed/embed.qnt")
SRC = Path("tests/pdf_embed/replay")
SHRINK = Path("quint-odin/shrink.py")
COLLECTION = "-collection:emaki=odin"
TIMEOUT = 900
DIRECTED_SEED = 20261221
SEEDS = (17, 83, 211)
VARS = ["act", "st", "out", "obs", "fresh"]
# Exact number of states (init plus one per transition) of each directed witness.
DIRECTED = {
    "captureLifecycleTest": 14,
    "lassoSaturationTest": 1037,
    "revisionAndUndoTest": 16,
    "hideShowAndChoiceTest": 16,
    "failuresAndRetryTest": 16,
    "framesAndDelayedCompletionTest": 17,
    "twoInstancesTest": 18,
    "staleCaptureAcrossStatesTest": 22,
}
OPS = (
    "init", "report", "host_visible", "resolve", "deny", "layout", "set_visible", "set_tool", "highlights",
    "choose", "wheel", "down", "move", "up", "cancel", "prepare", "complete", "poll", "release", "destroy",
)
ALLOWED_IMPORT = re.compile(r'^(base:|core:|emaki:(element_host|page|pdf_cache|pdf_embed|pdf_reader)$|\.\./\.\./\.\./quint-odin$)')

RUN_ROOT = os.environ.get("RAVEN_RUN_DIR")
WORK = Path(RUN_ROOT) / "pdf-embed-replay" if RUN_ROOT else None
LOG = WORK / "replay.log" if WORK else None


def fail(message):
    print(f"REPLAY CHECK FAILED: {message}; log {LOG}", flush=True)
    raise SystemExit(1)


def run(*args, label=None, expect=0, env=None):
    """Runs one foreground command, logs it completely and returns (status, output)."""
    argv = [str(a) for a in args]
    name = label or Path(argv[0]).name
    with LOG.open("a") as log:
        log.write("$ " + " ".join(argv) + "\n")
    try:
        proc = subprocess.run(argv, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              timeout=TIMEOUT, env=env)
    except subprocess.TimeoutExpired as exc:
        with LOG.open("a") as log:
            log.write(f"timeout after {TIMEOUT}s\n{exc.stdout or ''}\n")
        fail(f"{name} timed out")
    except FileNotFoundError:
        fail(f"{name}: tool {argv[0]} is missing")
    with LOG.open("a") as log:
        log.write(proc.stdout + f"exit {proc.returncode}\n")
    print(f"+ {name} -> {proc.returncode}", flush=True)
    if expect is not None and proc.returncode != expect:
        print(proc.stdout[-3000:])
        fail(f"{name} exited {proc.returncode}, expected {expect}")
    return proc.returncode, proc.stdout


def num(value):
    if isinstance(value, dict) and "#bigint" in value:
        return int(value["#bigint"])
    return value


def load(path):
    data = json.loads(Path(path).read_text())
    if sorted(data.get("vars", [])) != sorted(VARS):
        fail(f"{path} has variables {data.get('vars')}, expected {VARS}")
    if not isinstance(data.get("states"), list) or not data["states"]:
        fail(f"{path} has no states")
    if data["states"][0]["act"]["op"] != "init":
        fail(f"{path} does not start with init")
    for state in data["states"]:
        if state["act"]["op"] not in OPS:
            fail(f"{path} has unknown action {state['act']['op']}")
    return data


def op_counts(paths):
    counts = dict.fromkeys(OPS, 0)
    states = 0
    for path in paths:
        for state in load(path)["states"]:
            counts[state["act"]["op"]] += 1
            states += 1
    return states, counts


def audit_sources():
    for path in sorted(SRC.glob("*.odin")):
        for line in path.read_text().splitlines():
            m = re.match(r'\s*import\s+(?:\w+\s+)?"([^"]+)"', line)
            if m and not ALLOWED_IMPORT.match(m.group(1)):
                fail(f"{path} imports {m.group(1)}, which is outside the public replay surface")


def export_traces():
    names = tuple(DIRECTED)
    run("quint", "test", MODEL, "--backend", "rust", f"--seed={DIRECTED_SEED}",
        "--match", "^(" + "|".join(names) + ")$", "--out-itf", WORK / "{test}.itf.json", label="quint test")
    directed = {name: WORK / f"{name}.itf.json" for name in names}
    for name, path in directed.items():
        if not path.is_file() or path.stat().st_size == 0:
            fail(f"directed witness {name} was not exported")
        states = len(load(path)["states"])
        if states != DIRECTED[name]:
            fail(f"{name} has {states} states, expected {DIRECTED[name]}")
    _, covered = op_counts(directed.values())
    missing = [op for op, n in covered.items() if n == 0]
    if missing:
        fail(f"the directed witnesses never take {missing}")
    seeded = {}
    for seed in SEEDS:
        path = WORK / f"run-{seed}.itf.json"
        run("quint", "run", MODEL, "--invariant=safe", "--backend", "rust", f"--seed={seed}",
            "--max-samples=50", "--max-steps=40", "--out-itf", path, label=f"quint run seed {seed}")
        if not path.is_file() or path.stat().st_size == 0 or len(load(path)["states"]) < 2:
            fail(f"seeded trace {seed} is empty")
        seeded[seed] = path
    return directed, seeded


def build():
    binaries = {}
    for label, flags in check_modes.select(("checked", ("-o:none", "-debug")), ("speed", ("-o:speed",))):
        out = WORK / f"replay-{label}"
        run("odin", "build", SRC, COLLECTION, "-vet", "-vet-packages:main,pdf_embed", *flags, f"-out:{out}",
            label=f"odin build {label}")
        binaries[label] = out
    return binaries


def replay(binary, paths, label):
    """Replays traces and checks the driver's own counts against the JSON."""
    _, out = run(binary, *paths, label=label)
    m = re.search(rf"Replayed {len(paths)} traces \(pdf_embed\) leaks=0 bad_frees=0", out)
    s = re.search(r"pdf_embed replay steps=(\d+)", out)
    o = re.search(r"pdf_embed replay ops (.*)", out)
    if not (m and s and o):
        fail(f"{label} did not report a clean replay")
    states, counts = op_counts(paths)
    if int(s.group(1)) != states:
        fail(f"{label} applied {s.group(1)} steps, expected {states}")
    reported = {k: int(v) for k, v in (item.split("=") for item in o.group(1).split())}
    if reported != counts:
        fail(f"{label} action counts {reported} differ from the trace {counts}")
    return out


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def control(binary, source, name, pick, change, op, field, want, got):
    """Corrupts one expected field of a copy and requires the exact failure."""
    before = digest(source)
    data = json.loads(Path(source).read_text())
    index = next((i for i, s in enumerate(data["states"]) if pick(s)), None)
    if index is None:
        fail(f"control {name}: no step to corrupt")
    if data["states"][index]["act"]["op"] != op:
        fail(f"control {name}: step {index} is {data['states'][index]['act']['op']}, expected {op}")
    change(data["states"][index])
    bad = WORK / f"tampered-{name}.itf.json"
    bad.write_text(json.dumps(data))
    seen = []
    for _ in range(2):
        status, out = run(binary, bad, label=f"control {name}", expect=None)
        lines = out.splitlines()
        if status != 1:
            fail(f"control {name}: exit {status}, expected 1")
        if not lines or lines[0] != f"{bad} step {index} action {op} kind STATE_MISMATCH":
            fail(f"control {name}: wrong first line {lines[:1]}")
        fields = [line for line in lines if line.startswith("  field ")]
        if fields != [f"  field {field}: expected {want} actual {got}"]:
            fail(f"control {name}: wrong field diagnostics {fields}")
        seen.append(out)
    if seen[0] != seen[1]:
        fail(f"control {name}: the diagnostic is not stable")
    if digest(source) != before:
        fail(f"control {name}: the pristine witness changed")
    replay(binary, [source], f"pristine after {name}")


def controls(binary, directed):
    capture = directed["captureLifecycleTest"]
    def bump_emitted(s): s["out"]["emitted"] = 2
    def bump_points(s): s["obs"][0]["points"] = 3
    def flip_fresh(s): s["fresh"] = [True]
    def bump_igen(s): s["st"]["held"][0]["igen"] = 4
    def stale_fb(s): s["out"]["fb"] = "stale"
    control(binary, capture, "emitted", lambda s: num(s["out"]["emitted"]) == 1, bump_emitted,
            "up", "out.emitted", 2, 1)
    control(binary, capture, "points", lambda s: s["act"]["op"] == "down" and num(s["obs"][0]["points"]) == 2,
            bump_points, "down", "obs[0].points", 3, 2)
    control(binary, directed["framesAndDelayedCompletionTest"], "fresh",
            lambda s: s["fresh"] == [False], flip_fresh, "layout", "fresh", "[true]", "[false]")
    control(binary, directed["revisionAndUndoTest"], "identity",
            lambda s: s["act"]["op"] == "resolve" and s["out"]["fb"] == "ok" and num(s["st"]["held"][0]["igen"]) == 3,
            bump_igen, "resolve", "st.held[0].igen", 4, 3)
    control(binary, directed["failuresAndRetryTest"], "fallback",
            lambda s: s["out"]["fb"] == "ok", stale_fb, "resolve", "out.fb", "stale", "ok")


def shrink_report(binary, seed, path):
    shrunk = WORK / f"shrunk-seed-{seed}.itf.json"
    run(sys.executable, "-B", SHRINK, path, shrunk, "--runner", binary, label=f"shrink seed {seed}", expect=None)
    fail(f"seeded trace for seed {seed} diverged; saved {path}, shrunk to {shrunk}")


def main():
    if not RUN_ROOT:
        print("RAVEN_RUN_DIR is not set; run through the mise task")
        raise SystemExit(1)
    if sys.platform != "darwin":
        print("the replay needs the macOS pdf_embed package")
        raise SystemExit(1)
    shutil.rmtree(WORK, ignore_errors=True)
    (WORK / "tmp").mkdir(parents=True)
    LOG.write_text("")
    for var in ("TMPDIR", "TMP", "TEMP"):
        os.environ[var] = str(WORK / "tmp")
    for path in (MODEL, SHRINK, SRC / "main.odin", SRC / "codec.odin", SRC / "fixture.odin"):
        if not Path(path).is_file():
            fail(f"missing required file {path}")
    audit_sources()
    directed, seeded = export_traces()
    binaries = build()
    for label, binary in binaries.items():
        for name, path in directed.items():
            replay(binary, [path], f"{label} replay {name}")
        for seed, path in seeded.items():
            status, out = run(binary, path, label=f"{label} replay seed {seed}", expect=None)
            if status != 0:
                print(out[-3000:])
                shrink_report(binary, seed, path)
            replay(binary, [path], f"{label} counts seed {seed}")
        replay(binary, [*directed.values(), *seeded.values()], f"{label} replay all")
    controls(binaries["checked"], directed)
    print(f"pdf_embed replay check complete; traces and log in {WORK}", flush=True)


if __name__ == "__main__":
    main()
