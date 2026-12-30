#!/usr/bin/env python3
"""Run available widget checks and fail closed while required stages are missing."""
import os
import json
import re
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "scripts"))
sys.path.append(str(Path(__file__).resolve().parent / "tests"))
import fault_controls
import check_modes  # noqa: E402

from witness.check import CASES as WITNESS_CASES

MUTATION_ANCHORS = [(name, "odin/widgets/state.odin", case[1]) for name, case in WITNESS_CASES.items()]

MISSING = {
    "debug": "full debug-stage evidence has not been registered and validated",
    **({"speed": "full speed-stage evidence has not been registered and validated"}
       if check_modes.release() else {}),
    "lean": "complete independent proofs and axiom audit",
    "vectors": "keyed Lean vectors compared with compiled production Odin",
    "quint": "resource and state invariants and directed traces",
    "replay": "seeded Quint replay through production widgets",
    "deps": "complete dependency boundary and external API audit",
    "native": "Metal validation and independent painted pixel readback",
    "mutations": "exact hit-edge and stale-activation clean/mutated/restored comparisons",
    "benchmark": "warm allocation and GPU submission measurements",
}
REQUIRED = frozenset(("lean", "vectors", "quint", "replay", "debug",
                      *(("speed",) if check_modes.release() else ()),
                      "deps", "native", "mutations", "benchmark"))


def finish(evidence, stages, failures, missing, enabled=True):
    """Publish only complete, locally verifiable evidence from this run."""
    errors = list(failures)
    for name, reason in missing.items():
        print(f"FAIL: missing required stage {name}: {reason}", file=sys.stderr)
        errors.append(name)
    required = REQUIRED if enabled else REQUIRED - {"mutations"}
    if set(stages) != required:
        errors.append("required stage logs are incomplete")
    paths = [value for value in stages.values() if isinstance(value, str)]
    if len(set(paths)) != len(paths):
        errors.append("stage logs must be distinct")
    identities = set()
    for name, filename in stages.items():
        if not isinstance(filename, str) or not filename or "\x00" in filename:
            errors.append(f"invalid stage log for {name}: {filename!r}")
            continue
        relative = Path(filename)
        log = evidence / relative
        try:
            invalid = (relative.is_absolute() or len(relative.parts) != 1 or
                       relative.name != filename or log.is_symlink() or
                       not log.is_file() or log.stat().st_size == 0)
        except (OSError, ValueError) as error:
            errors.append(f"cannot inspect stage log for {name}: {filename!r}: {error}")
            continue
        if invalid:
            errors.append(f"invalid stage log for {name}: {filename}")
        else:
            try:
                info = log.stat()
                identity = (info.st_dev, info.st_ino)
                if identity in identities:
                    errors.append(f"stage log for {name} aliases another log: {filename}")
                identities.add(identity)
                contents = log.read_text(encoding="utf-8")
                header = f"cwd: {ROOT}\nlog: {log}\n"
                # Records must alternate: a matching count alone permits a
                # status before its command or two commands sharing a status.
                records = re.findall(r"^(?:command:|exit status:).*$", contents, re.MULTILINE)
                valid = contents.startswith(header) and bool(records) and len(records) % 2 == 0
                valid = valid and all(re.fullmatch(r"command: .*\S.*", records[i]) and
                                      records[i + 1] == "exit status: 0"
                                      for i in range(0, len(records), 2))
                # A final status must terminate the transcript. Trailing output
                # makes it impossible to establish that the log is complete.
                valid = valid and contents.endswith("\nexit status: 0\n")
                if not valid:
                    errors.append(f"stage log for {name} lacks successful command evidence: {filename}")
            except UnicodeError:
                errors.append(f"stage log for {name} is not UTF-8: {filename}")
            except OSError as error:
                errors.append(f"cannot read stage log for {name}: {filename!r}: {error}")
    if errors:
        for error in errors:
            print(f"FAIL: {error}", file=sys.stderr)
        print("FAIL: verification incomplete; no manifest written", file=sys.stderr)
        return 1
    manifest = {"complete": True, "failures": [], "skipped": [] if enabled else ["mutations"], "stages": stages,
                "release": check_modes.release()}
    # A failed write must not leave a partial file at the published name.
    # The evidence directory is private to this run and starts empty.
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=evidence,
                                         prefix=".manifest-", delete=False) as out:
            temporary = Path(out.name)
            json.dump(manifest, out, sort_keys=True, indent=2)
            out.write("\n")
        os.link(temporary, evidence / "manifest.json")
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    return 0


