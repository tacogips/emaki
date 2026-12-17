#!/usr/bin/env python3
"""Executable controls for odin/space (design.md gate 4).

Usage: python -B odin/space/controls.py <fresh-evidence-directory>

Everything (logs, traces, binaries, isolated mutation mirror) is written
inside the one evidence directory. Stages:
  1. directed Quint runs (visibility/reuse/capture) with --backend rust,
     replayed through the real Odin replay runner;
  2. a tampered trace rejected with the intended st.issued field mismatch,
     and a malformed trace rejected;
  3. independent vectors recomputed here in plain Python and checked
     against the Odin tests that assert the same constants;
  4. baseline / semantic-mutation / restored runs on an isolated copy for
     ordering (reversed overlap edge), picking (forward scan) and clipping
     (omitted occlusion). A mutation must fail its named test with the
     intended diagnostic after compiling and running; compile errors and
     unrelated failures are rejected.
Prints SPACE_CONTROLS_OK only after every stage passes.
"""

import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PKG = "odin/space"
EVIDENCE: Path


class ControlError(RuntimeError):
    pass


def log_path(name):
    return EVIDENCE / (name + ".log")


def run(name, cmd, cwd=None, env=None):
    """Run one command, capturing the full log in the evidence directory."""
    text = "$ " + " ".join(str(c) for c in cmd) + "\n"
    full_env = dict(os.environ)
    if env:
        full_env.update(env)
    try:
        proc = subprocess.run(
            [str(c) for c in cmd],
            cwd=str(cwd or ROOT),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=1200,
            env=full_env,
        )
        out = proc.stdout or ""
        code = proc.returncode
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        code = 124
    text += out + f"\nexit={code}\n"
    log_path(name).write_text(text, encoding="utf-8")
    print(f"stage {name}: exit={code} (log {log_path(name).name})", flush=True)
    return code, out


def expect(cond, msg):
    if not cond:
        raise ControlError(msg)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def odin_test(mirror, name, binary, test_names):
    return [
        "mise", "exec", "--", "odin", "test", PKG,
        "-vet", "-o:none",
        "-define:ODIN_TEST_RANDOM_SEED=12345",
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
        f"-define:ODIN_TEST_NAMES={','.join(test_names)}",
        f"-out:{binary}",
    ]


def check_test_run(code, out, count, successful, label):
    summaries = re.findall(r"^Finished .*", out, re.MULTILINE)
    expect(len(summaries) == 1, f"{label}: expected one Finished summary, got {summaries}")
    expect(
        summaries[0].startswith(f"Finished {count} test"),
        f"{label}: unexpected summary {summaries[0]!r}",
    )
    if successful:
        expect(code == 0, f"{label}: expected exit 0, got {code}")
        expect(summaries[0].endswith("The test was successful." if count == 1 else "All tests were successful."), f"{label}: {summaries[0]!r}")
    else:
        expect(code == 1, f"{label}: expected a failed test exit 1, got {code}")
        expect(summaries[0].endswith("The test failed."), f"{label}: {summaries[0]!r}")


MUTATIONS = [
    (
        "ordering",
        "geometry.odin",
        "scr.graph[larger * n + smaller] = true",
        "scr.graph[smaller * n + larger] = true",
        "test_witness_paint_and_pick",
        ("witness paint must be [3 12]", "witness pick must be 12"),
    ),
    (
        "picking",
        "geometry.odin",
        "for pi := n - 1; pi >= 0; pi -= 1 {",
        "for pi := 0; pi < n; pi += 1 {",
        "test_witness_paint_and_pick",
        ("witness pick must be 12",),
    ),
    (
        "clipping",
        "connector.odin",
        "if sd < -scr.biases[k] { suppressed = true }",
        "if false && sd < -scr.biases[k] { suppressed = true }",
        "test_connector_straight_behind_billboard_ranges",
        ("behind stroke has exactly 2 spans",),
    ),
]


