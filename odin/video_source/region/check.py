#!/usr/bin/env python3
"""Run and validate the video region verification suite.

Only the verification node invokes this entry point. A manifest is evidence of
all stages, not a checklist of files that happen to exist.
"""
import hashlib
from itertools import product
from collections import Counter
import json
import os
import re
import stat
import subprocess
import time
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import formal_part
import raven_home

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
import raven_home
import check_jobs  # noqa: E402
import fault_controls
import check_modes  # noqa: E402
import quint_evaluator  # noqa: E402

def raven_output():
    return raven_home.output_dir(ROOT)

REQUIRED = (
    "lean", "vectors", "quint", "replay", "debug", *(("speed",) if check_modes.release() else ()), "deps",
    "native", "mutations", *(("benchmark",) if check_modes.release() else ()),
)
BUILD_NAMES = check_modes.select("debug", "speed")


def audit_mutation_verdict(output, returncode, *, trace, step, field, expected, actual):
    """Accept only the predeclared first replay mismatch, with no extra output.

    This checks a comparator transcript, not the build, pristine control,
    mutation anchor, restoration, or provenance of the trace. The future
    mutation runner must establish those independently.
    """
    if type(returncode) is not int or returncode != 1:
        raise ValueError("mutation comparator did not exit 1")
    if (not re.fullmatch(r"[A-Za-z0-9_-]+", trace) or
            type(step) is not int or step < 0 or
            not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", field) or
            type(expected) not in (bool, int) or type(actual) is not type(expected) or
            expected == actual or
            (type(expected) is int and (expected < 0 or actual < 0))):
        raise ValueError("invalid predicted discrepancy")
    def render(value):
        return str(value).lower() if type(value) is bool else str(value)

    predicted = (f"trace={trace} step={step} field={field} "
                 f"expected={render(expected)} actual={render(actual)}\n")
    if output != predicted:
        raise ValueError("mutation discrepancy differs from prediction")


def audit_quint_output(output, returncode, directed=None):
    """Reject incomplete or ambiguous Quint verdicts, including exit failures.

    This audits only the verdict text; callers must separately check trace
    counts, coverage, tool identity, and the complete process transcript.
    """
    if type(returncode) is not int or returncode != 0:
        raise ValueError("Quint process did not exit successfully")
    lines = [line.strip() for line in output.splitlines()]
    # A successful line must not conceal an additional failure or diagnostic.
    if any(re.search(r"\b(?:error|fail(?:ed|ure|ing)?|unknown|timeout|fatal|panic|exception|aborted)\b", line, re.I)
           for line in lines):
        raise ValueError("Quint output contains a failure diagnostic")
    tests = [line for line in lines if re.match(r"(?:ok|fail)(?:\s|$)", line, re.I)]
    summaries = [line for line in lines if re.match(r"\d+\s+(?:passing|failing)\b", line)]
    invariants = [line for line in lines if line.startswith("Checked invariants")]
    verdicts = [line for line in lines if re.match(r"\[(?:ok|error|fail)\b", line, re.I)]
    if directed is not None:
        if (not re.fullmatch(r"[A-Za-z_][A-Za-z_0-9]*", directed) or
                tests != [f"ok {directed} passed 1 test(s)"] or
                len(summaries) != 1 or
                not re.fullmatch(r"1 passing \(\d+ms\)", summaries[0]) or
                invariants or verdicts):
            raise ValueError("invalid directed Quint verdict")
    elif (tests or summaries or invariants != ["Checked invariants: safe"] or
          len(verdicts) != 1 or not re.fullmatch(
              r"\[ok\] No violation found \(\d+ms at \d+ traces/second\)\.", verdicts[0])):
        raise ValueError("invalid Quint invariant verdict")


def audit_shared_commands(stdout, stderr, status, enabled=True):
    """Require the complete audited command corpus and both negative controls."""
    detail = "owner reuse and lost sibling controls" if enabled else "lost sibling control"
    expected = f"PASS 9 directed and 200 random command traces, builds={','.join(check_modes.modes())}, {detail}\n"
    if not enabled:
        notice = (f"verify:video-region: 1 fault controls left out; run them with "
                  f"{check_modes.CONTROLS_ENV}=1 mise run verify:video-region\n")
        expected = notice + expected
    if type(status) is not int or status != 0 or stdout != expected or stderr:
        raise ValueError("invalid shared-command audit verdict")


def evidence_directory(value):
    if not value:
        raise ValueError("RIELA_VIDEO_EVIDENCE must be an existing empty absolute directory under the Raven output directory")
    path = Path(value)
    message = "RIELA_VIDEO_EVIDENCE must be an existing empty absolute directory under the Raven output directory without symlinks"
    if not path.is_absolute() or not path.is_dir():
        raise ValueError(message)
    # Check every component before resolving: even an in-tree symlink can
    # redirect a supposedly fresh run to existing evidence.
    if any(part.is_symlink() for part in (path, *path.parents)):
        raise ValueError(message)
    try:
        relative = path.relative_to(raven_output())
    except ValueError as exc:
        raise ValueError(message) from exc
    if not relative.parts or ".." in relative.parts or any(path.iterdir()):
        raise ValueError(message)
    return path


