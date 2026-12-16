"""Generate fresh Rust ITFs and replay every transition through the Metal view."""
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
import json
import os
import shutil
import subprocess
import tempfile

MODEL = Path("odin/terminal/parity/view.qnt")
START = 20261216
SEEDS = range(START, START + 100)
DIRECTED = {
    "followTest": "append draw",
    "readerTest": "wheel wheel append draw",
    "suspendedClearTest": "resize clear resize draw hop",
    "markRevealTest": "mark",
    "promptRoleTest": "draw publish hop",
    "narrowScrollTest": "draw shift draw",
    "retryTest": "oom draw draw",
    "stripRefusalTest": "draw shift draw",
    "scaleReverseTest": "draw scale draw scale draw",
    "drainedCloseTest": "resize hop close idle",
}
OPS = set("init draw release scale resize wheel append publish clear oom shift mark hop close idle".split())
ENV = "TERMINAL_PARITY_ITF"


def run(root, name, command, *, directory=None, failure=None):
    env = dict(os.environ, MTL_DEBUG_LAYER="1")
    env.pop(ENV, None)
    if directory is not None:
        env[ENV] = str(directory)
    result = subprocess.run(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (root / f"{name}.log").write_bytes(result.stdout)
    (root / f"{name}.json").write_text(json.dumps({
        "argv": list(map(str, command)), "exit": result.returncode,
        "directory": env.get(ENV), "sha256": sha256(result.stdout).hexdigest(),
    }, indent=2))
    text = result.stdout.decode(errors="replace")
    if failure is None:
        valid = result.returncode == 0
    else:
        valid = result.returncode == 1 and failure in text and "1 test failed" in text
    if not valid:
        raise RuntimeError(f"{name} exit {result.returncode} see {root}/{name}.log\n{text[-1200:]}")
    return text


def generate(root):
    traces = root / "traces"
    traces.mkdir()
    original = MODEL.read_bytes()
    (root / "view.qnt").write_bytes(original)
    run(root, "check", [".raven/raven", "quint", "check", MODEL])
    run(root, "directed", ["quint", "test", MODEL, "--match", "Test$", "--backend", "rust",
                           f"--seed={START}", "--out-itf", traces / "{test}.itf.json"])

    def sample(seed):
        run(root, f"sample-{seed}", ["quint", "run", MODEL, "--backend", "rust", "--invariant=safe",
             "--max-samples=300", "--max-steps=60", f"--seed={seed}", "--out-itf",
             traces / f"sample-{seed}.itf.json", "--verbosity=1"])

    with ThreadPoolExecutor(max_workers=2) as pool:
        for i, _ in enumerate(pool.map(sample, SEEDS), 1):
            if i % 20 == 0:
                print("Rust samples", i, flush=True)
    if MODEL.read_bytes() != original:
        raise ValueError("view model changed while generating traces")
    return traces


def inspect(traces):
    names = set(DIRECTED) | {f"sample-{i}" for i in SEEDS}
    if {p.name for p in traces.iterdir()} != {f"{name}.itf.json" for name in names}:
        raise ValueError("unexpected view trace inventory")
    ops = set()
    evidence = {}
    for name in sorted(names):
        path = traces / f"{name}.itf.json"
        if path.is_symlink() or not path.is_file():
            raise ValueError(path)
        raw = path.read_bytes()
        trace = json.loads(raw)
        states = trace["states"]
        steps = [s["op"] for s in states]
        if (trace["#meta"]["source"] != str(MODEL) or trace["#meta"]["status"] != "ok"
                or len(states) < 2 or steps[0] != "init" or "init" in steps[1:]):
            raise ValueError(f"bad view trace {name}")
        if name in DIRECTED and steps[1:] != DIRECTED[name].split():
            raise ValueError(f"wrong directed witness {name}")
        ops.update(steps)
        evidence[name] = {"steps": len(steps)-1, "sha256": sha256(raw).hexdigest()}
    if ops != OPS:
        raise ValueError(f"operation coverage differs {ops ^ OPS}")
    return evidence


def controls(root, binary, traces):
    # Run the same binary as the successful baseline. These failures must be
    # attributed to the view test at its named field or admission check.
    def reject(label, directory, reason):
        out = run(root, label, [binary], directory=directory, failure=reason)
        if out.count("[ERROR]") != 1 or not any(
            line.split()[:2] == ["-", "terminal_view.parity_view_replay"] for line in out.splitlines()
        ):
            raise ValueError(f"unexpected failure in {label}")

    reject("unset", None, "missing TERMINAL_PARITY_ITF")
    reject("absent", root / "absent", "view trace directory unavailable")
    empty = root / "empty"
    empty.mkdir()
    reject("empty", empty, "empty view trace directory")
    copy = root / "controls"
    shutil.copytree(traces, copy)
    first = copy / "drainedCloseTest.itf.json"
    source = first.read_bytes()
    first.unlink()
    reject("missing", copy, "view trace count expected 110 actual 109")
    first.symlink_to(traces / first.name)
    reject("symlink", copy, "invalid view trace file")
    first.unlink()
    record = json.loads(source)
    record["#meta"]["source"] = "odin/terminal/parity/host.qnt"
    first.write_text(json.dumps(record))
    reject("domain", copy, "wrong view trace domain")
    record = json.loads(source)
    record["states"][1]["frame"]["head"] = {"#bigint": "98"}
    first.write_text(json.dumps(record))
    reject("changed-head", copy, "field head: expected 98 actual 97")
    first.write_bytes(source)
    if inspect(copy) != inspect(traces):
        raise ValueError("trace restoration failed")
    restored = run(root, "restored", [binary], directory=copy)
    require_success(restored)


def require_success(text):
    if (text.splitlines().count("terminal view replay passed directed=10 random=100") != 1
            or "Memory tracking is enabled" not in text or "All tests were successful" not in text):
        raise ValueError("missing view replay evidence")


def verify(root, traces):
    if (root / "view.qnt").read_bytes() != MODEL.read_bytes():
        raise ValueError("trace model differs from checkout")
    original = inspect(traces)
    for mode in ("none", "speed"):
        binary = root / f"view-{mode}"
        command = ["odin", "test", "odin/terminal/view", "-vet", f"-o:{mode}",
                   "-keep-executable", "-define:ODIN_TEST_TRACK_MEMORY=true",
                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:TERMINAL_TRACK_IMAGES=true",
                   "-define:TERMINAL_PARITY_REPLAY=true", f"-out:{binary}"]
        if mode == "none":
            command.append("-debug")
        require_success(run(root, mode, command, directory=traces))
        if mode == "none":
            controls(root, binary, traces)
        print("Passed view replay", mode, flush=True)
    if original != inspect(traces) or (root / "view.qnt").read_bytes() != MODEL.read_bytes():
        raise ValueError("replay evidence changed")
    (root / "verified.json").write_text(json.dumps(original, indent=2))


if __name__ == "__main__":
    work = Path(tempfile.mkdtemp(prefix="terminal-view.", dir=".raven")).resolve()
    print(work, flush=True)
    verify(work, generate(work))
