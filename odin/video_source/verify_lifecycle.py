"""Quint Rust traces and independent playback replay. Preserve all evidence under the Raven output directory."""
from collections import Counter
import json
from pathlib import Path
import subprocess
import tempfile
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from mise_versions import quint_version
import fault_controls
import raven_home
import check_modes  # noqa: E402
import check_jobs  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PKG = Path("odin/video_source")
SEEDS = (69374795, 69374796)
LENGTHS = {"discardTest": 16, "repeatedTest": 18, "reverseTest": 27, "reuseTest": 31}
RANDOM_TRACES, RANDOM_LENGTH, PAUSED_LENGTH = 100, 41, 4
PAUSED = PKG / "tests/paused-end.itf.json"
WITNESSES = {
    ("acquire", "Empty"), ("encode", "Bound"), ("encode", "Full"), ("encode", "Mapping"),
    ("encode", "Ready"), ("encode", "Stale"), ("invalidRow", "Stale"), ("deliver", "Stale"),
    ("join", "Busy"), ("close", "Busy"), ("pending", "Pending"), ("cancel", "Phase"),
    ("reject", "Refused"), ("cancel", "Ok"), ("complete", "Publish"), ("complete", "Ok"),
    ("error", "GPU_Error"), ("restart", "Ok"), ("forgeStamp", "Stale"), ("forgeRoute", "Stale"),
    ("oldGeneration", "Stale"),
}


def run(directory, name, args, code=0, cwd=ROOT):
    print("+", name, flush=True)
    log = directory / (name + ".log")
    try:
        p = subprocess.run(args, cwd=cwd, capture_output=True, timeout=check_jobs.TIMEOUT)
    except subprocess.TimeoutExpired as exc:
        output = ((exc.stdout or b"") + (exc.stderr or b"")).decode(errors="replace")
        log.write_text(" ".join(map(str, args)) + "\n" + output + f"\ntimeout after {check_jobs.TIMEOUT} seconds\n")
        raise
    except OSError as exc:
        log.write_text(" ".join(map(str, args)) + f"\nlaunch failed: {exc}\n")
        raise
    output = (p.stdout + p.stderr).decode(errors="replace")
    log.write_text(" ".join(map(str, args)) + "\n" + output + f"\nexit={p.returncode}\n")
    (directory / (name + ".json")).write_text(json.dumps(
        {"argv": list(map(str, args)), "exit": p.returncode, "output": output}))
    if p.returncode != code:
        raise ValueError(f"{log} expected exit {code}, got {p.returncode}: {output[-800:]}")
    return output


def generate(work):
    model = PKG / "lifecycle.qnt"
    quint = run(work, "version", ["quint", "--version"]).strip()
    if quint != quint_version():
        raise ValueError(f"Quint version differs from the mise pin: {quint!r}")
    run(work, "typecheck", ["quint", "typecheck", model])
    run(work, "directed", ["quint", "test", model, "--backend=rust", "--match=Test$",
        "--seed=69374795", "--max-samples=1", f"--out-itf={work}/directed_{{test}}_{{seq}}.itf.json"])
    for seed in SEEDS:
        run(work, f"random-{seed}", ["quint", "run", model, "--backend=rust", "--invariant=safe",
            f"--seed={seed}", "--max-samples=100", "--max-steps=40", "--n-traces=100",
            f"--out-itf={work}/random_{seed}_{{seq}}.itf.json", "--verbosity=1"])


def validate(work):
    directed = sorted(work.glob("directed_*.itf.json"))
    traces = []
    seen = set()
    actions = Counter()
    witnesses = set()
    for path in directed:
        name = path.name.split("_")[1]
        if name in seen or name not in LENGTHS:
            raise ValueError(path)
        seen.add(name)
        traces.append((path, LENGTHS[name]))
    if seen != set(LENGTHS):
        raise ValueError("missing directed traces")
    for seed in SEEDS:
        paths = sorted(work.glob(f"random_{seed}_*.itf.json"))
        if len(paths) != RANDOM_TRACES:
            raise ValueError(f"seed {seed} emitted {len(paths)} traces")
        traces.extend((path, RANDOM_LENGTH) for path in paths)
    traces.append((ROOT/PAUSED, PAUSED_LENGTH))
    for path, size in traces:
        states = json.loads(path.read_bytes())["states"]
        if len(states) != size or states[0]["op"] != "init":
            raise ValueError(f"truncated or malformed {path}")
        actions.update(s["op"] for s in states)
        if path in directed:
            witnesses.update((s["op"], s["v"]["status"]) for s in states)
            if states[-1]["s"]["closed"] != {"#bigint":"1"}:
                raise ValueError(f"{path} did not drain")
    if WITNESSES - witnesses:
        raise ValueError(f"missing witnesses {WITNESSES - witnesses}")
    # Recorded before the runner sees any path; audit() compares it with what was executed.
    (work / "manifest.json").write_text(json.dumps(
        [{"path": str(path), "states": size} for path, size in traces]))
    print(f"{len(traces)} traces, {sum(actions.values())} states, {len(witnesses)} directed observations")
    return [path for path, _ in traces]


