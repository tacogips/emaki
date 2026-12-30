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

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls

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
    # Keep the relative Gekko alias pointing at the mirror's vendor mount.
    def skip_vendor(directory, names):
        skipped = ignore(directory, names)
        if Path(directory) == ROOT / "odin":
            skipped.add("gekko")
        return skipped
    shutil.copytree(ROOT / "odin", mirror / "odin", ignore=skip_vendor)
    (mirror / "odin/gekko").symlink_to(os.readlink(ROOT / "odin/gekko"), target_is_directory=True)
    (mirror / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    shutil.copyfile(ROOT / "mise.toml", mirror / "mise.toml")
    return mirror


def main():
    global EVIDENCE
    enabled = fault_controls.wanted("verify:space", [("left-inset", Path(PKG) / MUTATION[0], MUTATION[1])])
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
        if enabled:
            stage_mutations()
    except ControlError as exc:
        print(f"SPACE_EDITOR_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("SPACE_EDITOR_CONTROLS_OK" if enabled else "SPACE_EDITOR_CHECKS_OK")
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

    # Unused action fields must be zero: bump arg on a focus step
    # (focus takes arg 0) and require rejection at exactly that
    # step with ACTION_REJECTED, not just any non-zero exit.
    src = EVIDENCE / "quint" / "focusTest.itf.json"
    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, st_row in enumerate(trace["states"]):
        op = st_row.get("op")
        if isinstance(op, dict):
            op = op.get("#bigint", op)
        if op == "focus":
            st_row["arg"] = bump_int(st_row["arg"])
            hit_step = step_idx
            break
    expect(hit_step >= 0, "focusTest trace has no focus step to tamper")
    unused = EVIDENCE / "tampered-unused.itf.json"
    unused.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-unused", [replay_bin, unused])
    expect(code != 0, "non-zero unused arg on focus step unexpectedly replayed")
    expect(
        f"step {hit_step} action focus kind ACTION_REJECTED" in out,
        f"unused-arg rejection missing intended step/kind: {out[-2000:]}",
    )

    # Repeated init: duplicate the init state as the second step.
    # Step 1 is an init action the implementation must reject.
    trace = json.loads(src.read_text(encoding="utf-8"))
    trace["states"].insert(1, json.loads(json.dumps(trace["states"][0])))
    repeated = EVIDENCE / "repeated-init.itf.json"
    repeated.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-repeated-init", [replay_bin, repeated])
    expect(code != 0, "repeated init unexpectedly replayed")
    expect(
        "step 1 action init kind ACTION_REJECTED" in out,
        f"repeated-init rejection missing intended step/kind: {out[-2000:]}",
    )

    # Empty trace: no states at all. The driver reports BAD_TRACE
    # at step 0 before any action is applied.
    empty = EVIDENCE / "empty.itf.json"
    empty.write_text(json.dumps({"states": []}), encoding="utf-8")
    code, out = run("replay-empty", [replay_bin, empty])
    expect(code != 0, "empty trace unexpectedly replayed")
    expect(
        "step 0 action - kind BAD_TRACE" in out,
        f"empty-trace rejection missing intended step/kind: {out[-2000:]}",
    )


VECTOR_HARNESS = r'''
package main

import "core:fmt"
import "core:math"
import "core:os"
import se "../odin/space_editor"
import space "../odin/space"
import re "../odin/rich_editor"
import rc "../odin/rich_commands"
import typography "../odin/typography"

check_st :: proc(st: se.Status, msg: string) {
	if st != .Ok {
		fmt.eprintfln("vector harness failure: %s (%v)", msg, st)
		os.exit(1)
	}
}

emit :: proc(name: string, v: f64) {
	fmt.printfln("%s %.10f", name, v)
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
		emit(fmt.tprintf("%s_x", names[i]), got.x)
		emit(fmt.tprintf("%s_y", names[i]), got.y)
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

	// Tilted perspective quad: extrema land on opposite corners.
	tq := space.Quat{0.1, 0.2, 0.3, 0.9}
	tql := math.sqrt(tq.x * tq.x + tq.y * tq.y + tq.z * tq.z + tq.w * tq.w)
	tq = space.Quat{tq.x / tql, tq.y / tql, tq.z / tql, tq.w / tql}
	tilt_plane := plane
	tilt_plane.billboard = false
	tilt_plane.orientation = tq
	tkey, tst3 := se.add(&h, tilt_plane, body, "tiltq", false)
	check_st(tst3, "add tilted perspective plane")
	tnames := [4]string{"tilt_tl", "tilt_tr", "tilt_br", "tilt_bl"}
	for i in 0 ..< 4 {
		got, gst := se.client_point(&h, tkey, corners[i])
		check_st(gst, "tilted perspective corner")
		emit(fmt.tprintf("%s_x", tnames[i]), got.x)
		emit(fmt.tprintf("%s_y", tnames[i]), got.y)
	}

	// Tilted perspective IME quad through frame + ime_bounds: the
	// production quad_of path, not just client_point. Emit each
	// quad corner and the panel rectangle corner recovered from
	// it, so the Python oracle can re-project all four corners
	// independently and compare corners and extrema.
	recs: [4]space.Plane_Record
	paints: [4]space.Handle
	spans: [4]space.Connector_Span
	works: [4]se.Work_Item
	fr, fst3 := se.frame(&h, recs[:], paints[:], spans[:], works[:])
	check_st(fst3, "tilted frame")
	quad, qst := se.ime_bounds(&h, tkey, fr.token, rc.UTF16_Range{0, 5})
	check_st(qst, "tilted ime_bounds")
	qcorners := [4]space.Vec2{quad.tl, quad.tr, quad.br, quad.bl}
	qnames := [4]string{"tl", "tr", "br", "bl"}
	for i in 0 ..< 4 {
		emit(fmt.tprintf("tq_%s_x", qnames[i]), qcorners[i].x)
		emit(fmt.tprintf("tq_%s_y", qnames[i]), qcorners[i].y)
		rect_pt, qrst := se.panel_point(&h, tkey, qcorners[i])
		check_st(qrst, "tilted quad panel_point")
		emit(fmt.tprintf("tq_rect_%s_x", qnames[i]), rect_pt.x)
		emit(fmt.tprintf("tq_rect_%s_y", qnames[i]), rect_pt.y)
	}
	emit("tq_min_x", quad.min.x)
	emit("tq_min_y", quad.min.y)
	emit("tq_max_x", quad.max.x)
	emit("tq_max_y", quad.max.y)
}
'''


def quat4(q):
    x, y, z, w = q
    n = math.sqrt(x * x + y * y + z * z + w * w)
    x, y, z, w = x / n, y / n, z / n, w / n
    return [
        [1 - 2 * (y * y + z * z), 2 * (xy := x * y) - 2 * z * w, 2 * (x * z + y * w), 0],
        [2 * (xy + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w), 0],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y), 0],
        [0, 0, 0, 1],
    ]