def run_stage(name, commands, evidence, env=None, timeout=300):
    log = evidence / (name + ".log")
    ok = True
    with log.open("x", encoding="utf-8") as out:
        out.write(f"cwd: {ROOT}\nlog: {log}\n")
        if not commands:
            out.write("no commands supplied; stage cannot pass\n")
            print(f"FAIL: {name}: no commands supplied (log: {log})", file=sys.stderr)
            return False
        for command in commands:
            out.write(f"command: {shlex.join(command)}\n")
            out.flush()
            try:
                result = subprocess.run(command, cwd=ROOT, stdout=out, stderr=subprocess.STDOUT,
                                        timeout=timeout, check=False, env=env)
                status = result.returncode
            except subprocess.TimeoutExpired:
                out.write(f"command timed out after {timeout} seconds\n")
                status = 124
            except OSError as error:
                out.write(f"command could not start: {error}\n")
                status = 127
            # A command may leave its last output line unterminated. Keep the
            # status on its own line so evidence remains unambiguous.
            out.write(f"\nexit status: {status}\n")
            out.flush()
            if status:
                print(f"FAIL: {name}: exit {status}: {shlex.join(command)} (log: {log})", file=sys.stderr)
            ok = ok and status == 0
    return ok


def valid_benchmark(report):
    """Require each measured workload exactly once with its full timing sample."""
    sizes = (0, 1, 16, 85, 86, 128)
    expected = [(str(n), str(s)) for s in (1, 2) for n in sizes]
    parts = re.split(r"^workload n=(\d+) scale=(\d+) pixels=", report, flags=re.M)
    if list(zip(parts[1::3], parts[2::3])) != expected or not re.search(r"^device .+", parts[0], re.M):
        return False
    for (n, scale), block in zip(expected, parts[3::3]):
        if re.findall(r"^verified n=(\d+) scale=(\d+)$", block, re.M) != [(n, scale)]:
            return False
        if not re.search(r"^observed .* checksum=[1-9]\d*$", block, re.M):
            return False
        changes = 0 if n == "0" else 100
        if f"warm calls=0 bytes=0 fill_uploads={changes} encoders=100 submits=100" not in block.splitlines():
            return False
        for phase, count in (("event", 10000), ("update", 20), ("encode", 100), ("completed_frame", 100)):
            samples = re.findall(rf"^raw_ns {phase} ([0-9 ]+)$", block, re.M)
            if len(samples) != 1 or len(samples[0].split()) != count:
                return False
            values = sorted(map(int, samples[0].split()))
            median, p95 = values[(count-1)//2], values[(count*95+99)//100-1]
            if f"{phase} samples={count} median_ns={median} p95_ns={p95}" not in block.splitlines():
                return False
    return True


def package_test_evidence(report):
    """Each package test must actually run at least one successful test."""
    blocks = re.split(r"^command: ", report, flags=re.M)[1:]
    tests = [(match.group(1), block) for block in blocks
             if (match := re.match(
                 r"mise exec -- odin test (odin/widgets(?:/paint|/example)?) ", block))]
    expected = {"odin/widgets", "odin/widgets/paint", "odin/widgets/example"}
    return len(tests) == 3 and {name for name, _ in tests} == expected and all(len(re.findall(
        r"^Finished [1-9][0-9]* tests? in .* (?:All tests were successful|The test was successful)\.$",
        block, re.M)) == 1 for _, block in tests)


def hook_test_evidence(report):
    """Require the hook suite's own result, including its hook-only test."""
    blocks = re.split(r"^command: ", report, flags=re.M)[1:]
    hooks = [block for block in blocks if block.startswith(
        "mise exec -- odin test odin/widgets/paint ") and
        "-define:WIDGETS_TEST_HOOKS=true" in block.splitlines()[0]]
    if len(hooks) != 1:
        return False
    counts = re.findall(r"^Finished ([0-9]+) tests in .* All tests were successful[.]$",
                        hooks[0], re.M)
    # Thirteen ordinary tests and two hook-only tests currently exist.
    return len(counts) == 1 and int(counts[0]) >= 15


def check_traces(path, stages, failures, missing):
    base = ["mise", "exec", "--"]
    spec = "odin/widgets/widgets.qnt"
    itf = path / "itf"
    commands = [
        base + [str(raven_home.raven()), "quint", "check", spec],
        base + ["quint", "test", spec, "--backend", "rust", "--match", "_run$"],
        base + ["python", "-B", "odin/widgets/tests/export_traces.py", str(itf)],
    ]
    ok = run_stage("quint", commands, path, timeout=1800)
    traces = sorted(str(p) for p in itf.glob("*.itf.json") if p.is_file() and not p.is_symlink())
    if not ok or len(traces) != 221 or "21 passing" not in (path / "quint.log").read_text():
        print("FAIL: incomplete widget scenarios or traces", file=sys.stderr)
        failures.append("quint")
        return
    stages["quint"] = "quint.log"
    del missing["quint"]
    binary = str(path / "widget-replay")
    runner = "odin/widgets/replay"
    commands = [
        base + [str(raven_home.raven()), "quint", "replay", *traces],
        base + ["odin", "build", runner, "-vet", "-o:" + check_modes.product(), "-out:" + binary],
        [binary, *traces],
        base + ["python", "-B", "odin/widgets/tests/replay_controls.py", str(path)],
    ]
    ok = run_stage("replay", commands, path, dict(os.environ, RAVEN_RUNNER=runner), timeout=900)
    lines = (path / "replay.log").read_text().splitlines()
    if (not ok or lines.count("Replayed 221 traces (widgets) leaks=0 bad_frees=0") != 2
            or lines.count("widgets traces=221 steps=8140 activations=116") != 2
            or "verified both widget replay controls" not in lines):
        print("FAIL: incomplete widget replay evidence", file=sys.stderr)
        failures.append("replay")
        return
    stages["replay"] = "replay.log"
    del missing["replay"]


def main():
    value = os.environ.get("RIELA_WIDGET_EVIDENCE")
    if not value:
        print("FAIL: RIELA_WIDGET_EVIDENCE is required", file=sys.stderr)
        return 1
    path = Path(value)
    if not path.is_absolute() or path.is_symlink() or not path.is_dir():
        print("FAIL: evidence must be an existing absolute directory", file=sys.stderr)
        return 1
    enabled = fault_controls.wanted("verify:widgets", MUTATION_ANCHORS)
    try:
        if any(path.iterdir()):
            print("FAIL: evidence directory must be empty", file=sys.stderr)
            return 1
        failures = []
        stages = {}
        missing = dict(MISSING)
        if not enabled:
            del missing["mutations"]
        # Run useful package checks even when later evidence is unavailable.
        # The example exercises Metal; require validation in every mode even
        # if the invoking coordinator did not set it.
        package_env = dict(os.environ, MTL_DEBUG_LAYER="1")
        for name, mode in check_modes.select(("debug", "-debug"), ("speed", "-o:speed")):
            common = ["mise", "exec", "--", "odin"]
            commands = [
                common + ["test", "odin/widgets", mode, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{path / (name + '-tests') }"],
                common + ["test", "odin/widgets/paint", mode, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{path / (name + '-paint-tests') }"],
                common + ["run", "odin/widgets/example", mode, "-collection:emaki=odin", "-vet", f"-out:{path / (name + '-example') }"],
                common + ["test", "odin/widgets/example", mode, "-collection:emaki=odin", "-vet", "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{path / (name + '-example-tests') }"],
            ]
            package_ok = run_stage(name, commands, path, package_env)
            if package_ok and not package_test_evidence((path / (name + '.log')).read_text()):
                print(f"FAIL: {name}: missing successful nonempty package test results (log: {path / (name + '.log')})", file=sys.stderr)
                package_ok = False
            if package_ok:
                stages[name] = name + ".log"
                del missing[name]
            else:
                failures.append(name)
        modules = path / "lean-olean"
        modules.mkdir()
        lean_env = dict(os.environ, RAVEN_LEAN_SRC="odin/widgets/proofs",
                        RAVEN_LEAN_OLEAN=str(modules), LEAN_PATH=str(modules))
        base = ["mise", "exec", "--"]
        lean_commands = [
            base + [str(raven_home.raven()), "lean", op, "odin/widgets/proofs/Verified.lean"]
            for op in ("prove", "audit", "olean")
        ]
        lean_commands.append(base + ["python", "-B", "odin/widgets/tests/vectors/audit.py"])
        lean_ok = run_stage("lean", lean_commands, path, lean_env, timeout=900)
        if lean_ok and (not (modules / "Verified.olean").is_file() or
                        (modules / "Verified.olean").stat().st_size == 0):
            print(f"FAIL: lean: missing or empty output {modules / 'Verified.olean'}", file=sys.stderr)
            lean_ok = False
        if lean_ok:
            stages["lean"] = "lean.log"
            del missing["lean"]
        else:
            failures.append("lean")
        vectors = [base + ["python", "-B", "odin/widgets/tests/vectors/check.py", str(path)]]
        vectors_ok = run_stage("vectors", vectors, path, lean_env, timeout=900)
        if vectors_ok:
            absent = [name for name in ("oracle.txt", "inputs.txt",
                                        *(mode + ".txt" for mode in check_modes.modes()))
                      if not (path / name).is_file() or (path / name).stat().st_size == 0]
            if absent:
                print("FAIL: vectors: missing or empty outputs " + ", ".join(absent), file=sys.stderr)
                vectors_ok = False
            if "lean" not in stages:
                print("FAIL: vectors: Lean stage did not pass", file=sys.stderr)
                vectors_ok = False
        if vectors_ok:
            stages["vectors"] = "vectors.log"
            del missing["vectors"]
        else:
            failures.append("vectors")
        # Check the headless entry's compiler source closure, including any
        # forbidden optional package that exists in this checkout. The helper
        # requires every rule path to exist; absent packages cannot be imported.
        forbidden = ["odin/widgets/paint", "odin/widgets/example", "odin/widgets/replay",
                     "odin/widgets/tests", "odin/decor", "odin/document",
                     *["vendor/gekko/" + p for p in ("shapes", "atlas", "text", "gpu",
                       "metal", "window", "scene_paint", "gputest")], "vendor/raven"]
        closure = ["mise", "exec", "--", "python", "-B",
                   ".agents/skills/odin-package-design/scripts/deps.py", "odin/widgets",
                   "--forbid-tests-under", "odin", "--forbid-tests-under", "vendor/gekko",
                   "--require", "odin/widgets", "--require", "vendor/gekko/ui"]
        for directory in forbidden:
            if (ROOT / directory).is_dir():
                closure.extend(["--forbid", directory])
        # Keep the headless check independent of the full compiler and linker
        # probes so one failure cannot prevent collecting the other diagnostics.
        checks = [
            closure,
            base + ["python", "-B", "tests/gpu_boundary.py"],
            base + ["python", "-B", "odin/widgets/test_directives.py"],
            base + ["python", "-B", "odin/widgets/test_imports.py"],
            base + ["python", "-B", "-m", "unittest", "odin/widgets/check_test.py"],
            base + ["python", "-B", "odin/widgets/tests/dependencies.py", str(path)],
            base + ["odin", "test", "odin/widgets/paint", "-vet", "-define:WIDGETS_TEST_HOOKS=true",
                    "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                    f"-out:{path / 'acquisition-faults'}"],
        ]
        deps_ok = run_stage("deps", checks, path, package_env, timeout=1500)
        log = (path / "deps.log").read_text()
        if (deps_ok and "verified widget dependencies, private probes and linked clients" in log.splitlines()
                and hook_test_evidence(log)):
            stages["deps"] = "deps.log"
            del missing["deps"]
        else:
            print("FAIL: deps: dependency evidence or hook-enabled paint suite incomplete", file=sys.stderr)
            failures.append("deps")
        native_commands = [base + ["odin", "test", "odin/widgets/example", "-debug",
                           "-collection:emaki=odin", "-vet", "-define:ODIN_TEST_INLINE=true",
                           "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                           f"-out:{path / 'native-diagnostics'}"]]
        native_ok = run_stage("native", native_commands, path, package_env, timeout=900)
        native_log = (path / "native.log").read_text()
        marker = "widget reference: 1x 2x BGRA, glyphs, gestures, cuts and four negative controls"
        if (native_ok and marker in native_log.splitlines()
                and "Metal API Validation Enabled" in native_log
                and "All tests were successful." in native_log
                and not re.search(r"(?i)\b(?:skipped|fatal|error|warning)\b", native_log)):
            stages["native"] = "native.log"
            del missing["native"]
        else:
            print("FAIL: native reference validation incomplete", file=sys.stderr)
            failures.append("native")
        if enabled:
            controls = [base + ["python", "-B", "odin/widgets/tests/witness/check.py", str(path)]]
            mutations_ok = run_stage("mutations", controls, path, timeout=1200)
            if mutations_ok and "verified edge and staleRelease deltas" not in (
                    path / "mutations.log").read_text().splitlines():
                print("FAIL: mutations: missing verified edge and staleRelease deltas", file=sys.stderr)
                mutations_ok = False
            if mutations_ok:
                stages["mutations"] = "mutations.log"
                del missing["mutations"]
            else:
                failures.append("mutations")
        bench_commands = [base + ["odin", "version"], base + ["sw_vers"],
                          base + ["odin", "run", "odin/widgets/tests/benchmark", "-vet",
                                  "-o:" + check_modes.product(), "-collection:emaki=odin",
                                  f"-out:{path / 'benchmark'}"]]
        bench_ok = run_stage("benchmark", bench_commands, path, package_env, timeout=900)
        report = (path / "benchmark.log").read_text()
        if bench_ok and not valid_benchmark(report):
            print(f"FAIL: benchmark: invalid or incomplete measurements (log: {path / 'benchmark.log'})", file=sys.stderr)
            bench_ok = False
        if bench_ok:
            stages["benchmark"] = "benchmark.log"
            del missing["benchmark"]
        else:
            failures.append("benchmark")
        check_traces(path, stages, failures, missing)
        if failures:
            print("FAIL: stages failed: " + ", ".join(failures), file=sys.stderr)
        # Partial logs are deliberately not registered as completed stages.
        # Register each required stage only when its entire contract is checked.
        return finish(path, stages, failures, missing, enabled)
    except OSError as error:
        print(f"FAIL: cannot access evidence directory or log: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
