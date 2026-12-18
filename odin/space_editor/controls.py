#!/usr/bin/env python3
"""Executable controls for odin/space_editor (design.md gate 4).

Usage: python -B odin/space_editor/controls.py <fresh-evidence-directory>

Everything (logs, traces, binaries, isolated mirrors) is written inside
the one evidence directory. Stages:
  1. directed Quint runs (reuse/focus/restore) with --backend rust,
     replayed through the real Odin replay runner;
  2. tampered traces rejected at their intended fields (st.marked and
     st.epoch), plus a malformed trace;
  3. independent numerical witnesses from design.md recomputed here and
     compared against values emitted by an Odin harness built on an
     isolated mirror, plus the directed Odin tests (coordinate witness,
     allocation sweep, busy teardown);
  4. baseline / semantic-mutation (omitted left inset) / restored runs of
     the coordinate witness on an isolated mirror.
Prints SPACE_EDITOR_CONTROLS_OK only after every stage passes.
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
PKG = "odin/space_editor"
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


def odin_test(name, binary, test_names, cwd, env=None):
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


MUTATION = (
    "space_editor.odin",
    "local_x := panel.x * b.body.units + b.body.left",
    "local_x := panel.x * b.body.units",
    "space_editor.test_coordinate_witness",
    ("left inset witness client must be 330",),
)


def make_mirror(name):
    mirror = EVIDENCE / name
    ignore = shutil.ignore_patterns("__pycache__", "*.pyc")
    shutil.copytree(ROOT / "odin", mirror / "odin", ignore=ignore)
    (mirror / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    shutil.copyfile(ROOT / "mise.toml", mirror / "mise.toml")
    return mirror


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
        print(f"SPACE_EDITOR_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("SPACE_EDITOR_CONTROLS_OK")
    return 0


def stage_quint_and_replay():
    trace_dir = EVIDENCE / "quint"
    trace_dir.mkdir()
    code, out = run(
        "quint-directed",
        [
            "mise", "exec", "--", "quint", "test", f"{PKG}/editor.qnt",
            "--match", "Test$", "--backend", "rust", "--seed=12345",
            "--out-itf", str(trace_dir / "{test}.itf.json"),
        ],
    )
    expect(code == 0, f"directed quint test failed: {out[-2000:]}")
    traces = sorted(trace_dir.glob("*.itf.json"))
    names = {t.name for t in traces}
    expect(
        names == {"reuseTest.itf.json", "focusTest.itf.json", "restoreTest.itf.json"},
        f"unexpected directed traces: {sorted(names)}",
    )
    replay_bin = EVIDENCE / "space-editor-replay"
    code, out = run(
        "replay-build",
        ["mise", "exec", "--", "odin", "build", f"{PKG}/replay", "-vet", f"-out:{replay_bin}"],
    )
    expect(code == 0, f"replay build failed: {out[-2000:]}")
    for trace in traces:
        code, out = run(f"replay-{trace.stem}", [replay_bin, trace])
        expect(code == 0, f"replay of {trace.name} failed: {out[-2000:]}")
        expect("Replayed 1 traces" in out, f"replay of {trace.name} did not report one trace")
    code, out = run("replay-all", [replay_bin, *[str(t) for t in traces]])
    expect(code == 0, f"combined replay failed: {out[-2000:]}")
    expect("Replayed 3 traces" in out, "combined replay did not report three traces")


def bump_int(value):
    if isinstance(value, bool):
        raise ControlError("field unexpectedly boolean")
    if isinstance(value, int):
        return value + 1
    if isinstance(value, dict) and set(value) == {"#bigint"}:
        return {"#bigint": str(int(value["#bigint"]) + 1)}
    raise ControlError(f"unexpected int encoding: {value!r}")


def stage_tamper():
    replay_bin = EVIDENCE / "space-editor-replay"

    def tamper(src_name, field, label):
        src = EVIDENCE / "quint" / src_name
        trace = json.loads(src.read_text(encoding="utf-8"))
        states = trace["states"]
        last = states[-1]
        last["st"][field] = bump_int(last["st"][field])
        tampered = EVIDENCE / f"tampered-{label}.itf.json"
        tampered.write_text(json.dumps(trace), encoding="utf-8")
        code, out = run(f"replay-tampered-{label}", [replay_bin, tampered])
        expect(code != 0, f"tampered {field} trace unexpectedly replayed")
        expect(
            f"step {len(states) - 1}" in out and "STATE_MISMATCH" in out,
            f"tamper mismatch missing step/kind for {field}: {out[-2000:]}",
        )
        expect(f"field st.{field}:" in out, f"tamper field mismatch missing for {field}: {out[-2000:]}")

    tamper("focusTest.itf.json", "marked", "marked")
    tamper("reuseTest.itf.json", "epoch", "epoch")

    malformed = EVIDENCE / "malformed.itf.json"
    malformed.write_text("{ not json", encoding="utf-8")
    code, out = run("replay-malformed", [replay_bin, malformed])
    expect(code != 0, "malformed trace unexpectedly replayed")


VECTOR_HARNESS = r'''
package main

import "core:fmt"
import "core:math"
import "core:os"
import se "../odin/space_editor"
import space "../odin/space"
import re "../odin/rich_editor"
import typography "../odin/typography"

check_st :: proc(st: se.Status, msg: string) {
	if st != .Ok {
		fmt.eprintfln("vector harness failure: %s (%v)", msg, st)
		os.exit(1)
	}
}

emit :: proc(name: string, v: f64) {
	fmt.printfln("%s %v", name, v)
}

main :: proc() {
	font, fst := typography.named_font("Helvetica")
	if fst != .Ok {
		os.exit(1)
	}
	style := re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	cam := space.Camera{projection = .Orthographic, target = {}, distance = 300, fov_deg = 90, near = 10, far = 100000}
	vp := space.Viewport{origin = {50, 20}, width = 800, height = 600}
	h: se.Host
	check_st(se.init(&h, context.allocator, se.Capacities{planes = 4, links = 0, spans = 4}, cam, vp, style), "init witness host")
	defer se.close(&h)
	body := se.Body{left = 10, top = 6, right = 10, bottom = 6, units = 1.5}
	plane := space.Plane{centre = {}, orientation = {0, 0, 0, 1}, width = 200, height = 120, scale = 2, visible = true, billboard = true}
	key, ast := se.add(&h, plane, body, "hello", false)
	check_st(ast, "add witness plane")
	p, pst := se.panel_point(&h, key, space.Vec2{330, 260})
	check_st(pst, "panel witness")
	emit("pp_x", p.x)
	emit("pp_y", p.y)
	c, cst := se.client_point(&h, key, space.Vec2{20, 16})
	check_st(cst, "client witness")
	emit("cp_x", c.x)
	emit("cp_y", c.y)
	out_p, ost := se.panel_point(&h, key, space.Vec2{190, 260})
	check_st(ost, "outside witness")
	emit("out_x", out_p.x)
	emit("out_y", out_p.y)
	check_st(se.resize(&h, space.Viewport{origin = {50, 20}, width = 800, height = 1200}), "resize witness")
	c2, c2st := se.client_point(&h, key, space.Vec2{20, 16})
	check_st(c2st, "resized witness")
	emit("rz_x", c2.x)
	emit("rz_y", c2.y)
	check_st(se.resize(&h, vp), "restore viewport")

	s2 := math.sqrt(0.5)
	rot_plane := plane
	rot_plane.billboard = false
	rot_plane.orientation = {0, 0, s2, s2}
	rkey, rst := se.add(&h, rot_plane, body, "rot", false)
	check_st(rst, "add rotated plane")
	names := [4]string{"rot_tl", "rot_tr", "rot_br", "rot_bl"}
	corners := [4]space.Vec2{{20, 16}, {30, 16}, {30, 20}, {20, 20}}
	for i in 0 ..< 4 {
		got, gst := se.client_point(&h, rkey, corners[i])
		check_st(gst, "rotated corner")
		emit(names[i] + "_x", got.x)
		emit(names[i] + "_y", got.y)
	}

	pcam := cam
	pcam.projection = .Perspective
	check_st(se.set_camera(&h, pcam), "perspective camera")
	persp_plane := plane
	persp_plane.centre = {0, 0, 100}
	pkey, pst2 := se.add(&h, persp_plane, body, "per", false)
	check_st(pst2, "add perspective plane")
	pc, pcst := se.client_point(&h, pkey, space.Vec2{20, 16})
	check_st(pcst, "perspective witness")
	emit("persp_x", pc.x)
	emit("persp_y", pc.y)
}
'''


def stage_vectors():
    # Independent witnesses from design.md (verified analytically in the
    # design review). The orthographic case is recomputed arithmetically
    # here: F=300, midpoint (450,320), client (330,260) -> local (40,30)
    # -> panel ((40-10)/1.5, (30-6)/1.5) = (20,16).
    focal = 600 / (2 * math.tan(math.radians(90) / 2))
    expect(abs(focal - 300) < 1e-9, "focal must be 300")
    expect(abs((330 - 450) + 100 - 40) < 1e-12, "local x derivation")
    expect(abs((40 - 10) / 1.5 - 20) < 1e-12, "panel x derivation")
    expect(abs((30 - 6) / 1.5 - 16) < 1e-12, "panel y derivation")

    want = {
        "pp_x": 20.0, "pp_y": 16.0,
        "cp_x": 330.0, "cp_y": 260.0,
        "out_x": -80.0 / 3, "out_y": 16.0,
        "rz_x": 210.0, "rz_y": 500.0,
        "rot_tl_x": 390.0, "rot_tl_y": 440.0,
        "rot_tr_x": 390.0, "rot_tr_y": 410.0,
        "rot_br_x": 402.0, "rot_br_y": 410.0,
        "rot_bl_x": 402.0, "rot_bl_y": 440.0,
        "persp_x": 270.0, "persp_y": 230.0,
    }

    vm = make_mirror("vecmirror")
    hdir = vm / "vectors"
    hdir.mkdir()
    (hdir / "main.odin").write_text(VECTOR_HARNESS, encoding="utf-8")
    code, out = run(
        "vectors-harness",
        ["mise", "exec", "--", "odin", "run", "vectors", "-vet", "-o:none",
         f"-out:{EVIDENCE / 'vectors-harness-bin'}"],
        cwd=vm,
        env={"MISE_TRUSTED_CONFIG_PATHS": str(vm)},
    )
    expect(code == 0, f"vector harness failed: {out[-2000:]}")
    vals = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 2:
            try:
                vals[parts[0]] = float(parts[1])
            except ValueError:
                pass

    for key, expected in want.items():
        got = vals.get(key)
        expect(got is not None, f"harness did not emit {key}")
        expect(abs(got - expected) <= 1e-7 * max(1.0, abs(expected)),
               f"vector mismatch {key}: odin {got} python {expected}")

    tests = [
        "space_editor.test_coordinate_witness",
        "space_editor.test_allocation_sweep",
        "space_editor.test_busy_teardown",
    ]
    code, out = run(
        "directed-tests",
        odin_test("directed", EVIDENCE / "directed-test", tests, ROOT),
        cwd=ROOT,
    )
    check_test_run(code, out, 3, True, "directed tests")


def stage_mutations():
    filename, anchor, replacement, test, diagnostics = MUTATION
    mirror = EVIDENCE / "mirror"
    ignore = shutil.ignore_patterns("__pycache__", "*.pyc")
    shutil.copytree(ROOT / "odin", mirror / "odin", ignore=ignore)
    (mirror / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    shutil.copyfile(ROOT / "mise.toml", mirror / "mise.toml")
    env = {"MISE_TRUSTED_CONFIG_PATHS": str(mirror)}
    rel = Path(PKG) / filename
    prod = ROOT / rel
    copied = mirror / rel
    original = prod.read_bytes()
    expect(sha256(copied) == sha256(prod), "mirror copy differs before mutation")
    text = original.decode("utf-8")
    expect(text.count(anchor) == 1, f"mutation anchor is not unique in {filename}")
    binary = EVIDENCE / "mut-left-inset-test"

    code, out = run(
        "mutation-baseline",
        odin_test("mutation-baseline", binary, [test], mirror),
        cwd=mirror, env=env,
    )
    check_test_run(code, out, 1, True, "mutation baseline")

    try:
        copied.write_text(text.replace(anchor, replacement), encoding="utf-8")
        code, out = run(
            "mutation-left-inset",
            odin_test("mutation-left-inset", binary, [test], mirror),
            cwd=mirror, env=env,
        )
    finally:
        copied.write_bytes(original)
    check_test_run(code, out, 1, False, "left inset mutation")
    expect(test in out, f"mutated run did not name {test}")
    expect(
        any(d in out for d in diagnostics),
        f"intended diagnostic missing ({diagnostics}): {out[-2000:]}",
    )

    code, out = run(
        "mutation-restored",
        odin_test("mutation-restored", binary, [test], mirror),
        cwd=mirror, env=env,
    )
    check_test_run(code, out, 1, True, "mutation restored")
    expect(sha256(copied) == sha256(prod), "restored copy differs from production")


if __name__ == "__main__":
    sys.exit(main())
