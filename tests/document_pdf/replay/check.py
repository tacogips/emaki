"""Replay the document_pdf host model through the production Panel.

Run from the checkout root with RAVEN_RUN_DIR set, normally through odin/document_pdf/check.py,
which runs under `bin/raven builds run` so the pinned `quint` and `odin` are on PATH. Every
step runs in the foreground with a timeout. Complete output goes to
RAVEN_RUN_DIR/document-pdf-replay/replay.log.

1. `quint test` exports the directed witnesses and `quint run` exports fixed-seed traces, both
   as ITF. Each directed witness has its exact state count and the set covers every action.
2. The driver is built checked and optimized and replays every trace. Its step and per-action
   counts must equal the counts computed here from the JSON.
3. Five controls corrupt exactly one expected field of a copy and require exit 1 at the exact
   step with the exact field, expected and actual values, stable over two runs.
4. Three compiled mutations of a mirror of odin/document_pdf must each be detected.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import fault_controls
import raven_home
import check_modes  # noqa: E402

MODEL = Path("odin/document_pdf/host.qnt")
SRC = Path("tests/document_pdf/replay")
COLLECTION = "-collection:emaki=odin"
TIMEOUT = 900
DIRECTED_SEED = 20261222
SEEDS = (19, 71, 305)
VARS = ["act", "st", "out", "obs"]
DIRECTED = {
    "delayedCompletionTest": 12,
    "hideShowAndGestureTest": 22,
    "editDeleteUndoTest": 19,
    "releaseTest": 12,
    "inputBeforeDocumentTest": 6,
}
OPS = ("init", "configure", "replace", "visible", "draw", "submit", "commit", "settle", "abandon",
       "down", "up", "wheel", "close")
ALLOWED_IMPORT = re.compile(r'^(base:|core:|emaki:(document_host|document_pdf|page)$|\.\./\.\./\.\./quint-odin$|\.\./support$)')

RUN_ROOT = os.environ.get("RAVEN_RUN_DIR")
WORK = Path(RUN_ROOT) / "document-pdf-replay" if RUN_ROOT else None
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


def show(value):
    value = num(value)
    if isinstance(value, bool):
        return "true" if value else "false"
    return str(value)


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
            counts[state["act"]["op"]] += 1  # each initial state is counted once in the histogram
            if state["act"]["op"] != "init":
                states += 1  # but it is never an applied transition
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
    missing = [op for op, n in covered.items() if n == 0 and op != "init"]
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


def build(src=SRC, collection=COLLECTION, tag="", labels=None):
    binaries = {}
    for label, flags in check_modes.select(("checked", ("-o:none", "-debug")), ("speed", ("-o:speed",))):
        if labels and label not in labels:
            continue
        out = WORK / f"replay{tag}-{label}"
        run("odin", "build", src, collection, "-vet", "-vet-packages:main,document_pdf", *flags, f"-out:{out}",
            label=f"odin build {tag.strip('-') + ' ' if tag else ''}{label}")
        binaries[label] = out
    return binaries


def replay(binary, paths, label):
    """Replays traces and checks the driver's own counts against the JSON."""
    _, out = run(binary, *paths, label=label)
    m = re.search(rf"Replayed {len(paths)} traces \(document_pdf\) leaks=0 bad_frees=0", out)
    s = re.search(r"document_pdf replay steps=(\d+)", out)
    o = re.search(r"document_pdf replay ops (.*)", out)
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


def control(binary, source, name, pick, group, key, new, op):
    """Corrupts one expected field of a copy and requires the exact failure."""
    before = digest(source)
    data = json.loads(Path(source).read_text())
    index = next((i for i, s in enumerate(data["states"]) if pick(s)), None)
    if index is None:
        fail(f"control {name}: no step to corrupt")
    row = data["states"][index]
    if row["act"]["op"] != op:
        fail(f"control {name}: step {index} is {row['act']['op']}, expected {op}")
    actual = show(row[group][key])
    row[group][key] = new
    want = show(new)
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
        if fields != [f"  field {group}.{key}: expected {want} actual {actual}"]:
            fail(f"control {name}: wrong field diagnostics {fields}")
        seen.append(out)
    if seen[0] != seen[1]:
        fail(f"control {name}: the diagnostic is not stable")
    if digest(source) != before:
        fail(f"control {name}: the pristine witness changed")
    replay(binary, [source], f"pristine after {name}")


def controls(binary, directed):
    edit = directed["editDeleteUndoTest"]
    gesture = directed["hideShowAndGestureTest"]
    delayed = directed["delayedCompletionTest"]
    release = directed["releaseTest"]
    control(binary, edit, "gen", lambda s: s["act"]["op"] == "replace" and num(s["act"]["n"]) == 0,
            "obs", "gen", 99, "replace")
    control(binary, gesture, "capture", lambda s: s["act"]["op"] == "down" and num(s["out"]["capOut"]) == 1,
            "out", "capOut", 7, "down")
    control(binary, delayed, "shown", lambda s: s["act"]["op"] == "settle" and s["out"]["display"] is True,
            "obs", "shown", 5, "settle")
    control(binary, gesture, "stale", lambda s: s["act"]["op"] == "up" and s["out"]["err"] == "stale",
            "out", "err", "none", "up")
    control(binary, release, "closed", lambda s: s["act"]["op"] == "close" and s["obs"]["closed"] is True,
            "obs", "closed", False, "close")