def validate_manifest(evidence, started_ns, *, candidate="manifest.json", enabled=True):
    """Validate a fresh completed manifest and its distinct regular stage logs.

    This does not establish that stage contents are truthful or sufficient; a
    caller must independently validate each stage before publishing evidence.
    """
    def unique_object(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(f"duplicate JSON key: {key}")
            result[key] = value
        return result

    manifest = evidence / candidate
    if manifest.is_symlink() or not manifest.is_file():
        raise ValueError("manifest must be a regular file")
    if manifest.stat().st_nlink != 1:
        raise ValueError("manifest must not have hard links")
    if manifest.stat().st_mtime_ns < started_ns:
        raise ValueError("stale manifest")
    try:
        with manifest.open(encoding="utf-8") as stream:
            data = json.load(stream, object_pairs_hook=unique_object)
    except UnicodeDecodeError as exc:
        raise ValueError("manifest must be UTF-8 JSON") from exc
    if not isinstance(data, dict) or set(data) != {"complete", "failures", "skipped", "stages"}:
        raise ValueError("invalid manifest fields")
    if data["complete"] is not True or data["failures"] != [] or data["skipped"] != ([] if enabled else ["mutations"]):
        raise ValueError("manifest is incomplete")
    stages = data["stages"]
    required = set(REQUIRED) if enabled else set(REQUIRED) - {"mutations"} | {"input_refusal"}
    if not isinstance(stages, dict) or set(stages) != required:
        raise ValueError("invalid stage inventory")
    manifest_info = manifest.stat()
    # The manifest is metadata, never a stage's independent output.  Compare
    # inode identities as well as names to reject hard links to the manifest.
    inodes = {(manifest_info.st_dev, manifest_info.st_ino)}
    for name in required:
        value = stages[name]
        if not isinstance(value, str) or not value:
            raise ValueError(f"invalid log path for {name}")
        path = Path(value)
        if (path.is_absolute() or "\x00" in value or
                any(part in ("", "..", ".") for part in value.split("/"))):
            raise ValueError(f"invalid log path for {name}")
        current = evidence
        for part in path.parts:
            current = current / part
            if current.is_symlink():
                raise ValueError(f"symlink in log path for {name}")
        try:
            info = current.stat()
        except OSError as exc:
            raise ValueError(f"missing log for {name}") from exc
        if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or
                info.st_size == 0 or info.st_mtime_ns < started_ns):
            raise ValueError(f"invalid or stale log for {name}")
        if info.st_mtime_ns > manifest_info.st_mtime_ns:
            raise ValueError(f"log modified after manifest for {name}")
        identity = (info.st_dev, info.st_ino)
        if identity in inodes:
            raise ValueError(f"reused log for {name}")
        inodes.add(identity)
    return data


def run_stage(evidence, stage, commands, env=None, cwd=ROOT, results=None):
    """Run bounded foreground checks, retaining their complete transcripts."""
    log = evidence / (stage + ".log")
    env = os.environ.copy() if env is None else env
    with log.open("x", encoding="utf-8") as stream:
        for command in commands:
            started = time.monotonic()
            stream.write(json.dumps({"argv": command, "cwd": str(cwd), "timeout": check_jobs.TIMEOUT,
                                     "environment": {k: env.get(k) for k in
                                                     ("PATH", "HOME", "TMPDIR", "TMP", "TEMP", "MISE_OFFLINE",
                                                      "MTL_DEBUG_LAYER", "QUINT_HOME", "RIELA_VIDEO_EVIDENCE", "RAVEN_TOOL_LEAN", "LEAN_PATH")}}) + "\n")
            stream.flush()
            try:
                process = subprocess.run(command, cwd=cwd, env=env, capture_output=True, text=True,
                                         timeout=check_jobs.TIMEOUT)
            except subprocess.TimeoutExpired as exc:
                stream.write(f"stdout={exc.stdout!r}\nstderr={exc.stderr!r}\nexit=timeout duration={time.monotonic()-started:.3f}\n")
                raise ValueError(f"{stage} timed out; log={log}") from exc
            except OSError as exc:
                stream.write(f"launch error={exc!r}\nexit=launch-failed duration={time.monotonic()-started:.3f}\n")
                raise ValueError(f"{stage} could not start; log={log}") from exc
            if results is not None:
                results.append((process.stdout, process.stderr, process.returncode))
            stream.write(f"stdout:\n{process.stdout}\nstderr:\n{process.stderr}\nexit={process.returncode} duration={time.monotonic()-started:.3f}\n")
            stream.flush()
            if process.returncode:
                raise ValueError(f"{stage} exited {process.returncode}; log={log}")
    return log.name


def require_region_tests():
    """Require the named region regressions, independently of the test count."""
    path = ROOT / "odin/video_source/decisions/region_test.odin"
    source = path.read_text(encoding="utf-8")
    required = (
        "region_effect_contract", "region_skip_cleanup_ownership",
        "region_poll_lifecycle_contract", "region_skip_preserves_bound_sibling",
        "region_skip_reuse_rejects_old_receipt",
    )
    for name in required:
        pattern = rf"(?m)^@\(test\)\s*\n{name}\s*::\s*proc\s*\("
        if len(re.findall(pattern, source)) != 1:
            raise ValueError(f"missing or duplicate region test: {name}")


def lean_environment():
    """Select the pinned Lean binary, bypassing an unconfigured elan shim."""
    prefix = subprocess.check_output(["mise", "where", "github:leanprover/lean4"],
                                     cwd=ROOT, text=True, timeout=check_jobs.TIMEOUT).strip()
    lean = Path(prefix) / "bin/lean"
    if not lean.is_absolute() or not lean.is_file():
        raise ValueError("missing pinned Lean binary")
    return dict(os.environ, RAVEN_TOOL_LEAN=str(lean),
                PATH=str(lean.parent) + os.pathsep + os.environ.get("PATH", ""))


