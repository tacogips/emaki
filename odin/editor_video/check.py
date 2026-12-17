#!/usr/bin/env python3
"""Fail-closed entry point for editor-video integrated verification.

The independent decision consumers run, but the implementation and complete
verification stages are not yet present. No success evidence can be produced
until all stages are implemented and run.
"""
import os
import json
import tempfile
from pathlib import Path
import stat
import subprocess
import sys
import contextlib
import hashlib
import traceback

ROOT = Path(__file__).resolve().parents[2]


def checker_contracts():
    """Exercise the independent rejection controls before running the checks."""
    command = ["mise", "exec", "--", "python", "-B", "-m", "unittest",
               "discover", "-s", "odin/editor_video/tests", "-p", "test_decision_stage.py", "-v"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"checker contracts failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    lines = result.stdout.splitlines()
    return (result.returncode == 0 and
            sum(line.startswith("Ran 13 tests in ") for line in lines) == 1 and
            bool(lines) and lines[-1] == "OK")


def proof_audit():
    """Build Raven and require the proof audit and its restored control."""
    commands = (
        ["mise", "run", "build:port-raven"],
        ["mise", "exec", "--", "python", "-B", "odin/editor_video/verify_proofs.py"],
    )
    marker = "editor video: 11 required theorems, receipt counterexample and restored audit passed"
    for index, command in enumerate(commands):
        print("command:", " ".join(command), flush=True)
        try:
            result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, check=False)
        except OSError as error:
            print(f"proof audit failed to start: {error}", file=sys.stderr)
            return False
        print(result.stdout, end="", flush=True)
        print(f"exit {result.returncode}", flush=True)
        if result.returncode != 0 or (index == 1 and result.stdout.count(marker) != 1):
            print("proof audit failed or incomplete", file=sys.stderr)
            return False
    return True


def deterministic_decisions():
    """Run the independent consumers; require their expected test counts."""
    for package, summary, success in (
        ("decisions_consumer", "Finished 13 tests in ", "All tests were successful."),
        ("placement_consumer", "Finished 1 test in ", "The test was successful."),
    ):
        command = ["mise", "exec", "--", "odin", "test",
                   "odin/editor_video/tests/" + package,
                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
        print("command:", " ".join(command), flush=True)
        try:
            result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, check=False)
        except OSError as error:
            print(f"decision stage failed to start: {error}", file=sys.stderr)
            return False
        print(result.stdout, end="", flush=True)
        print(f"exit {result.returncode}", flush=True)
        if (result.returncode != 0 or result.stdout.count(summary) != 1 or
                result.stdout.count(success) != 1 or
                result.stdout.count("Memory tracking is enabled.") != 1):
            print(f"decision stage failed: {package}", file=sys.stderr)
            return False
    return True


def decision_regressions():
    """Run the package's own deterministic tests with allocation failures fatal."""
    command = ["mise", "exec", "--", "odin", "test", "odin/editor_video/decisions",
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"decision regressions failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    if (result.returncode != 0 or result.stdout.count("Finished 11 tests in ") != 1 or
            result.stdout.count("All tests were successful.") != 1 or
            result.stdout.count("Memory tracking is enabled.") != 1):
        print("decision regressions failed or incomplete", file=sys.stderr)
        return False
    return True


def proof_vectors():
    """Require both native build modes to match the complete Lean stream."""
    command = ["mise", "exec", "--", "python", "-B",
               "odin/editor_video/verify_vectors.py"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"vector stage failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    expected = "{'seek': 48, 'publish': 16, 'axis': 900} matched"
    if result.returncode != 0 or any(
        result.stdout.count(mode + " " + expected) != 1 for mode in ("none", "speed")
    ):
        print("vector stage failed or incomplete", file=sys.stderr)
        return False
    return True


def consumer_build_modes():
    """Exercise independent consumers in both compiler modes with tracking."""
    for mode in ("none", "speed"):
        for package, count, success in (
            ("decisions_consumer", "Finished 13 tests in ", "All tests were successful."),
            ("placement_consumer", "Finished 1 test in ", "The test was successful."),
        ):
            command = ["mise", "exec", "--", "odin", "test",
                       "odin/editor_video/tests/" + package, "-o:" + mode]
            print("command:", " ".join(command), flush=True)
            try:
                result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, text=True, check=False)
            except OSError as error:
                print(f"consumer stage failed to start: {error}", file=sys.stderr)
                return False
            print(result.stdout, end="", flush=True)
            print(f"exit {result.returncode}", flush=True)
            if (result.returncode != 0 or result.stdout.count(count) != 1 or
                    result.stdout.count(success) != 1 or
                    "Memory tracking is enabled." not in result.stdout):
                print(f"consumer stage failed: {mode} {package}", file=sys.stderr)
                return False
    return True