def mat4_vec(m, v):
    return [sum(m[i][j] * v[j] for j in range(4)) for i in range(4)]


def plane_world(panel, body, plane):
    # Homogeneous plane transform: panel point -> plane-local ->
    # scaled offset about the plane centre -> quaternion rotation
    # -> world translation. Body is (left, top, right, bottom, units).
    lx = panel[0] * body[4] + body[0]
    ly = panel[1] * body[4] + body[1]
    off = ((lx - plane["w"] / 2) * plane["s"], (plane["h"] / 2 - ly) * plane["s"], 0.0, 1.0)
    rot = mat4_vec(quat4(plane["q"]), off)
    c = plane["c"]
    return (rot[0] + c[0], rot[1] + c[1], rot[2] + c[2])


def project_h(world, vw, vh, origin, dist, perspective):
    # Homogeneous projection at yaw/pitch 0, target origin: the
    # perspective matrix carries w = dist - z, the orthographic
    # matrix w = 1 with the world scaled by 1/dist. Divide by w.
    focal = vh / (2 * math.tan(math.radians(90) / 2))
    x, y, z = world
    if perspective:
        clip = mat4_vec(
            [[focal, 0, 0, 0], [0, focal, 0, 0], [0, 0, 1, 0], [0, 0, -1, dist]],
            [x, y, z, 1],
        )
    else:
        clip = mat4_vec(
            [[focal / dist, 0, 0, 0], [0, focal / dist, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]],
            [x, y, z, 1],
        )
    cw = clip[3]
    expect(abs(cw) > 0, "homogeneous w must be non-zero")
    return (origin[0] + vw / 2 + clip[0] / cw, origin[1] + vh / 2 - clip[1] / cw)