def lean_stage(evidence):
    """Compile and independently audit the fixed region theorem inventory."""
    proof = ROOT / "odin/video_source/region/Verified.lean"
    required = {
        "region_spec", "bind_iff", "cleanup_iff", "skip_safe",
        "cleanup_result", "occupancy_bound", "prefix_update", "slot_frame", "retire_frame", "receipt_safe", "submit_safe",
        "terminal_safe", "shared_safe", "skip_not_eligible",
    }
    source = proof.read_text(encoding="utf-8")
    declarations = re.findall(r"(?m)^theorem\s+(\w+)", source)
    audits = re.findall(r"(?m)^#print axioms\s+(\w+)\s*$", source)
    if (len(declarations) != len(required) or set(declarations) != required or
            len(audits) != len(required) or set(audits) != required or
            re.search(r"\b(?:sorry|admit|axiom|native_decide|unsafe)\b",
                      re.sub(r"(?m)^#print axioms.*$", "", source))):
        raise ValueError("incomplete or unsafe Lean theorem inventory")
    formal_part.proved(proof)
    name = run_stage(evidence, "lean", [
        ["lean", "--version"],
        [str(raven_home.raven()), "lean", "prove", str(proof)],
        ["lean", "-DwarningAsError=true", "-o", str(evidence / "Verified.olean"), str(proof)],
    ], env=lean_environment())
    output = (evidence / name).read_text(encoding="utf-8")
    if "version 4.36.0," not in output or "axiom audit ok:" not in output:
        raise ValueError("Lean version or Raven axiom audit missing")
    found = re.findall(
        r"(?m)^'Emaki\.VideoSource\.Region\.(\w+)' "
        r"(?:does not depend on any axioms|depends on axioms: \[([^]]+)\])$", output)
    # Both Raven and direct Lean must each report the complete inventory.
    counts = {item: 0 for item in required}
    for theorem, axioms in found:
        if theorem not in counts or (axioms and
                set(axioms.split(", ")) - {"propext", "Classical.choice", "Quot.sound"}):
            raise ValueError("unexpected Lean axiom audit")
        counts[theorem] += 1
    if any(count != 2 for count in counts.values()):
        raise ValueError("incomplete or duplicate Lean axiom audit")
    return name


def package_stages(evidence):
    require_region_tests()
    # These controls exercise the evidence gate itself. They do not satisfy any
    # feature stage and cannot authorize publication of a manifest.
    run_stage(evidence, "controls", [
        [sys.executable, "-B", "odin/video_source/region/check_test.py"],
        [sys.executable, "-B", "odin/video_source/region/closures_test.py"],
        [sys.executable, "-B", "odin/video_source/region/benchmark/run_test.py"],
        [sys.executable, "-B", "odin/video_source/region/commands/audit_test.py"],
        [sys.executable, "-B", "odin/video_source/region/tests/run_test.py"],
    ])
    from tests import run as protocol

    stages = {}
    tree = evidence / "private-bridge-tree"
    bridge = protocol.prepare(tree)
    decisions = ROOT / "odin/video_source/decisions"
    packages = (decisions, bridge)
    names = [protocol.expected_names(p) for p in packages]
    for stage, mode in check_modes.select(("debug", "none"), ("speed", "speed")):
        targets = [evidence / ("decisions-" + stage), tree / ("private-" + mode)]
        commands = [protocol.test_command(p, t, mode) for p, t in zip(packages, targets, strict=True)]
        results = []
        stages[stage] = run_stage(evidence, stage, commands, results=results,
                                  env=dict(os.environ, MTL_DEBUG_LAYER="1"))
        if len(results) != 2:
            raise ValueError(f"incomplete package checks for {stage}")
        protocol.audit_protocol(*results[0], names[0])
        protocol.audit_protocol(*results[1], names[1], targets[1].name)
        protocol.verify_copy(tree)
    stages["deps"] = run_stage(evidence, "deps", [
        [sys.executable, "-B", "odin/video_source/deps.py"],
        [sys.executable, "-B", "odin/video_source/verify_deps.py"],
        [sys.executable, "-B", "odin/video_source/region/closures.py", str(evidence / "region-closures")],
        [sys.executable, "-B", "tests/gpu_boundary.py"],
        [sys.executable, "-B", "tests/gekko_boundary.py"],
    ])
    return stages


def compare_region_vectors(outputs):
    """Compare independent producers with an exact, complete input inventory."""
    if len(outputs) != 1 + len(check_modes.modes()):
        raise ValueError("expected Lean and one vector output per build mode")
    expected_keys = {f"region {p} {ok} {encoded}" for p in range(3)
                     for ok in range(2) for encoded in range(2)}
    expected_keys |= {f"cancel {p} {success}" for p in range(3) for success in range(2)}
    expected_keys |= {f"poll {p} {result} {fresh}" for p in range(3)
                      for result in range(4) for fresh in range(2)}
    expected_keys |= {f"preflight {handles} {capacity} {used}"
                      for handles in range(2) for capacity in range(1, 17)
                      for used in range(capacity + 2)}
    expected_keys |= {f"composed {status} {encoded} {success}"
                      for status in range(9) for encoded in range(2) for success in range(2)}
    expected_keys |= {f"receipt {mask} {phase} {op}" for mask in range(1024)
                      for phase in range(3) for op in range(3)}
    expected_keys |= {f"receipt_edge {scenario} {phase} {op}" for scenario in range(6)
                      for phase in range(3) for op in range(3)}
    counts = Counter(key.split()[0] for key in expected_keys)
    if counts != dict(region=12, cancel=6, poll=24, preflight=336, composed=36,
                      receipt=9216, receipt_edge=54):
        raise ValueError("unexpected region vector inventory")
    tables = []
    for output in outputs:
        if not output.isascii() or not output.endswith("\n") or "\r" in output:
            raise ValueError("invalid vector framing")
        table = {}
        for row in output[:-1].split("\n"):
            match = re.fullmatch(r"((?:region [0-2] [01] [01]|cancel [0-2] [01]|poll [0-2] [0-3] [01])) \| ([0-2] [01] [01])", row)
            if not match:
                match = re.fullmatch(r"(preflight [01] (?:[1-9]|1[0-6]) (?:0|[1-9]|1[0-7])) \| ([0-2])", row)
            if not match:
                match = re.fullmatch(r"(composed [0-8] [01] [01]) \| ([0-8] [0-2] [01] [01] [01] [01] [01] [01])", row)
            if not match:
                match = re.fullmatch(r"(receipt (?:0|[1-9][0-9]{0,3}) [0-2] [0-2]) \| ([0-4])", row)
            if not match:
                match = re.fullmatch(r"(receipt_edge [0-5] [0-2] [0-2]) \| ([0-4])", row)
            if not match or match[1] in table:
                raise ValueError("malformed or duplicate region vector")
            table[match[1]] = match[2]
        if table.keys() != expected_keys:
            raise ValueError("missing or extra region vectors")
        tables.append(table)
    for index, table in enumerate(tables[1:], 1):
        for key in sorted(expected_keys):
            if tables[0][key] != table[key]:
                raise ValueError(f"region vector mismatch: producer={index} key={key} "
                                 f"expected={tables[0][key]} actual={table[key]}")


    canonical = "".join(key + "\n" for key in sorted(expected_keys)).encode("ascii")
    return dict(counts=dict(counts), inputs_sha256=hashlib.sha256(canonical).hexdigest(),
                composed="primary phase bound cancel retired receipt outstanding_delta command_delta")