def dependency_closure():
    """Check that the production replay stays independent of native UI/media."""
    command = ["mise", "exec", "--", "python", "-B",
               ".agents/skills/odin-package-design/scripts/deps.py",
               "odin/editor_video/replay", "--require", "odin/editor_video/decisions",
               "--forbid", "odin/rich_editor", "--forbid", "odin/video_source",
               "--forbid", "odin/media_playback", "--forbid-tests-under", "odin"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"dependency stage failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    lines = result.stdout.splitlines()
    if (result.returncode != 0 or lines.count("odin/editor_video/replay") != 1 or
            lines.count("odin/editor_video/decisions") != 1):
        print("dependency stage failed or incomplete", file=sys.stderr)
        return False
    return True


def host_regressions():
    """Run the headless host regressions; this is not native acceptance."""
    names = ("failed_bridge_cleanup_remains_scheduled",
             "retry_waits_for_cleanup_and_revokes_identity",
             "invalid_snapshot_revokes_existing_residents",
             "capture_layout_callback_preserves_outer_guard",
             "capture_invalidation_revokes_replaced_resident",
             "capture_draw_rejects_invalid_callback_authority",
             "retry_damage_waits_for_publishable_service",
             "preloaded_poster_batches_respect_clip_and_content",
             "replacement_reconcile_waits_for_publishable_service",
             "replacement_capture_revokes_prior_placement",
             "uncertain_region_requires_terminal_evidence",
             "native_region_retains_negative_destination_and_excludes_controls")
    command = ["mise", "exec", "--", "odin", "test", "odin/editor_video",
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
               "-define:ODIN_TEST_NAMES=" + ",".join("editor_video." + n for n in names)]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"host regressions failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    if (result.returncode != 0 or result.stdout.count("Finished 12 tests in ") != 1 or
            result.stdout.count("All tests were successful.") != 1 or
            result.stdout.count("Memory tracking is enabled.") != 1):
        print("host regressions failed or incomplete", file=sys.stderr)
        return False
    return True


def shutdown_regression():
    """Check authority revocation at the host callback, without claiming native shutdown."""
    command = ["mise", "exec", "--", "odin", "test", "odin/editor_video",
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
               "-define:ODIN_TEST_NAMES=editor_video.window_close_revokes_authority_before_drain"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"shutdown regression failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    if (result.returncode != 0 or result.stdout.count("Finished 1 test in ") != 1 or
            result.stdout.count("The test was successful.") != 1 or
            result.stdout.count("Memory tracking is enabled.") != 1):
        print("shutdown regression failed or incomplete", file=sys.stderr)
        return False
    return True


def editor_regressions():
    """Exercise real panel observer, document and damage hooks without a GPU."""
    names = ("visual_damage_preserves_layout", "document_load_is_transactional",
             "media_observer_is_guarded_and_tracks_layout",
             "media_service_coalesces_damage_and_stops_at_idle",
             "display_wake_respects_viewport_and_capacity")
    command = ["mise", "exec", "--", "odin", "test", "odin/rich_editor",
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
               "-define:ODIN_TEST_NAMES=" + ",".join("rich_editor." + n for n in names)]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"editor regressions failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    if (result.returncode != 0 or result.stdout.count("Finished 5 tests in ") != 1 or
            result.stdout.count("All tests were successful.") != 1 or
            result.stdout.count("Memory tracking is enabled.") != 1):
        print("editor regressions failed or incomplete", file=sys.stderr)
        return False
    return True