def stage_vectors():
    # Every witness below is computed independently here with
    # homogeneous 4x4 matrices (plane transform, then projection
    # with homogeneous divide), never copied from the harness.
    focal = 600 / (2 * math.tan(math.radians(90) / 2))
    expect(abs(focal - 300) < 1e-9, "focal must be 300")
    body = (10.0, 6.0, 10.0, 6.0, 1.5)
    base_plane = {"c": (0.0, 0.0, 0.0), "w": 200.0, "h": 120.0, "s": 2.0, "q": (0, 0, 0, 1)}

    def panel_from_client(client, vw, vh, origin, dist):
        # Inverse of the orthographic homogeneous projection for an
        # identity-orientation plane, then the inverse body map.
        f = vh / (2 * math.tan(math.radians(90) / 2))
        wx = (client[0] - origin[0] - vw / 2) * dist / f
        wy = -(client[1] - origin[1] - vh / 2) * dist / f
        lx = wx / base_plane["s"] + base_plane["w"] / 2
        ly = base_plane["h"] / 2 - wy / base_plane["s"]
        return ((lx - body[0]) / body[4], (ly - body[1]) / body[4])

    pp = panel_from_client((330, 260), 800, 600, (50, 20), 300)
    out = panel_from_client((190, 260), 800, 600, (50, 20), 300)
    cp = project_h(plane_world((20, 16), body, base_plane), 800, 600, (50, 20), 300, False)
    rz = project_h(plane_world((20, 16), body, base_plane), 800, 1200, (50, 20), 300, False)
    s2 = math.sqrt(0.5)
    rot_plane = dict(base_plane, q=(0, 0, s2, s2))
    corners = [(20, 16), (30, 16), (30, 20), (20, 20)]
    corner_names = ["tl", "tr", "br", "bl"]
    want = {
        "pp_x": pp[0], "pp_y": pp[1],
        "cp_x": cp[0], "cp_y": cp[1],
        "out_x": out[0], "out_y": out[1],
        "rz_x": rz[0], "rz_y": rz[1],
        "persp_x": project_h(
            plane_world((20, 16), body, dict(base_plane, c=(0.0, 0.0, 100.0))),
            800, 600, (50, 20), 300, True,
        )[0],
        "persp_y": project_h(
            plane_world((20, 16), body, dict(base_plane, c=(0.0, 0.0, 100.0))),
            800, 600, (50, 20), 300, True,
        )[1],
    }
    for name, corner in zip(corner_names, corners):
        got = project_h(plane_world(corner, body, rot_plane), 800, 600, (50, 20), 300, False)
        want[f"rot_{name}_x"], want[f"rot_{name}_y"] = got
    tilt_plane = dict(base_plane, q=(0.1, 0.2, 0.3, 0.9))
    tilt_corners = []
    for name, corner in zip(corner_names, corners):
        got = project_h(plane_world(corner, body, tilt_plane), 800, 600, (50, 20), 300, True)
        want[f"tilt_{name}_x"], want[f"tilt_{name}_y"] = got
        tilt_corners.append(got)
    # The tilted perspective quad's extrema sit on opposite
    # corners (min-x TL, max-x BR, min-y TR, max-y BL), so a
    # two-corner TL/BR shortcut cannot reproduce its bounds.
    xs = [c[0] for c in tilt_corners]
    ys = [c[1] for c in tilt_corners]
    expect(xs.index(min(xs)) == 0 and xs.index(max(xs)) == 2, "tilt quad x extrema on opposite corners")
    expect(ys.index(min(ys)) == 1 and ys.index(max(ys)) == 3, "tilt quad y extrema on opposite corners")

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

    # Tilted perspective IME quad: the harness emitted the
    # production quad_of corners plus the panel rectangle corner
    # each came from. Re-project every panel corner through the
    # independent homogeneous transform and compare all four
    # client corners, then compare quad min/max against the
    # four-corner extrema (and prove a TL/BR two-corner shortcut
    # could not reproduce those extrema on this quad).
    projected = []
    for name in corner_names:
        rx = vals.get(f"tq_rect_{name}_x")
        ry = vals.get(f"tq_rect_{name}_y")
        expect(rx is not None and ry is not None, f"harness did not emit tq_rect_{name}")
        exp_pt = project_h(plane_world((rx, ry), body, tilt_plane), 800, 600, (50, 20), 300, True)
        projected.append(exp_pt)
        for axis, suffix in ((0, "x"), (1, "y")):
            got = vals.get(f"tq_{name}_{suffix}")
            expect(got is not None, f"harness did not emit tq_{name}_{suffix}")
            expect(abs(got - exp_pt[axis]) <= 1e-7 * max(1.0, abs(exp_pt[axis])),
                   f"tilted ime quad mismatch tq_{name}_{suffix}: odin {got} python {exp_pt[axis]}")
    # The recovered panel corners must form the axis-aligned
    # rectangle ime_bounds started from; a wrong tr/bl from a
    # shortcut quad would break that alignment even though it
    # round-trips through panel_point/client_point.
    rects = [(vals[f"tq_rect_{n}_x"], vals[f"tq_rect_{n}_y"]) for n in corner_names]
    def _close(a, b):
        return abs(a - b) <= 1e-6 * max(1.0, abs(a), abs(b))
    expect(_close(rects[0][0], rects[3][0]) and _close(rects[1][0], rects[2][0]), "tilted ime panel rect left/right edges aligned")
    expect(_close(rects[0][1], rects[1][1]) and _close(rects[2][1], rects[3][1]), "tilted ime panel rect top/bottom edges aligned")
    expect(rects[1][0] > rects[0][0] and rects[3][1] > rects[0][1], "tilted ime panel rect has positive width/height")
    true_min = (min(p[0] for p in projected), min(p[1] for p in projected))
    true_max = (max(p[0] for p in projected), max(p[1] for p in projected))
    shortcut_min = (min(projected[0][0], projected[2][0]), min(projected[0][1], projected[2][1]))
    shortcut_max = (max(projected[0][0], projected[2][0]), max(projected[0][1], projected[2][1]))
    expect(
        abs(true_min[0] - shortcut_min[0]) > 1e-7 or abs(true_min[1] - shortcut_min[1]) > 1e-7
        or abs(true_max[0] - shortcut_max[0]) > 1e-7 or abs(true_max[1] - shortcut_max[1]) > 1e-7,
        "tilted ime quad extrema coincide with the TL/BR shortcut; harness cannot detect it",
    )
    for label, got_key, exp_val in (
        ("tq_min_x", "tq_min_x", true_min[0]),
        ("tq_min_y", "tq_min_y", true_min[1]),
        ("tq_max_x", "tq_max_x", true_max[0]),
        ("tq_max_y", "tq_max_y", true_max[1]),
    ):
        got = vals.get(got_key)
        expect(got is not None, f"harness did not emit {got_key}")
        expect(abs(got - exp_val) <= 1e-7 * max(1.0, abs(exp_val)),
               f"tilted ime quad extrema mismatch {label}: odin {got} python {exp_val}")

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
    mirror = make_mirror("mirror")
    (mirror / "tests").symlink_to(ROOT / "tests", target_is_directory=True)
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