def region_vector_control(evidence):
    """Compare production decisions and cleanup accounting against Lean in every selected mode.
    """
    proof = ROOT / "odin/video_source/region/Verified.lean"
    oracle = ROOT / "odin/video_source/region/Oracle.lean"
    binaries = [evidence / ("region-vectors-" + name) for name in BUILD_NAMES]
    commands = [
        ["lean", "-DwarningAsError=true", "-o", str(evidence / "Verified.olean"), str(proof)],
        ["env", "LEAN_PATH=" + str(evidence), "lean", "--run", str(oracle)],
    ]
    for binary, mode in zip(binaries, check_modes.modes()):
        commands.extend([
            ["odin", "build", "odin/video_source/region/vectors", "-o:" + mode,
             "-vet", "-strict-style", "-warnings-as-errors", "-out:" + str(binary)],
            [str(binary)],
        ])
    results = []
    name = run_stage(evidence, "region-vector-control", commands, env=lean_environment(), results=results)
    if len(results) != len(commands):
        raise ValueError("incomplete region vector results")
    producers = range(1, len(commands), 2)
    if any(results[index][1] for index in producers):
        raise ValueError("unexpected vector producer diagnostics")
    inventory = compare_region_vectors([results[index][0] for index in producers])
    with (evidence / name).open("a", encoding="utf-8") as log:
        print(json.dumps(inventory, sort_keys=True), file=log)
    return name


def region_model_control(evidence, env=None):
    """Typecheck and execute the initial region ownership scenarios.

    This is supplemental until trace inventory, replay and the full model
    inputs are implemented; it cannot authorize the Quint stage or manifest.
    """
    model = str(ROOT / "odin/video_source/region/region.qnt")
    names = ("skipRetryTest", "sharedSkipTest")
    declarations = re.findall(r"(?m)^\s*run\s+(\w+)\s*=", Path(model).read_text())
    if sorted(declarations) != sorted(names):
        raise ValueError("region model directed inventory drift")
    results = []
    name = run_stage(evidence, "region-model-control", [
        ["quint", "--version"],
        ["quint", "typecheck", model],
        *[["quint", "test", model, "--backend=rust", "--match=^" + test + "$",
           "--seed=69374795", "--max-samples=1"] for test in names],
    ], env=env, cwd=raven_output(), results=results)
    if len(results) != 2 + len(names) or results[0][0].strip() != "0.35.0":
        raise ValueError("incomplete region model transcript or wrong Quint version")
    for test, (stdout, stderr, status) in zip(names, results[2:]):
        audit_quint_output(stdout + "\n" + stderr, status, test)
    return name


def audit_trace_envelope(trace, steps, path):
    """Check the supplemental trace shape before inspecting its actions."""
    if not isinstance(trace, dict) or not isinstance(trace.get("#meta"), dict):
        raise ValueError(f"malformed trace envelope: {path}")
    states = trace.get("states")
    if (trace["#meta"].get("status") != "ok" or not isinstance(states, list) or
            any(not isinstance(state, dict) for state in states) or
            len(states) != steps + 1 or states[0].get("op") != "init" or
            any(not isinstance(state.get("op"), str) or
                state["op"] not in {"draw", "cancel", "finish", "pending", "seek"}
                for state in states[1:])):
        raise ValueError(f"malformed or incomplete trace: {path}")
    return [state["op"] for state in states]


def audit_directed_inputs(trace, name):
    """Check the actual inputs of each directed regression, not just its labels."""
    cases = {
        "skipRetryTest": [("init", 0, 0, 0, 0), ("draw", 0, 1, 0, 0),
                          ("cancel", 0, 0, 0, 0), ("cancel", 0, 0, 0, 1),
                          ("draw", 0, 1, 1, 0), ("finish", 0, 1, 0, 0)],
        "sharedSkipTest": [("init", 0, 0, 0, 0), ("draw", 0, 1, 1, 0),
                           ("draw", 1, 1, 0, 1), ("pending", 0, 0, 0, 0), ("seek", 0, 0, 0, 0),
                           ("finish", 0, 1, 0, 0)],
    }
    if name not in cases or not isinstance(trace, dict) or not isinstance(trace.get("states"), list):
        raise ValueError("invalid directed trace")
    states = trace["states"]
    if len(states) != len(cases[name]):
        raise ValueError("wrong directed trace length")
    for row, (op, index, ok, encoded, cleanup) in zip(states, cases[name]):
        if (not isinstance(row, dict) or row.get("op") != op or
                row.get("index") != {"#bigint": str(index)} or
                any(type(row.get(key)) is not bool or row[key] != bool(value)
                    for key, value in (("ok", ok), ("encoded", encoded), ("cleanup", cleanup)))):
            raise ValueError(f"wrong directed trace inputs: {name}")