def mirror(name, edit):
    """Copies odin/document_pdf, links the rest of odin and applies one source mutation."""
    root = WORK / f"mirror-{name}" / "odin"
    shutil.rmtree(root.parent, ignore_errors=True)
    root.mkdir(parents=True)
    for entry in Path("odin").iterdir():
        if entry.name == "document_pdf":
            continue
        (root / entry.name).symlink_to(entry.resolve())
    # Packages import "../../vendor/..." relative to the mirror path, so the mirror needs the checkout's vendor tree too.
    (root.parent / "vendor").symlink_to(Path("vendor").resolve())
    shutil.copytree("odin/document_pdf", root / "document_pdf", ignore=shutil.ignore_patterns("*_test.odin", "proofs"))
    path = root / "document_pdf" / "panel.odin"
    text = path.read_text()
    changed = edit(text)
    if changed == text:
        fail(f"mutation {name} did not change panel.odin")
    path.write_text(changed)
    return root


FRESHNESS_ANCHOR = "\tif !fresh(p, d.token.generation, d.stamp) {\n\t\tp.stats.refused_stale += 1\n\t\treturn false, .None\n"


def mutate_freshness(text):
    needle = FRESHNESS_ANCHOR
    if text.count(needle) != 1:
        fail("the settle freshness check was not found exactly once")
    return text.replace(needle, needle.replace("if !fresh(p, d.token.generation, d.stamp) {", "if false {"))


ORIGIN_ANCHOR = "return x - f64(p.layout.origin.x), y - f64(p.layout.origin.y), true"


def mutate_origin(text):
    needle = ORIGIN_ANCHOR
    if text.count(needle) != 1:
        fail("the local point conversion was not found exactly once")
    return text.replace(needle, "return x - f64(p.layout.origin.x) + 5000, y - f64(p.layout.origin.y), true")


RELEASE_ANCHOR = "\t\t\tpe.abort(&p.embeds, e.handle)\n\t\t\te.has_handle = false\n"


def mutate_release(text):
    needle = RELEASE_ANCHOR
    if text.count(needle) != 1:
        fail("the handle abort was not found exactly once")
    return text.replace(needle, "\t\t\te.has_handle = false\n")


def mutations(directed):
    plans = (
        ("freshness", mutate_freshness, ("delayedCompletionTest",), lambda st, out: st == 1 and ("STATE_MISMATCH" in out)),
        ("origin", mutate_origin, ("hideShowAndGestureTest",), lambda st, out: st == 1 and ("out.capOut" in out)),
        ("release", mutate_release, ("releaseTest", "delayedCompletionTest"),
         lambda st, out: st != 0 and ("leases still pending" in out or "did not tear down" in out)),
    )
    for name, edit, witnesses, detected in plans:
        root = mirror(name, edit)
        binary = build(SRC, f"-collection:emaki={root}", f"-mut-{name}", labels=("checked",))["checked"]
        hit = False
        for w in witnesses:
            status, out = run(binary, directed[w], label=f"mutation {name} on {w}", expect=None)
            if detected(status, out):
                hit = True
                break
        if not hit:
            fail(f"mutation {name} was not detected by {witnesses}")
        print(f"+ mutation {name} detected", flush=True)


def shrink_report(binary, seed, path):
    shrunk = WORK / f"shrunk-seed-{seed}.itf.json"
    run(raven_home.raven(), "quint", "shrink", path, shrunk, "--runner", binary, label=f"shrink seed {seed}", expect=None)
    fail(f"seeded trace for seed {seed} diverged; saved {path}, shrunk to {shrunk}")


def main():
    enabled = fault_controls.wanted("verify:document-pdf", [(name, "odin/document_pdf/panel.odin", old) for name, old in
                                     (("freshness", FRESHNESS_ANCHOR), ("origin", ORIGIN_ANCHOR), ("release", RELEASE_ANCHOR))])
    if not RUN_ROOT:
        print("RAVEN_RUN_DIR is not set; run through the mise task")
        raise SystemExit(1)
    if sys.platform != "darwin":
        print("the replay needs the macOS document_pdf package")
        raise SystemExit(1)
    shutil.rmtree(WORK, ignore_errors=True)
    (WORK / "tmp").mkdir(parents=True)
    LOG.write_text("")
    for var in ("TMPDIR", "TMP", "TEMP"):
        os.environ[var] = str(WORK / "tmp")
    for path in (MODEL, SRC / "main.odin"):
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
    if enabled:
        mutations(directed)
    print(f"document_pdf replay check complete; traces and log in {WORK}", flush=True)


if __name__ == "__main__":
    main()