def unchanged_regressions():
    """Run the unchanged video-region and rich-editor verification tasks."""
    command = ["mise", "run", "verify:video-region", ":::", "test:rich-editor"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"unchanged regressions failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    # The command's status alone cannot establish clean native acceptance.
    if (result.returncode != 0 or not result.stdout.strip() or
            any(marker in result.stdout for marker in ("DVTFilePathFSEvents", "DVTDeveloperPaths",
                                                       "gputest.init: Unavailable"))):
        print("unchanged regressions failed, emitted diagnostics, or produced no output", file=sys.stderr)
        return False
    print("unchanged regression command completed; native diagnostics require review", flush=True)
    return True


def partial_replay_controls():
    """Run independent trace mutants and restored controls for the partial replay."""
    command = ["mise", "exec", "--", "python", "-B", "-m", "unittest",
               "discover", "-s", "odin/editor_video/tests", "-p", "test_replay.py", "-v"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"partial replay controls failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    lines = result.stdout.splitlines()
    if (result.returncode != 0 or
            sum(line.startswith("Ran 3 tests in ") for line in lines) != 1 or
            lines.count("OK") != 1 or
            any("skipped=" in line or "expected failures=" in line for line in lines)):
        print("partial replay controls failed or incomplete", file=sys.stderr)
        return False
    return True


def directed_quint_replay():
    """Run the directed Rust scenario and replay its exact lifecycle path."""
    expected = [
        ("init", "free", False, False), ("admit", "starting", False, True),
        ("setup_ok", "live", False, True), ("unavailable", "failed", False, True),
        ("retry", "failed", True, False), ("retry", "draining", False, True),
        ("drained", "draining", True, False), ("drained", "free", False, True),
    ]
    with tempfile.TemporaryDirectory(prefix="editor-video-directed-", dir=ROOT / ".raven") as name:
        scratch = Path(name)
        runner = scratch / "replay"
        trace = scratch / "failureRetry-0.itf.json"
        commands = (
            ["mise", "exec", "--", "odin", "build", "odin/editor_video/replay", "-out:" + str(runner)],
            ["mise", "exec", "--", "quint", "test", "odin/editor_video/lifecycle.qnt",
             "--backend", "rust", "--match", "^failureRetry$", "--out-itf",
             str(scratch / "{test}-{seq}.itf.json")],
        )
        for command in commands:
            print("command:", " ".join(command), flush=True)
            try:
                result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, text=True, check=False)
            except OSError as error:
                print(f"directed stage failed to start: {error}", file=sys.stderr)
                return False
            print(result.stdout, end="", flush=True)
            print(f"exit {result.returncode}", flush=True)
            if result.returncode or (command is commands[1] and
                    (result.stdout.count("ok failureRetry passed 1 test(s)") != 1 or
                     result.stdout.count("1 passing") != 1)):
                return False
        try:
            if sorted(scratch.glob("*.itf.json")) != [trace]:
                raise ValueError("expected exactly one directed trace")
            data = json.loads(trace.read_text())
            rows = data["states"]
            observed = [(row["op"], row["state"], row["debt"], row["accepted"]) for row in rows]
            if observed != expected or any(type(row[k]) is not bool for row in rows for k in ("debt", "accepted")):
                raise ValueError("directed trace does not match the reviewed path")
            command = [str(runner), str(trace)]
            print("command:", " ".join(command), flush=True)
            result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, check=False)
        except (OSError, ValueError, KeyError, TypeError) as error:
            print(f"directed trace rejected: {error}", file=sys.stderr)
            return False
        print(result.stdout, end="", flush=True)
        print(f"exit {result.returncode}", flush=True)
        marker = "Replayed 1 traces (editor_video_partial_lifecycle) leaks=0 bad_frees=0"
        if result.returncode or result.stdout.count(marker) != 1:
            return False
        print("directed failureRetry: 8 reviewed states replayed", flush=True)
    return True


def partial_quint_replay():
    """Replay fresh Rust traces against the single-slot production transition.

    This does not establish the full lifecycle, capacity, or resource model.
    """
    with tempfile.TemporaryDirectory(prefix="editor-video-quint-", dir=ROOT / ".raven") as name:
        scratch = Path(name)
        runner = scratch / "replay"
        commands = [["mise", "exec", "--", "odin", "build", "odin/editor_video/replay", "-out:" + str(runner)]]
        for seed in (17, 83, 211):
            commands.append(["mise", "exec", "--", "quint", "run", "odin/editor_video/lifecycle.qnt",
                             "--backend", "rust", "--invariant", "safe", "--max-samples", "100",
                             "--n-traces", "100", "--max-steps", "40", "--seed", str(seed),
                             "--verbosity", "0", "--out-itf", str(scratch / f"{seed}-{{seq}}.itf.json")])
        for command in commands:
            print("command:", " ".join(command), flush=True)
            try:
                result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, text=True, check=False)
            except OSError as error:
                print(f"quint stage failed to start: {error}", file=sys.stderr)
                return False
            print(result.stdout, end="", flush=True)
            print(f"exit {result.returncode}", flush=True)
            if result.returncode:
                return False
        for seed in (17, 83, 211):
            traces = sorted(scratch.glob(f"{seed}-*.itf.json"))
            if len(traces) != 100:
                print(f"seed {seed}: expected 100 traces, got {len(traces)}", file=sys.stderr)
                return False
            for trace in traces:
                try:
                    data = json.loads(trace.read_text())
                    if len(data["states"]) != 41:
                        raise ValueError("expected 41 states")
                    command = [str(runner), str(trace)]
                    print("command:", " ".join(command), flush=True)
                    result = subprocess.run(command, cwd=ROOT,
                                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                            text=True, check=False)
                    print(result.stdout, end="", flush=True)
                    print(f"exit {result.returncode}", flush=True)
                except (OSError, ValueError, KeyError, TypeError) as error:
                    print(f"invalid trace {trace}: {error}", file=sys.stderr)
                    return False
                if result.returncode != 0 or result.stdout.splitlines().count("Replayed 1 traces (editor_video_partial_lifecycle) leaks=0 bad_frees=0") != 1:
                    print(f"replay failed: {trace} exit {result.returncode}\n{result.stdout}", file=sys.stderr)
                    return False
            print(f"seed {seed}: 100 traces of 41 states replayed, leaks=0 bad_frees=0", flush=True)
    return True