def region_trace_control(evidence, env=None):
    """Generate bounded directed and seeded traces for the ownership model.

    These are replay inputs, not proof that the production adapter agrees with
    the model. The full Quint stage additionally needs the approved lifecycle
    coverage and executable replay.
    """
    work = evidence / "region-traces"
    work.mkdir()
    model = str(ROOT / "odin/video_source/region/region.qnt")
    directed = {"skipRetryTest": 5, "sharedSkipTest": 5}
    commands = []
    for name in directed:
        commands.append(["quint", "test", model, "--backend=rust", "--match=^" + name + "$",
                         "--seed=69374795", "--max-samples=1", "--out-itf=" + name + ".{seq}.itf.json"])
    for seed in (69374795, 69374796):
        commands.append(["quint", "run", model, "--backend=rust", "--init=init", "--step=step",
                         "--invariant=safe", "--seed=" + str(seed), "--max-samples=100",
                         "--n-traces=100", "--max-steps=40",
                         "--out-itf=random-" + str(seed) + ".{seq}.itf.json"])
    results = []
    name = run_stage(evidence, "region-trace-control", commands, env=env, cwd=work, results=results)
    if len(results) != len(commands):
        raise ValueError("incomplete trace generation transcript")
    for index, test in enumerate(directed):
        stdout, stderr, status = results[index]
        audit_quint_output(stdout + "\n" + stderr, status, test)
    for stdout, stderr, status in results[len(directed):]:
        audit_quint_output(stdout + "\n" + stderr, status)

    files = []
    observed = set()
    expected_directed = {
        "skipRetryTest": ["init", "draw", "cancel", "cancel", "draw", "finish"],
        "sharedSkipTest": ["init", "draw", "draw", "pending", "seek", "finish"],
    }
    for prefix, count, steps in [*((key, 1, value) for key, value in directed.items()),
                                  ("random-69374795", 100, 40), ("random-69374796", 100, 40)]:
        # Both quint test and quint run expand {seq} from zero on the Rust backend.
        paths = [work / f"{prefix}.{i}.itf.json" for i in range(count)]
        actual = set(work.glob(prefix + ".*.itf.json"))
        if len(actual) != count:
            raise ValueError(f"wrong trace count for {prefix}")
        if actual != set(paths):
            raise ValueError(f"wrong trace indices for {prefix}")
        for path in paths:
            def unique(pairs):
                result = {}
                for key, value in pairs:
                    if key in result:
                        raise ValueError(f"duplicate trace key: {key}")
                    result[key] = value
                return result
            if path.is_symlink() or not path.is_file():
                raise ValueError(f"invalid trace file: {path}")
            trace = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique,
                               parse_constant=lambda value: (_ for _ in ()).throw(ValueError(value)))
            ops = audit_trace_envelope(trace, steps, path)
            if prefix in expected_directed and ops != expected_directed[prefix]:
                raise ValueError(f"wrong directed trace actions: {path}")
            if prefix in expected_directed:
                audit_directed_inputs(trace, prefix)
            observed.update(ops[1:])
            files.append(path)
    all_traces = set(work.glob("*.itf.json"))
    if (len(files) != 202 or set(files) != all_traces or
            observed != {"draw", "cancel", "finish", "pending", "seek"}):
        raise ValueError("trace inventory or operation coverage mismatch")
    return name


def audit_odin_replay(results, trace_count):
    """Require every compiled replay run to report the complete clean suite."""
    if type(trace_count) is not int or trace_count != 202 or len(results) != 2 * len(check_modes.modes()):
        raise ValueError("incomplete Odin replay inventory")
    for _, _, status in results[0::2]:
        if type(status) is not int or status != 0:
            raise ValueError("Odin replay build failed")
    for stdout, stderr, status in results[1::2]:
        if (type(status) is not int or status != 0 or stderr or
                stdout != f"Replayed {trace_count} traces (region) leaks=0 bad_frees=0\n"):
            raise ValueError("invalid Odin replay verdict")


def audit_validation_banner(stderr):
    # macOS may prefix the banner with its timestamp, executable and process
    # identifiers. Do not allow arbitrary text before it: that could conceal
    # a diagnostic on the same line as an otherwise valid banner.
    banner = (r"(?:[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}"
              r"\.[0-9]{3} [A-Za-z0-9_.-]+\[[0-9]+:[0-9]+\] )?"
              r"Metal API Validation Enabled")
    if (len(stderr.splitlines()) != 1 or not re.fullmatch(banner, stderr.splitlines()[0])):
        raise ValueError("native validation missing or reported failure")