def audit(work, modes):
    """Check the recorded manifest against the declared inputs and each executed replay."""
    work = work.resolve(strict=True)
    manifest = json.loads((work / "manifest.json").read_bytes())
    paths = [entry["path"] for entry in manifest]
    if len({Path(p).resolve() for p in paths}) != len(paths):
        raise ValueError("duplicate trace in the manifest")
    groups = Counter()
    states = 0
    for entry in manifest:
        path = Path(entry["path"]).resolve(strict=True)
        parts = path.name.split("_")
        if path == (ROOT / PAUSED).resolve():
            group, size = ("paused",), PAUSED_LENGTH
        elif path.parent == work and parts[0] == "directed" and parts[1] in LENGTHS:
            group, size = ("directed", parts[1]), LENGTHS[parts[1]]
        elif path.parent == work and parts[0] == "random":
            group, size = ("random", int(parts[1])), RANDOM_LENGTH
        else:
            raise ValueError(f"undeclared trace {path}")
        actual = len(json.loads(path.read_bytes())["states"])
        if not actual == size == entry["states"]:
            raise ValueError(f"truncated or malformed {path}")
        groups[group] += 1
        states += actual
    declared = {("directed", name): 1 for name in LENGTHS}
    declared.update({("random", seed): RANDOM_TRACES for seed in SEEDS})
    declared[("paused",)] = 1
    if groups != declared:
        raise ValueError(f"manifest does not hold the declared inputs: {dict(groups)}")
    for mode in modes:
        record = json.loads((work / f"replay-{mode}.json").read_bytes())
        argv = record["argv"]
        if Path(argv[0]).resolve() != work / f"runner-{mode}" or argv[1:] != paths:
            raise ValueError(f"{mode} replay arguments differ from the manifest")
        expected = f"Replayed {len(paths)} traces (video_source) leaks=0 bad_frees=0"
        if record["exit"] != 0 or record["output"].strip() != expected:
            raise ValueError(f"{mode} replay status or output: exit {record['exit']} {record['output'][-400:]}")
    return len(paths), states


def build(work, name, mode, cwd=ROOT):
    exe = work / name
    run(work, "build-"+name, ["odin", "build", PKG/"replay", "-vet", "-strict-style",
        "-warnings-as-errors", "-o:"+mode, "-out:"+str(exe)], cwd=cwd)
    return exe


def replay(work, name, exe, traces):
    result = run(work, name, [exe, *traces])
    if result.strip() != f"Replayed {len(traces)} traces (video_source) leaks=0 bad_frees=0":
        raise ValueError(result)
    print(result.strip())


def negative(work, exe):
    trace = next(work.glob("directed_discardTest_*.itf.json"))
    for case, kind in (("unknown", "ACTION_REJECTED"), ("missing", "DECODE"), ("count", "STATE_MISMATCH")):
        data = json.loads(trace.read_bytes())
        row = data["states"][7]
        if case == "unknown":
            row["op"] = "notAnAction"
        elif case == "missing":
            del row["v"]["outstanding"]
        else:
            row["v"]["outstanding"] = {"#bigint":"0"}
        control = work / (case + ".itf.json")
        control.write_text(json.dumps(data))
        error = run(work, case, [exe, control], 1)
        if "step 7 action " not in error or "kind " + kind not in error:
            raise ValueError(error)
        if case == "count" and "field v.outstanding: expected 0 actual 1" not in error:
            raise ValueError(error)



PENDING_ANCHOR = "case .GPU_Error:\n\t\treturn {phase = .Vacant, retired = true}\n\tcase .Pending, .Other_Error:"


def pending_mutation(work):
    """Prove that a pending-as-terminal bug fails at the first pending poll."""
    import difflib
    import shutil
    case = work / "pending-retirement"
    case.mkdir()
    trace = next(work.glob("directed_discardTest_*.itf.json"))
    shutil.copytree(ROOT/"odin", case/"odin", symlinks=True, ignore=shutil.ignore_patterns(".git"))
    shutil.copytree(ROOT/"vendor/raven/quint-odin", case/"vendor/raven/quint-odin")
    source = case / PKG / "decisions/decisions.odin"
    before = source.read_text()
    old = PENDING_ANCHOR
    new = old.replace(".GPU_Error:", ".GPU_Error, .Pending:").replace("case .Pending, .Other_Error:", "case .Other_Error:")
    if before.count(old) != 1:
        raise ValueError("pending site missing or ambiguous")
    replay(case, "baseline", build(case, "clean", "none", case), [trace])
    after = before.replace(old, new)
    (case/"control.diff").write_text("".join(difflib.unified_diff(
        before.splitlines(True), after.splitlines(True), "clean", "changed")))
    try:
        source.write_text(after)
        mutant = build(case, "changed", "none", case)
        small = case / "minimum.itf.json"
        run(case, "shrink", [str(raven_home.raven()), "quint", "shrink", trace, small, "--runner", mutant])
        if len(json.loads(small.read_bytes())["states"]) != 8:
            raise ValueError("expected the first pending observation at index 7")
        for name, path in (("full", trace), ("minimum", small)):
            log = run(case, name, [mutant, path], 1)
            fields = [line.strip() for line in log.splitlines() if line.strip().startswith("field ")]
            if "step 7 action pending kind STATE_MISMATCH" not in log or fields != [
                "field v.outstanding: expected 1 actual 0"
            ]:
                raise ValueError(log)
    finally:
        source.write_text(before)
    replay(case, "restored", build(case, "restored-bin", "none", case), [trace, small])
    print("pending mutation at step 7, outstanding expected 1 actual 0, clean restoration")


def verify(work):
    enabled = fault_controls.wanted("verify:video-source", [
        ("pending-retirement", PKG / "decisions/decisions.odin", PENDING_ANCHOR),
    ])
    generate(work)
    paths = validate(work)
    for mode in check_modes.modes():
        exe = build(work, "runner-"+mode, mode)
        replay(work, "replay-"+mode, exe, paths)
        if mode == "none":
            negative(work, exe)
    if enabled:
        pending_mutation(work)


if __name__ == "__main__":
    dest = Path(tempfile.mkdtemp(prefix="video-lifecycle.", dir=raven_home.output_dir()))
    print(dest, flush=True)
    verify(dest)