def main():
    global EVIDENCE
    if len(sys.argv) != 2:
        print("usage: controls.py <fresh-evidence-directory>", file=sys.stderr)
        return 2
    EVIDENCE = Path(sys.argv[1]).resolve()
    if EVIDENCE.exists() and any(EVIDENCE.iterdir()):
        print(f"evidence directory must be fresh: {EVIDENCE}", file=sys.stderr)
        return 2
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    try:
        stage_quint_and_replay()
        stage_tamper()
        stage_vectors()
        stage_mutations()
    except ControlError as exc:
        print(f"SPACE_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("SPACE_CONTROLS_OK")
    return 0


def stage_quint_and_replay():
    trace_dir = EVIDENCE / "quint"
    trace_dir.mkdir()
    code, out = run(
        "quint-directed",
        [
            "mise", "exec", "--", "quint", "test", f"{PKG}/scene.qnt",
            "--match", "Test$", "--backend", "rust", "--seed=12345",
            "--out-itf", str(trace_dir / "{test}.itf.json"),
        ],
    )
    expect(code == 0, f"directed quint test failed: {out[-2000:]}")
    traces = sorted(trace_dir.glob("*.itf.json"))
    names = {t.name for t in traces}
    expect(
        names == {"visibilityTest.itf.json", "reuseTest.itf.json", "captureTest.itf.json"},
        f"unexpected directed traces: {sorted(names)}",
    )
    replay_bin = EVIDENCE / "space-replay"
    code, out = run(
        "replay-build",
        ["mise", "exec", "--", "odin", "build", f"{PKG}/replay", "-vet", f"-out:{replay_bin}"],
    )
    expect(code == 0, f"replay build failed: {out[-2000:]}")
    for trace in traces:
        code, out = run(
            f"replay-{trace.stem}",
            [replay_bin, trace],
        )
        expect(code == 0, f"replay of {trace.name} failed: {out[-2000:]}")
        expect("Replayed 1 traces" in out, f"replay of {trace.name} did not report one trace")
    code, out = run(
        "replay-all",
        [replay_bin, *[str(t) for t in traces]],
    )
    expect(code == 0, f"combined replay failed: {out[-2000:]}")
    expect("Replayed 3 traces" in out, "combined replay did not report three traces")


def bump_int(value):
    if isinstance(value, bool):
        raise ControlError("issued field unexpectedly boolean")
    if isinstance(value, int):
        return value + 1
    if isinstance(value, dict) and set(value) == {"#bigint"}:
        return {"#bigint": str(int(value["#bigint"]) + 1)}
    raise ControlError(f"unexpected issued encoding: {value!r}")


def stage_tamper():
    replay_bin = EVIDENCE / "space-replay"
    src = EVIDENCE / "quint" / "visibilityTest.itf.json"
    trace = json.loads(src.read_text(encoding="utf-8"))
    states = trace["states"]
    last = states[-1]
    last["st"]["issued"] = bump_int(last["st"]["issued"])
    tampered = EVIDENCE / "tampered.itf.json"
    tampered.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered", [replay_bin, tampered])
    expect(code != 0, "tampered trace unexpectedly replayed")
    expect(
        f"step {len(states) - 1}" in out and "STATE_MISMATCH" in out,
        f"tamper mismatch missing step/kind: {out[-2000:]}",
    )
    expect("field st.issued:" in out, f"tamper field mismatch missing: {out[-2000:]}")
    malformed = EVIDENCE / "malformed.itf.json"
    malformed.write_text("{ not json", encoding="utf-8")
    code, out = run("replay-malformed", [replay_bin, malformed])
    expect(code != 0, "malformed trace unexpectedly replayed")


def stage_vectors():
    # Independent Python recomputation of the constants the Odin tests assert.
    sqrt5 = math.sqrt(5)
    # Witness: plane 12 depth at overlap centroid (80,0) is 960 (hit at
    # z=40, D = 1000-40), plane 3 is 980 (hit at z=20, D = 1000-20).
    expect(abs(960 - 980) == 20, "witness depth separation")
    expect(abs((1000 - 40) - 960) < 1e-9, "witness plane-12 centroid depth")
    expect(abs((2 / sqrt5) * 80 + (1 / sqrt5) * 40 - 200 / sqrt5) < 1e-9, "witness local x")
    # Raster quarter-octave, half-up: floor(4*log2(v)+0.5).
    def raster(v):
        return min(4.0, max(0.25, 2 ** (math.floor(4 * math.log2(v) + 0.5) / 4)))
    expect(abs(raster(1.1) - 2 ** 0.25) < 1e-12, "raster 1.1")
    expect(abs(raster(0.9) - 2 ** -0.25) < 1e-12, "raster 0.9")
    expect(raster(100) == 4.0 and raster(0.01) == 0.25, "raster clamps")
    expect(abs(raster(2 ** -0.125 * 1.001) - 1.0) < 1e-12, "raster half-up boundary")
    # Perspective literal: F=1000, point (0,100,500) -> (1000,800).
    expect(abs((1000 - 1000 * 100 / 500) - 800) < 1e-9, "perspective literal")
    tests = [
        "space.test_independent_vectors",
        "space.test_projection_perspective_literals",
        "space.test_raster_scale_quarter_octave",
    ]
    code, out = run(
        "independent-vectors",
        odin_test(None, "vectors", EVIDENCE / "vectors-test", tests),
        cwd=ROOT,
    )
    check_test_run(code, out, 3, True, "independent vectors")


def stage_mutations():
    mirror = EVIDENCE / "mirror"
    (mirror / "odin").mkdir(parents=True)
    shutil.copytree(ROOT / "odin" / "space", mirror / "odin" / "space")
    (mirror / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    shutil.copyfile(ROOT / "mise.toml", mirror / "mise.toml")
    for label, filename, anchor, replacement, test, diagnostics in MUTATIONS:
        rel = Path(PKG) / filename
        prod = ROOT / rel
        copied = mirror / rel
        original = prod.read_bytes()
        expect(sha256(copied) == sha256(prod), f"{label}: mirror copy differs before mutation")
        text = original.decode("utf-8")
        expect(text.count(anchor) == 1, f"{label}: mutation anchor is not unique in {filename}")
        qualified = f"space.{test}"
        binary = EVIDENCE / f"mut-{label}-test"
        # Baseline on the isolated copy.
        env = {"MISE_TRUSTED_CONFIG_PATHS": str(mirror)}
        code, out = run(
            f"{label}-baseline",
            odin_test(mirror, label, binary, [qualified]),
            cwd=mirror,
            env=env,
        )
        check_test_run(code, out, 1, True, f"{label} baseline")
        # Semantic mutation: must compile, run, and fail this named test
        # with the intended diagnostic (unrelated failures are rejected).
        try:
            copied.write_text(text.replace(anchor, replacement), encoding="utf-8")
            code, out = run(
                f"{label}-mutation",
                odin_test(mirror, label, binary, [qualified]),
                cwd=mirror,
                env=env,
            )
        finally:
            copied.write_bytes(original)
        check_test_run(code, out, 1, False, f"{label} mutation")
        expect(qualified in out, f"{label}: mutated run did not name {qualified}")
        expect(
            any(d in out for d in diagnostics),
            f"{label}: intended diagnostic missing ({diagnostics}): {out[-2000:]}",
        )
        # Restored copy passes again and matches production bytes exactly.
        code, out = run(
            f"{label}-restored",
            odin_test(mirror, label, binary, [qualified]),
            cwd=mirror,
            env=env,
        )
        check_test_run(code, out, 1, True, f"{label} restored")
        expect(sha256(copied) == sha256(prod), f"{label}: restored copy differs from production")


if __name__ == "__main__":
    sys.exit(main())