def audit_region_smoke(stdout, stderr, status, *, counters):
    """Require all routes and the exact instrumentation for this build."""
    if type(status) is not int or status != 0:
        raise ValueError("region smoke failed")
    audit_validation_banner(stderr)
    expected = {
        f"PASS regions direct={direct} alpha={alpha} decoded={decoded} orientations=8 pairs=4 rejected=1"
        for direct, alpha, decoded in (
            ("true", "false", "false"), ("false", "false", "false"),
            ("false", "true", "false"), ("true", "false", "true"),
            ("false", "false", "true"),
        )
    }
    for flag in ("true", "false"):
        expected.add(f"PASS ordered direct={flag} pixels=24 issued=2 skipped=1")
        expected.add(f"PASS guards direct={flag} discards=2 readbacks=1")
        expected.add(f"PASS repeat scaled={flag} slots=2 backing=1 live=0")
        for route in ("Native_Direct", "Software_Copy"):
            uploads = 4 if counters and route == "Software_Copy" else 0
            expected.add(f"PASS decoded={flag} route={route} frames=4 readbacks=3 discards=1 "
                         f"uploads={uploads} locks={uploads} events={24 if counters else 0}")
        if counters:
            for backings in (1, 3):
                locks = backings if flag == "false" else 0
                retained = backings - locks
                expected.add(f"decoder direct={flag} samples={2 * backings} backings={backings} "
                             f"locks={locks} conversions={locks} retained={retained} released={retained}")
    for route in ("direct", "software", "resize", "rotate"):
        expected.add(f"PASS motion {route} slots=8 samples=4 readbacks=24")
    if sorted(stdout.splitlines()) != sorted(expected):
        raise ValueError("unexpected, missing or duplicate region smoke output")


def region_smoke_control(evidence):
    """Run every selected real smoke build with a generated movie and Metal validation."""
    env = dict(os.environ, MTL_DEBUG_LAYER="1")
    commands = []
    instrumentation = []
    for mode, counters in product(check_modes.modes(), ("true", "false")):
        instrumentation.append(counters == "true")
        binary = evidence / f"region-smoke-{mode}-{counters}"
        flags = ["-o:" + mode, "-vet", "-strict-style", "-warnings-as-errors",
                 f"-define:VIDEO_SOURCE_COUNTERS={counters}", f"-define:PIXEL_BUFFER_COUNTERS={counters}"]
        if mode == "none":
            flags.append("-debug")
        commands.extend([
            ["odin", "build", "odin/video_source/bridge_smoke", *flags, "-out:" + str(binary)],
            [str(binary), str(binary) + ".mov"],
        ])
    results = []
    name = run_stage(evidence, "region-smoke-control", commands, env=env, results=results)
    if len(results) != 4 * len(check_modes.modes()):
        raise ValueError("incomplete region smoke transcript")
    for build, result, counters in zip(results[::2], results[1::2], instrumentation, strict=True):
        if build != ("", "", 0):
            raise ValueError("unexpected region smoke compiler output")
        audit_region_smoke(*result, counters=counters)
    return name


def audit_consumer(stdout, stderr, status):
    """Require completed moving-video cases and real validation handles."""
    if type(status) is not int or status != 0:
        raise ValueError("native consumer failed")
    lines = stdout.splitlines()
    if not lines or lines.pop() != "PASS allocators heap=1 temp=1 live=0 bad_frees=0":
        raise ValueError("missing final allocator audit")
    expected = {f"PASS motion {route} slots=8 samples=4 readbacks=24"
                for route in ("direct", "software", "resize", "rotate")}
    motion = [line for line in lines if line.lstrip().startswith("PASS motion")]
    if len(motion) != len(expected) or set(motion) != expected:
        raise ValueError("invalid consumer motion inventory")
    shared_expected = {f"PASS shared {route} orders=4 skips=4"
                       for route in ("direct", "software", "resize", "rotate")}
    shared = [line for line in lines if line.lstrip().startswith("PASS shared")]
    if len(shared) != len(shared_expected) or set(shared) != shared_expected:
        raise ValueError("invalid consumer shared-layer inventory")
    interleaved_expected = {f"PASS interleaved {route} quads=2 skips=1"
                            for route in ("direct", "software", "resize", "rotate")}
    interleaved = [line for line in lines if line.lstrip().startswith("PASS interleaved")]
    if len(interleaved) != len(interleaved_expected) or set(interleaved) != interleaved_expected:
        raise ValueError("invalid consumer interleaved-layer inventory")
    rejected_expected = {f"PASS rejected {route} siblings=1 duplicate=1"
                         for route in ("direct", "software", "resize", "rotate")}
    rejected = [line for line in lines if line.lstrip().startswith("PASS rejected")]
    if len(rejected) != len(rejected_expected) or set(rejected) != rejected_expected:
        raise ValueError("invalid consumer rejected-layer inventory")
    edges_expected = {f"PASS edges {route} cases=8"
                      for route in ("direct", "software", "resize", "rotate")}
    edges = [line for line in lines if line.lstrip().startswith("PASS edges")]
    if len(edges) != len(edges_expected) or set(edges) != edges_expected:
        raise ValueError("invalid consumer edge inventory")
    pending_expected = {f"PASS pending {route} repeated_current=1 unpublished=1"
                        for route in ("direct", "software", "resize", "rotate")}
    pending = [line for line in lines if line.lstrip().startswith("PASS pending")]
    if len(pending) != len(pending_expected) or set(pending) != pending_expected:
        raise ValueError("invalid consumer pending inventory")
    skip_expected = {f"PASS pure-skip {route} cases=6 untouched=1 reuse=1"
                     for route in ("direct", "software", "resize", "rotate")}
    skips = [line for line in lines if line.lstrip().startswith("PASS pure-skip")]
    if len(skips) != len(skip_expected) or set(skips) != skip_expected:
        raise ValueError("invalid consumer pure-skip inventory")
    validation = [line for line in lines if line.startswith("VALIDATION ")]
    if len(validation) != 1 or not re.fullmatch(
            r"VALIDATION device_class=\S*Debug\S* command_class=\S*Debug\S*", validation[0]):
        raise ValueError("native validation handles missing")
    if len(lines) != 29 or any(line not in expected and line not in shared_expected and line not in interleaved_expected and line not in rejected_expected and line not in edges_expected and line not in pending_expected and line not in skip_expected and line != validation[0] for line in lines):
        raise ValueError("unexpected native consumer output")
    audit_validation_banner(stderr)