def validate_capacity_trace(data, steps):
    """Check every model transition against the reviewed capacity invariant."""
    rows = data["states"]
    if len(rows) != steps + 1:
        raise ValueError("incorrect capacity trace length")
    previous = (0, 0)
    for index, row in enumerate(rows):
        op, live_value, draining_value, accepted = (row[k] for k in ("op", "live", "draining", "accepted"))
        if (type(live_value) is not dict or type(draining_value) is not dict or
                live_value not in ({"#bigint": "0"}, {"#bigint": "1"}, {"#bigint": "2"}) or
                draining_value not in ({"#bigint": "0"}, {"#bigint": "1"}, {"#bigint": "2"}) or
                type(accepted) is not bool):
            raise ValueError("invalid capacity state types")
        live, draining = int(live_value["#bigint"]), int(draining_value["#bigint"])
        if index == 0:
            expected = ("init", 0, 0, False)
        else:
            old_live, old_draining = previous
            if op == "admit":
                ok = old_live + old_draining < 2
                expected = (op, old_live + int(ok), old_draining, ok)
            elif op == "revoke":
                ok = old_live > 0
                expected = (op, old_live - int(ok), old_draining + int(ok), ok)
            elif op == "retire":
                ok = old_draining > 0
                expected = (op, old_live, old_draining - int(ok), ok)
            else:
                raise ValueError("unknown capacity operation")
        if (op, live, draining, accepted) != expected or live < 0 or draining < 0 or live + draining > 2:
            raise ValueError(f"capacity transition mismatch at state {index}")
        previous = (live, draining)


def capacity_controls():
    """Require the independent capacity validator and runner rejection controls."""
    command = ["mise", "exec", "--", "python", "-B", "-m", "unittest",
               "discover", "-s", "odin/editor_video/tests", "-p", "test_capacity_runner.py", "-v"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"capacity controls failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    lines = result.stdout.splitlines()
    return (result.returncode == 0 and
            sum(line.startswith("Ran 2 tests in ") for line in lines) == 1 and
            bool(lines) and lines[-1] == "OK")


def capacity_model():
    """Check directed and seeded Rust traces; production planner replay is separate."""
    with tempfile.TemporaryDirectory(prefix="editor-video-capacity-", dir=ROOT / ".raven") as name:
        scratch = Path(name)
        commands = [["mise", "exec", "--", "quint", "test", "odin/editor_video/capacity.qnt",
                     "--backend", "rust", "--match", "^drainingOccupiesCapacity$"]]
        for seed in (17, 83, 211):
            commands.append(["mise", "exec", "--", "quint", "run", "odin/editor_video/capacity.qnt",
                             "--backend", "rust", "--invariant", "safe", "--max-samples", "100",
                             "--n-traces", "100", "--max-steps", "30", "--seed", str(seed),
                             "--verbosity", "0", "--out-itf", str(scratch / f"{seed}-{{seq}}.itf.json")])
        for index, command in enumerate(commands):
            print("command:", " ".join(command), flush=True)
            try:
                result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, text=True, check=False)
            except OSError as error:
                print(f"capacity stage failed to start: {error}", file=sys.stderr)
                return False
            print(result.stdout, end="", flush=True)
            print(f"exit {result.returncode}", flush=True)
            if result.returncode or (index == 0 and
                    (result.stdout.count("ok drainingOccupiesCapacity passed 1 test(s)") != 1 or
                     result.stdout.count("1 passing") != 1)):
                return False
        for seed in (17, 83, 211):
            traces = sorted(scratch.glob(f"{seed}-*.itf.json"))
            if len(traces) != 100:
                print(f"seed {seed}: expected 100 traces, got {len(traces)}", file=sys.stderr)
                return False
            for trace in traces:
                try:
                    validate_capacity_trace(json.loads(trace.read_text()), 30)
                except (OSError, ValueError, KeyError, TypeError) as error:
                    print(f"capacity trace rejected: {trace}: {error}", file=sys.stderr)
                    return False
            print(f"seed {seed}: 100 capacity traces of 31 states validated", flush=True)
    return True


