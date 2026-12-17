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

ROOT = Path(__file__).resolve().parents[2]
MISSING = {
    "debug": "full debug-stage evidence has not been registered and validated",
    "speed": "full speed-stage evidence has not been registered and validated",
    "lean": "complete independent proofs and axiom audit",
    "vectors": "keyed Lean vectors compared with compiled production Odin",
    "quint": "resource and state invariants and directed traces",
    "replay": "seeded Quint replay through production widgets",
    "deps": "complete dependency boundary and external API audit",
    "native": "Metal validation and independent painted pixel readback",
    "mutations": "exact hit-edge and stale-activation clean/mutated/restored comparisons",
    "benchmark": "warm allocation and GPU submission measurements",
}
REQUIRED = frozenset(("lean", "vectors", "quint", "replay", "debug", "speed",
                      "deps", "native", "mutations", "benchmark"))


def finish(evidence, stages, failures, missing):
    """Publish only complete, locally verifiable evidence from this run."""
    errors = list(failures)
    for name, reason in missing.items():
        print(f"FAIL: missing required stage {name}: {reason}", file=sys.stderr)
        errors.append(name)
    if set(stages) != REQUIRED:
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
    manifest = {"complete": True, "failures": [], "skipped": [], "stages": stages}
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


def main():
    value = os.environ.get("RIELA_WIDGET_EVIDENCE")
    if not value:
        print("FAIL: RIELA_WIDGET_EVIDENCE is required", file=sys.stderr)
        return 1
    path = Path(value)
    if not path.is_absolute() or path.is_symlink() or not path.is_dir():
        print("FAIL: evidence must be an existing absolute directory", file=sys.stderr)
        return 1
    try:
        if any(path.iterdir()):
            print("FAIL: evidence directory must be empty", file=sys.stderr)
            return 1
        failures = []
        stages = {}
        missing = dict(MISSING)
        # Run useful package checks even when later evidence is unavailable.
        # The example exercises Metal; require validation in both modes even
        # if the invoking coordinator did not set it.
        package_env = dict(os.environ, MTL_DEBUG_LAYER="1")
        for name, mode in (("debug", "-debug"), ("speed", "-o:speed")):
            common = ["mise", "exec", "--", "odin"]
            commands = [
                common + ["test", "odin/widgets", mode, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{path / (name + '-tests') }"],
                common + ["test", "odin/widgets/paint", mode, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{path / (name + '-paint-tests') }"],
                common + ["run", "odin/widgets/example", mode, "-collection:emaki=odin", "-vet", f"-out:{path / (name + '-example') }"],
                common + ["test", "odin/widgets/example", mode, "-collection:emaki=odin", "-vet", "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{path / (name + '-example-tests') }"],
            ]
            if run_stage(name, commands, path, package_env):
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
            base + [".raven/raven", "lean", op, "odin/widgets/proofs/Verified.lean"]
            for op in ("prove", "audit", "olean")
        ]
        lean_commands.append(base + ["python", "-B", "odin/widgets/vectors/audit.py"])
        lean_ok = run_stage("lean", lean_commands, path, lean_env, timeout=900)
        if lean_ok and not (modules / "Verified.olean").is_file():
            print(f"FAIL: lean: missing output {modules / 'Verified.olean'}", file=sys.stderr)
            lean_ok = False
        if lean_ok:
            stages["lean"] = "lean.log"
            del missing["lean"]
        else:
            failures.append("lean")
        vectors = [base + ["python", "-B", "odin/widgets/vectors/check.py", str(path)]]
        vectors_ok = run_stage("vectors", vectors, path, lean_env, timeout=900)
        if vectors_ok:
            absent = [name for name in ("oracle.txt", "inputs.txt", "none.txt", "speed.txt")
                      if not (path / name).is_file()]
            if absent:
                print("FAIL: vectors: missing outputs " + ", ".join(absent), file=sys.stderr)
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
        # This scan is only one part of the dependency and public API audit.
        # Keep it runnable even though the remaining dependency probes are absent.
        if not run_stage("deps-partial", [closure, ["mise", "exec", "--", "python", "-B",
                                          "tests/gpu_boundary.py"],
                                         ["mise", "exec", "--", "python", "-B",
                                          "odin/widgets/test_directives.py"],
                                         ["mise", "exec", "--", "python", "-B",
                                          "odin/widgets/test_imports.py"],
                                         ["mise", "exec", "--", "python", "-B", "-m", "unittest",
                                          "odin/widgets/check_test.py"]], path):
            failures.append("deps-partial")
        controls = [base + ["python", "-B", "odin/widgets/witness/check.py", str(path)]]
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
        if failures:
            print("FAIL: stages failed: " + ", ".join(failures), file=sys.stderr)
        # Partial logs are deliberately not registered as completed stages.
        # Register each required stage only when its entire contract is checked.
        return finish(path, stages, failures, missing)
    except OSError as error:
        print(f"FAIL: cannot access evidence directory or log: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