def consumer_control(evidence):
    """Exercise the public API on a validated Metal device."""
    commands = []
    for mode in check_modes.modes():
        binary = evidence / ("region-consumer-" + mode)
        flags = ["-o:" + mode, "-vet", "-strict-style", "-warnings-as-errors",
                 "-define:VIDEO_SOURCE_COUNTERS=true", "-define:PIXEL_BUFFER_COUNTERS=true"]
        if mode == "none":
            flags.append("-debug")
        commands.extend([["odin", "build", "odin/video_source/region/consumer", *flags, "-out:" + str(binary)],
                         [str(binary), str(binary) + ".mov"]])
    results = []
    name = run_stage(evidence, "region-consumer-control", commands,
                     env=dict(os.environ, MTL_DEBUG_LAYER="1"), results=results)
    if len(results) != 2 * len(check_modes.modes()):
        raise ValueError("incomplete consumer transcript")
    for result in results[1::2]:
        audit_consumer(*result)
    return name


def decision_checks(evidence, env=None):
    stages = {"lean": lean_stage(evidence), "vectors": region_vector_control(evidence)}
    region_model_control(evidence, env)
    region_trace_control(evidence, env)
    run_stage(evidence, "region-replay-control", [
        [sys.executable, "-B", "odin/video_source/region/replay/control.py",
         str(evidence / ("region-vectors-" + mode)), str(evidence / "region-traces")]
        for mode in BUILD_NAMES
    ])
    # Compiled replay of the current limited model; this is supplemental
    # until the complete lifecycle and all approved observations exist.
    trace_paths = sorted((evidence / "region-traces").glob("*.itf.json"))
    commands = []
    for mode in check_modes.modes():
        binary = evidence / ("region-replay-" + mode)
        commands.append(["odin", "build", "odin/video_source/region/replay",
                         "-o:" + mode, "-vet", "-strict-style", "-warnings-as-errors",
                         "-out:" + str(binary)])
        commands.append([str(binary), *map(str, trace_paths)])
    results = []
    run_stage(evidence, "region-odin-replay-control", commands, results=results)
    audit_odin_replay(results, len(trace_paths))
    return stages


def command_evidence(evidence):
    """Use the shared-command model for both stages after its full audit passes."""
    directory = evidence / "commands"
    if directory.is_symlink():
        raise ValueError("aliased command evidence")
    stages = {}
    for name, count in (("quint", 14), ("replay", 2 * len(check_modes.modes()))):
        path = directory / f"commands-{name}.log"
        if path.is_symlink() or not path.is_file() or path.stat().st_nlink != 1:
            raise ValueError(f"missing or aliased {name} transcript")
        text = path.read_text(encoding="utf-8")
        exits = re.findall(r"^exit=.*$", text, re.M)
        if (len(exits) != count or not text.endswith(exits[-1] + "\n") or
                any(not re.fullmatch(r"exit=0 duration=[0-9]+\.[0-9]{3}", line) for line in exits)):
            raise ValueError(f"incomplete {name} command transcript")
        if name == "quint":
            if text.count("passed 1 test(s)") != 9 or text.count("Checked invariants: safe\n") != 2:
                raise ValueError("missing Quint witnesses")
        elif text.count("Replayed 209 traces (commands) leaks=0 bad_frees=0\n") != len(check_modes.modes()):
            raise ValueError("missing command replay witnesses")
        stages[name] = str(path.relative_to(evidence))
    return stages


def benchmark_stage(evidence):
    root = "odin/video_source/region/benchmark/"
    output = evidence / "benchmark-results"
    started = time.time_ns()
    results = []
    log = run_stage(evidence, "benchmark", [
        [sys.executable, "-B", root + "run_test.py"],
        [sys.executable, "-B", root + "audit_test.py"],
        [sys.executable, "-B", root + "run.py", "--output", str(output)],
        [sys.executable, "-B", root + "audit.py", str(output), str(started)],
    ], env=dict(os.environ, MTL_DEBUG_LAYER="1"), results=results)
    if len(results) != 4:
        raise ValueError("incomplete benchmark audit transcript")
    stdout, stderr, status = results[-1]
    if (type(status) is not int or status != 0 or stderr or not re.fullmatch(
            r"PASS 2160 accounting and 2160 timing frames, report SHA-256 [0-9a-f]{64}\n", stdout)):
        raise ValueError("invalid benchmark audit verdict")
    return log


def audit_mutation_runs(results, folder, enabled=True):
    if len(results) != 2:
        raise ValueError("missing mutation runs")
    (out, err, status), (report, diagnostics, code) = results
    if (type(status) is not int or status != 0 or out or
            not re.fullmatch(r"\.{3}\n-{70}\nRan 3 tests in [0-9]+\.[0-9]+s\n\nOK\n", err)):
        raise ValueError("mutation unit controls did not pass cleanly")
    cases = ("bind", "cancel", "retire", "oracle") if enabled else ("oracle",)
    total = len(cases) * len(BUILD_NAMES)
    label = "controls" if enabled else "input refusal"
    expected = (f"{folder}\nPASS skip {label} builds={','.join(BUILD_NAMES)} "
                f"mutations={total} baseline={total} restored={total}\n")
    if not enabled:
        notice = (f"verify:video-region: 3 fault controls left out; run them with "
                  f"{check_modes.CONTROLS_ENV}=1 mise run verify:video-region\n")
        expected = expected.replace(f"{folder}\n", f"{folder}\n{notice}", 1)
    if type(code) is not int or code != 0 or diagnostics or report != expected:
        raise ValueError("invalid mutation runner verdict")
    log = folder / "checks.log"
    if folder.is_symlink() or log.is_symlink() or not log.is_file() or log.stat().st_nlink != 1:
        raise ValueError("invalid mutation evidence path")
    markers = [line for line in log.read_text().splitlines() if line.lstrip().startswith("PASS")]
    required = [f"PASS {mode} {case} pristine mutant restored"
                for mode in BUILD_NAMES for case in cases]
    if sorted(markers) != sorted(required):
        raise ValueError("missing or duplicate mutation control")


