"""Exercise the three production mutations and one independent ITF corruption."""
import argparse
import difflib
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
sys.path.append(str(Path(__file__).resolve().parents[4] / "scripts"))
import fault_controls
import check_modes  # noqa: E402
import check_jobs  # noqa: E402

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
DECISIONS = HERE.parents[1] / "decisions"
FIXTURE = HERE.parent / "tests/skip.itf.json"
SEED = 69374795
PASS = "Replayed 1 traces (region-skip) leaks=0 bad_frees=0\n"
CASES = {
    "bind": ("region.odin", "if ok && encoded {", "if ok {", "bound", False),
    "cancel": ("region.odin", "cancel = true", "cancel = !ok || encoded", "cancel", True),
    "retire": ("decisions.odin", "if succeeded && (phase == .Ready || phase == .Bound)",
               "if phase == .Ready || (succeeded && phase == .Bound)", "retired", False),
    "oracle": (None, None, None, "bound", True),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def inputs():
    sources = [HERE / "main.odin", HERE / "skip.qnt", FIXTURE]
    for package in (DECISIONS, ROOT / "vendor/raven/quint-odin"):
        sources.extend(f for f in package.glob("*.odin") if not f.name.endswith("_test.odin"))
    return {f.relative_to(ROOT): f.read_bytes() for f in sources}


def verdict(result, binary, trace, case):
    if case is None:
        require(result.returncode == 0 and result.stdout == PASS and not result.stderr,
                "pristine replay failed")
        return
    _, _, _, field, expected = CASES[case]
    allowed = "false" if case == "retire" else "true"
    stderr = (f"{trace} step 3 action encode kind STATE_MISMATCH\n"
              "  trace: source=skip.qnt state_index=3\n"
              f'  action: Action{{op = "encode", allowed = {allowed}}}\n'
              "  detail: implementation state differs from the model\n"
              f"  field {field}: expected {str(expected).lower()} actual {str(not expected).lower()}\n"
              f"  replay: {binary} {trace}\n")
    require(result.returncode == 1 and result.stdout == "" and result.stderr == stderr,
            f"{case} did not produce only the predicted difference")


def execute(cwd, log, cmd):
    start = time.monotonic_ns()
    try:
        result = subprocess.run(cmd, cwd=cwd, text=True, capture_output=True, timeout=check_jobs.TIMEOUT)
    except (OSError, subprocess.TimeoutExpired) as exc:
        print(cmd, repr(exc), file=log, flush=True)
        raise
    print(json.dumps(dict(cwd=str(cwd), args=list(map(str, cmd)), stdout=result.stdout,
                          stderr=result.stderr, status=result.returncode,
                          ns=time.monotonic_ns()-start)), file=log, flush=True)
    return result


def produce(out, log, refusal):
    name = "refusalTest" if refusal else "skipTest"
    result = execute(out, log, ["quint", "test", "skip.qnt", "--backend=rust", f"--match=^{name}$",
                                f"--seed={SEED}", "--max-samples=1", "--out-itf=" + name + ".{seq}.itf.json"])
    require(result.returncode == 0 and not result.stderr and re.fullmatch(
        rf"\s*skip\s+ok {name} passed 1 test\(s\)\s+1 passing \(\d+ms\)\s*", result.stdout),
        "invalid Quint producer output")
    trace = out / (name + ".0.itf.json")
    require(list(out.glob(name + ".*.itf.json")) == [trace], "wrong trace count")
    generated = json.loads(trace.read_bytes())
    expected = json.loads(FIXTURE.read_bytes())
    if refusal:
        expected["states"][3].update(allowed=False, retired=False, phase={"#bigint": "1"})
    meta = generated["#meta"]
    for key in ("timestamp", "description", "format-description"):
        meta.pop(key, None)
    require(json.dumps(generated, sort_keys=True) == json.dumps(expected, sort_keys=True),
            "generated witness differs from the checked-in regression")
    return trace


def exercise(out, log, sources, mode, case, original):
    folder = out / mode / case
    for relative, data in sources.items():
        path = folder / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    trace = folder / original.name
    sources = dict(sources)
    sources[Path(trace.name)] = original.read_bytes()
    trace.write_bytes(original.read_bytes())
    binary = folder / "replay"
    flags = ["-debug", "-o:none"] if mode == "debug" else ["-o:speed"]  # check-modes: flags of a mode chosen by the helper
    build = ["odin", "build", HERE.relative_to(ROOT), *flags, "-vet", "-strict-style",
             "-warnings-as-errors", "-out:" + str(binary)]
    filename, before, after, _, _ = CASES[case]
    target = folder / DECISIONS.relative_to(ROOT) / filename if filename else trace
    clean = target.read_bytes()
    if filename:
        require(clean.count(before.encode()) == 1, "ambiguous production mutation")
        mutant = clean.replace(before.encode(), after.encode())
    else:
        require(clean.count(b'"bound":false') == 4, "unexpected ITF bound layout")
        pos = clean.rindex(b'"bound":false')
        mutant = clean[:pos] + clean[pos:].replace(b'"bound":false', b'"bound":true', 1)
        changed = json.loads(clean)
        changed["states"][3]["bound"] = True
        require(changed == json.loads(mutant), "corrupted more than one field")

    def replay(changed):
        for relative, data in sources.items():
            path = folder / relative
            require(path.read_bytes() == (mutant if changed and path == target else data),
                    f"unexpected input change {relative}")
        binary.unlink(missing_ok=True)
        built = execute(folder, log, build)
        require(built.returncode == 0 and not built.stdout and not built.stderr and binary.is_file(),
                f"wrong build result {case}")
        verdict(execute(folder, log, [binary, trace]), binary, trace, case if changed else None)

    replay(False)
    print(mode, case, target.name, digest(clean), digest(mutant), file=log)
    print("".join(difflib.unified_diff(clean.decode().splitlines(True), mutant.decode().splitlines(True),
                                       "original", "mutant")), file=log, flush=True)
    try:
        target.write_bytes(mutant)
        replay(True)
    finally:
        target.write_bytes(clean)
        replay(False)
    print("PASS", mode, case, "pristine mutant restored", file=log, flush=True)


def run(out, enabled=None):
    if enabled is None:
        enabled = fault_controls.wanted("verify:video-region", [
            (name, DECISIONS / file, old) for name, (file, old, *_) in CASES.items() if file is not None
        ])
    pristine = inputs()
    (out / "skip.qnt").write_bytes(pristine[(HERE / "skip.qnt").relative_to(ROOT)])
    with (out / "checks.log").open("x") as log:
        print({str(k): digest(v) for k,v in pristine.items()}, file=log)
        try:
            for cmd in (["odin", "version"], ["quint", "--version"], ["quint", "typecheck", "skip.qnt"]):
                require(execute(out, log, cmd).returncode == 0, "tool or typecheck failed")
            skip, refusal = produce(out, log, False), produce(out, log, True)
            builds = check_modes.select("debug", "speed")
            runs = 0
            for mode in builds:
                for case in (CASES if enabled else ("oracle",)):
                    exercise(out, log, pristine, mode, case, refusal if case == "retire" else skip)
                    runs += 1
        finally:
            require(inputs() == pristine, "checkout changed during verification")
    print(f"PASS skip {"controls" if enabled else "input refusal"} builds={','.join(builds)} mutations={runs} baseline={runs} restored={runs}")


if __name__ == "__main__":
    root = subprocess.check_output(["python3", "-B", "scripts/odin_paths.py"], cwd=ROOT, text=True, timeout=check_jobs.TIMEOUT).strip()
    sys.path.insert(0, str(ROOT / "scripts"))
    import raven_home
    base = raven_home.output_dir(ROOT)
    base.mkdir(parents=True, exist_ok=True)
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path)
    out = parser.parse_args().output
    if out is None:
        out = Path(tempfile.mkdtemp(prefix="skip-controls.", dir=base))
    else:
        require(out.is_absolute() and out.parent.resolve(strict=True).is_relative_to(base), "invalid evidence path")
        out.mkdir(mode=0o700)
    print(out, flush=True)
    with tempfile.TemporaryDirectory(prefix="run.", dir=root) as scratch:
        os.environ.update(TMPDIR=scratch, TMP=scratch, TEMP=scratch)
        run(out)