def native_acceptance():
    """Run available native handoff tests; full diagnostic acceptance is still missing."""
    command = ["mise", "exec", "--", "odin", "test", "odin/editor_video",
               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
               "-define:ODIN_TEST_NAMES=editor_video.undo_revokes_pending_clip_before_redo_and_playback,editor_video.software_movie_uses_copy_region"]
    print("command:", " ".join(command), flush=True)
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, check=False)
    except OSError as error:
        print(f"native handoff tests failed to start: {error}", file=sys.stderr)
        return False
    print(result.stdout, end="", flush=True)
    print(f"exit {result.returncode}", flush=True)
    if (result.returncode != 0 or result.stdout.count("Finished 2 tests in ") != 1 or
            result.stdout.count("All tests were successful.") != 1 or
            result.stdout.count("Memory tracking is enabled.") != 1):
        print("FAIL: native handoff tests failed or incomplete", file=sys.stderr)
        return False
    print("FAIL: native diagnostic acceptance runner remains incomplete", file=sys.stderr)
    return False


def evidence_directory(value):
    if not value:
        raise ValueError("EMAKI_EDITOR_VIDEO_EVIDENCE is required")
    path = Path(value)
    if (not path.is_absolute() or str(path) != value or
            any(p in (".", "..") for p in value.split("/"))):
        raise ValueError("evidence path must be absolute without aliases or traversal")
    base = (ROOT / ".raven").resolve()
    if not path.is_relative_to(base) or path == base:
        raise ValueError("evidence directory must be strictly under .raven")
    current = Path(path.anchor)
    for part in path.parts[1:]:
        current = current / part
        info = current.lstat()
        if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
            raise ValueError("evidence path must contain only real directories")
    if any(path.iterdir()):
        raise ValueError("evidence directory must be empty")
    return path


def main():
    try:
        evidence = evidence_directory(os.environ.get("EMAKI_EDITOR_VIDEO_EVIDENCE"))
    except (ValueError, OSError) as error:
        print(f"editor-video verification rejected: {error}", file=sys.stderr)
        return 1
    # These are partial checks, not the integrated acceptance stages. Record
    # failures as well as successes and continue independent work on a worker
    # without a GPU. No partial result can authorize a success manifest.
    inputs = sorted(p for p in (ROOT / "odin/editor_video").rglob("*")
                    if p.is_file() and not p.is_symlink() and "__pycache__" not in p.parts)
    with (evidence / "inputs.sha256").open("x") as stream:
        for path in inputs:
            stream.write(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.relative_to(ROOT)}\n")
    stages = (("checker-contracts", checker_contracts),
              ("decisions", deterministic_decisions), ("decision-regressions", decision_regressions),
              ("lean", proof_audit), ("vectors", proof_vectors),
              ("quint-directed", directed_quint_replay), ("quint-replay", partial_quint_replay), ("capacity-controls", capacity_controls), ("capacity-model", capacity_model), ("replay-controls", partial_replay_controls),
              ("consumer-modes", consumer_build_modes), ("deps", dependency_closure),
              ("host", host_regressions), ("shutdown", shutdown_regression), ("editor", editor_regressions),
              ("native", native_acceptance))
    for name, run in stages:
        log = evidence / (name + ".log")
        with log.open("x", buffering=1) as stream, contextlib.redirect_stdout(stream), contextlib.redirect_stderr(stream):
            try:
                passed = run() is True
            except Exception:
                traceback.print_exc()
                passed = False
            print(f"stage {name}: {'PASS' if passed else 'FAIL'}", flush=True)
        print(f"stage {name}: {'PASS' if passed else 'FAIL'} ({log})", flush=True)
    print("editor-video verification incomplete: host, proofs, model, replay, "
          "native harness and integrated stages are not implemented; no manifest published", file=sys.stderr)
    return 1


if __name__ == "__main__":
    # Only the command gate may run the parent checks after auditing the
    # complete feature manifest. Preserve native output and diagnostic checks.
    if sys.argv[1:] == ["--unchanged-regressions"]:
        sys.exit(0 if unchanged_regressions() else 1)
    sys.exit(main())