def source_digest(root=ROOT):
    """Detect edits during long builds, including changes inside dependencies."""
    h = hashlib.sha256()
    for directory in ("odin", "vendor/gekko", "vendor/raven", "tests", "scripts"):
        base = root / directory
        for folder, dirs, files in os.walk(base):
            dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "__pycache__")
            for name in sorted(files):
                path = Path(folder) / name
                if path.suffix not in (".odin", ".metal", ".py", ".lean", ".qnt", ".json", ".h", ".m"):
                    continue
                h.update(path.relative_to(root).as_posix().encode() + b"\0")
                h.update(hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()


def native_stage(evidence, started_ns, digest):
    """Archive both audited Metal transcripts as a single native stage."""
    logs = (region_smoke_control(evidence), consumer_control(evidence))
    native = evidence / "native.log"
    with native.open("x", encoding="utf-8") as out:
        print("source-sha256", digest, file=out)
        for name, (expected, count) in zip(logs, (("region-smoke-control.log", 4 * len(check_modes.modes())),
                                                  ("region-consumer-control.log", 2 * len(check_modes.modes())))):
            if name != expected:
                raise ValueError("wrong native transcript")
            path = evidence / name
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_mtime_ns < started_ns:
                raise ValueError("invalid native transcript")
            raw = path.read_bytes()
            text = raw.decode()
            exits = re.findall(r"^exit=.*$", text, re.M)
            if (len(exits) != count or not text.endswith(exits[-1] + "\n") or
                    any(not re.fullmatch(r"exit=0 duration=[0-9]+\.[0-9]{3}", x) for x in exits)):
                raise ValueError("incomplete native transcript")
            print(name, hashlib.sha256(raw).hexdigest(), file=out)
            out.write(text)
    return native.name


def publish_manifest(evidence, started_ns, stages, enabled=True):
    payload = {"complete": True, "failures": [], "skipped": [] if enabled else ["mutations"], "stages": stages}
    candidate = evidence / ".manifest.pending"
    final = evidence / "manifest.json"
    if final.exists() or final.is_symlink():
        raise ValueError("unexpected existing manifest")
    with candidate.open("x", encoding="utf-8") as stream:
        json.dump(payload, stream, sort_keys=True)
        stream.write("\n")
    try:
        if validate_manifest(evidence, started_ns, candidate=candidate.name, enabled=enabled) != payload:
            raise ValueError("changed manifest")
        candidate.rename(final)
    finally:
        candidate.unlink(missing_ok=True)


def main():
    from commands.audit import OWNER_ANCHOR
    from mutations.run import CASES, DECISIONS

    anchors = [(name, DECISIONS / file, old) for name, (file, old, *_) in CASES.items() if file is not None]
    anchors.append(("owner-reuse", "odin/video_source/decisions/decisions.odin", OWNER_ANCHOR))
    enabled = fault_controls.wanted("verify:video-region", anchors)
    try:
        evidence = evidence_directory(os.environ.get("RIELA_VIDEO_EVIDENCE"))
        started_ns = time.time_ns()
        digest = source_digest()
        # Quint downloads a missing evaluator, so this entry resolves the pinned one offline
        # before anything is evaluated; its Quint children see only the private copy.
        quint_home = quint_evaluator.stage(quint_evaluator.pinned_quint(ROOT), os.environ,
                                           evidence / "quint-home")
        quint_env = dict(os.environ, QUINT_HOME=str(quint_home))
        stages = package_stages(evidence)
        stages.update(decision_checks(evidence, quint_env))
        shared_results = []
        run_stage(evidence, "shared-commands", [[
            sys.executable, "-B", "odin/video_source/region/commands/audit.py",
            str(evidence / "commands"),
        ]], env=quint_env, results=shared_results)
        if len(shared_results) != 1:
            raise ValueError("incomplete shared-command audit transcript")
        audit_shared_commands(*shared_results[0], enabled)
        stages.update(command_evidence(evidence))
        mutation_results = []
        mutation_stage = "mutations" if enabled else "input_refusal"
        stages[mutation_stage] = run_stage(evidence, mutation_stage, [
            [sys.executable, "-B", "odin/video_source/region/mutations/run_test.py"],
            [sys.executable, "-B", "odin/video_source/region/mutations/run.py",
             "--output", str(evidence / "skip-controls")],
        ], env=quint_env, results=mutation_results)
        audit_mutation_runs(mutation_results, evidence / "skip-controls", enabled)
        stages["native"] = native_stage(evidence, started_ns, digest)
        if check_modes.release():
            stages["benchmark"] = benchmark_stage(evidence)
        if source_digest() != digest:
            raise ValueError("verification inputs changed during the run")
        publish_manifest(evidence, started_ns, stages, enabled)
        print(f"PASS video region stages={len(stages)} source-sha256={digest}")
        return 0
    except (OSError, ValueError) as exc:
        print(f"region verification rejected: {exc}; exit=1", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
