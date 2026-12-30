#!/usr/bin/env python3
"""Executable controls for odin/space (design.md gate 4).

Usage: python -B odin/space/controls.py <fresh-evidence-directory>

Everything (logs, traces, binaries, isolated mutation mirror) is written
inside the one evidence directory. Stages:
  1. directed Quint runs (visibility/reuse/capture) with --backend rust,
     replayed through the real Odin replay runner;
  2. a tampered trace rejected with the intended st.issued field mismatch,
     a trace with a non-zero unused action field rejected, and a malformed
     trace rejected;
  3. independent vectors recomputed here in plain Python (camera basis,
     projection, ray, witness hit/depth, raster scale) and compared
     numerically against values emitted by an Odin harness built and run
     inside the evidence directory, plus the Odin vector tests;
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

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls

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
        "scr.graph[larger * total + smaller] = true",
        "scr.graph[smaller * total + larger] = true",
        "test_witness_paint_and_pick",
        ("witness paint must be [3 12]", "witness pick must be 12"),
    ),
    (
        "picking",
        "geometry.odin",
        "for pi := disp - 1; pi >= 0; pi -= 1 {",
        "for pi := 0; pi < disp; pi += 1 {",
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
    enabled = fault_controls.wanted("verify:space", [(name, Path(PKG) / file, old) for name, file, old, *_ in MUTATIONS])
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
        print(f"SPACE_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("SPACE_CONTROLS_OK" if enabled else "SPACE_CHECKS_OK")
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
    # Unused-field rejection: set a non-zero value in a field the operation
    # does not use (arg for hide/remove/show/focus and add/blur/cancel/
    # unlink, id for up); the replay runner must reject the action.
    trace = json.loads(src.read_text(encoding="utf-8"))
    states = trace["states"]

    def itf_str(value):
        if isinstance(value, dict) and "#str" in value:
            return value["#str"]
        return value

    def set_itf_int(value, n):
        if isinstance(value, bool):
            raise ControlError("action field unexpectedly boolean")
        if isinstance(value, int):
            return n
        if isinstance(value, dict) and set(value) == {"#bigint"}:
            return {"#bigint": str(n)}
        raise ControlError(f"unexpected action field encoding: {value!r}")

    chosen = None
    for idx in range(1, len(states)):
        if itf_str(states[idx].get("op")) in (
            "add", "remove", "hide", "show", "focus", "blur", "cancel", "unlink", "up",
        ):
            chosen = idx
            break
    expect(chosen is not None, "no trace step with an unused field found")
    row = states[chosen]
    field = "id" if itf_str(row.get("op")) == "up" else "arg"
    row[field] = set_itf_int(row[field], 7)
    unused = EVIDENCE / "unused-field.itf.json"
    unused.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-unused-field", [replay_bin, unused])
    expect(code != 0, "trace with non-zero unused field unexpectedly replayed")
    expect(
        f"step {chosen}" in out and "ACTION_REJECTED" in out,
        f"unused-field rejection missing step/kind: {out[-2000:]}",
    )


VECTOR_HARNESS = r'''
package main

import "core:fmt"
import "core:math"
import "core:os"
import space "../odin/space"

check_st :: proc(st: space.Status, msg: string) {
	if st != .Ok {
		fmt.eprintfln("vector harness failure: %s (%v)", msg, st)
		os.exit(1)
	}
}

main :: proc() {
	// Rotated perspective camera: projection and ray values.
	cam := space.Camera {
		projection = .Perspective,
		target = {10, -5, 3},
		yaw_deg = 30,
		pitch_deg = 20,
		distance = 800,
		fov_deg = 50,
		near = 10,
		far = 100000,
	}
	vp := space.Viewport{origin = {100, 50}, width = 1600, height = 1200}
	s: space.Scene
	scr: space.Scratch
	check_st(space.init(&s, context.allocator, 4, 0, cam, vp), "init rotated scene")
	check_st(space.scratch_init(&scr, context.allocator, 4, 0), "init rotated scratch")
	defer space.destroy(&s)
	defer space.scratch_destroy(&scr)
	p0, st0 := space.project(&s, {0, 0, 0})
	check_st(st0, "project origin")
	fmt.printfln("proj0_x %v", p0.x)
	fmt.printfln("proj0_y %v", p0.y)
	p1, st1 := space.project(&s, {100, -50, 25})
	check_st(st1, "project point")
	fmt.printfln("proj1_x %v", p1.x)
	fmt.printfln("proj1_y %v", p1.y)
	r, rst := space.ray(&s, {1234, 567})
	check_st(rst, "ray")
	fmt.printfln("ray_ox %v", r.origin.x)
	fmt.printfln("ray_oy %v", r.origin.y)
	fmt.printfln("ray_oz %v", r.origin.z)
	fmt.printfln("ray_dx %v", r.dir.x)
	fmt.printfln("ray_dy %v", r.dir.y)
	fmt.printfln("ray_dz %v", r.dir.z)

	// Overlap witness under orthographic projection.
	ocam := space.Camera {
		projection = .Orthographic,
		target = {},
		distance = 1000,
		fov_deg = 90,
		near = 10,
		far = 100000,
	}
	ovp := space.Viewport{width = 2000, height = 2000}
	ws: space.Scene
	wscr: space.Scratch
	check_st(space.init(&ws, context.allocator, 4, 0, ocam, ovp), "init witness scene")
	check_st(space.scratch_init(&wscr, context.allocator, 4, 0), "init witness scratch")
	defer space.destroy(&ws)
	defer space.scratch_destroy(&wscr)
	h3, st3 := space.add(&ws, space.Plane {
		centre = {80, 0, 20},
		orientation = {0, 0, 0, 1},
		width = 20,
		height = 20,
		scale = 1,
		visible = true,
	})
	check_st(st3, "add witness plane 3")
	ang := -math.atan2(f64(1), f64(2))
	q12 := space.Quat{0, math.sin(ang / 2), 0, math.cos(ang / 2)}
	h12, st12 := space.add(&ws, space.Plane {
		centre = {},
		orientation = q12,
		width = 100 * math.sqrt(f64(5)),
		height = 20,
		scale = 1,
		visible = true,
	})
	check_st(st12, "add witness plane 12")
	fr, fst := space.frame(&ws, &wscr)
	check_st(fst, "witness frame")
	fmt.printfln("paint0 %v", u64(fr.paint[0]))
	fmt.printfln("paint1 %v", u64(fr.paint[1]))
	for rec in fr.records {
		if rec.handle == h3 {
			fmt.printfln("depth3 %v", rec.centre_depth)
		}
		if rec.handle == h12 {
			fmt.printfln("depth12 %v", rec.centre_depth)
		}
	}
	pk, pst := space.pick(&ws, &wscr, {1080, 1000})
	check_st(pst, "witness pick")
	fmt.printfln("pick_handle %v", u64(pk.handle))
	fmt.printfln("pick_wx %v", pk.world.x)
	fmt.printfln("pick_wy %v", pk.world.y)
	fmt.printfln("pick_wz %v", pk.world.z)
	fmt.printfln("pick_lx %v", pk.local.x)
	fmt.printfln("pick_ly %v", pk.local.y)
	loc3, lst := space.to_local(&ws, h3, {1080, 1000})
	check_st(lst, "witness plane 3 local")
	fmt.printfln("loc3_x %v", loc3.x)
	fmt.printfln("loc3_y %v", loc3.y)

	// Raster scale for ortho ratio ~= 1.1 (robustly inside the 2^(1/4)
	// octave). The exact half-step tie is covered by the unit test.
	rs: space.Scene
	rscr: space.Scratch
	check_st(space.init(&rs, context.allocator, 2, 0, ocam, ovp), "init raster scene")
	check_st(space.scratch_init(&rscr, context.allocator, 2, 0), "init raster scratch")
	defer space.destroy(&rs)
	defer space.scratch_destroy(&rscr)
	hr, srt := space.add(&rs, space.Plane {
		centre = {},
		orientation = {0, 0, 0, 1},
		width = 20,
		height = 20,
		scale = 1.1,
		visible = true,
		billboard = true,
	})
	check_st(srt, "add raster plane")
	rfr, rfst := space.frame(&rs, &rscr)
	check_st(rfst, "raster frame")
	for rec in rfr.records {
		if rec.handle == hr {
			fmt.printfln("raster11 %v", rec.raster_scale)
		}
	}
}
'''


def stage_vectors():
    # Independent Python reference implementation of the design.md camera,
    # projection, ray and ray-plane formulas. Its numbers are compared
    # directly against values emitted by the Odin harness below, which is
    # built and run inside the evidence directory on an isolated mirror.
    def sub(a, b):
        return tuple(x - y for x, y in zip(a, b))

    def add(a, b):
        return tuple(x + y for x, y in zip(a, b))

    def scale(a, k):
        return tuple(x * k for x in a)

    def dot(a, b):
        return sum(x * y for x, y in zip(a, b))

    def cross(a, b):
        return (
            a[1] * b[2] - a[2] * b[1],
            a[2] * b[0] - a[0] * b[2],
            a[0] * b[1] - a[1] * b[0],
        )

    def unit(a):
        n = math.sqrt(dot(a, a))
        return scale(a, 1.0 / n)

    def basis(cam, vp):
        yaw = math.radians(cam["yaw_deg"])
        pitch = math.radians(cam["pitch_deg"])
        b = (math.cos(pitch) * math.sin(yaw), math.sin(pitch), math.cos(pitch) * math.cos(yaw))
        r = unit(cross((0.0, 1.0, 0.0), b))
        u = cross(b, r)
        e = add(cam["target"], scale(b, cam["distance"]))
        f = vp[2] / (2 * math.tan(math.radians(cam["fov_deg"]) / 2))
        m = (vp[0][0] + vp[1] / 2, vp[0][1] + vp[2] / 2)
        return b, r, u, e, f, m

    def ref_project(cam, vp, p):
        b, r, u, e, f, m = basis(cam, vp)
        v = sub(p, e)
        x, y, d = dot(v, r), dot(v, u), -dot(v, b)
        length = cam["distance"] if cam["projection"] == "Orthographic" else d
        return (m[0] + f * x / length, m[1] - f * y / length), d

    def ref_ray(cam, vp, client):
        b, r, u, e, f, m = basis(cam, vp)
        q = scale(sub(scale(r, client[0] - m[0]), scale(u, client[1] - m[1])), 1.0 / f)
        if cam["projection"] == "Orthographic":
            origin = add(sub(e, scale(b, cam["near"])), scale(q, cam["distance"]))
            return origin, scale(b, -1.0)
        return e, unit(sub(q, b))

    def quat_rotate(q, v):
        x2, y2, z2 = 2 * q[0], 2 * q[1], 2 * q[2]
        wx, wy, wz = q[3] * x2, q[3] * y2, q[3] * z2
        xx, xy, xz = q[0] * x2, q[0] * y2, q[0] * z2
        yy, yz, zz = q[1] * y2, q[1] * z2, q[2] * z2
        return (
            (1 - (yy + zz)) * v[0] + (xy - wz) * v[1] + (xz + wy) * v[2],
            (xy + wz) * v[0] + (1 - (xx + zz)) * v[1] + (yz - wx) * v[2],
            (xz - wy) * v[0] + (yz + wx) * v[1] + (1 - (xx + yy)) * v[2],
        )

    def ray_plane(origin, direction, centre, a_axis, c_axis, width, height):
        n = cross(a_axis, c_axis)
        t = dot(sub(centre, origin), n) / dot(direction, n)
        hit = add(origin, scale(direction, t))
        d = sub(hit, centre)
        local = (dot(d, a_axis) + width / 2, height / 2 - dot(d, c_axis))
        return hit, local

    def raster(v):
        return min(4.0, max(0.25, 2 ** (math.floor(4 * math.log2(v) + 0.5) / 4)))

    expect(abs(raster(1.1) - 2 ** 0.25) < 1e-12, "raster 1.1")
    expect(abs(raster(0.9) - 2 ** -0.25) < 1e-12, "raster 0.9")
    expect(raster(100) == 4.0 and raster(0.01) == 0.25, "raster clamps")
    # Exact tie: 4*log2(2^(-5/8)) == -2.5, half-up gives 2^(-1/2) where
    # half-away-from-zero would give 2^(-3/4).
    expect(abs(4 * math.log2(2 ** -0.625) + 2.5) < 1e-12, "raster tie is exact in f64")
    expect(abs(raster(2 ** -0.625) - 2 ** -0.5) < 1e-12, "raster half-up tie")

    cam = {
        "projection": "Perspective", "target": (10.0, -5.0, 3.0),
        "yaw_deg": 30.0, "pitch_deg": 20.0, "distance": 800.0,
        "fov_deg": 50.0, "near": 10.0, "far": 100000.0,
    }
    vp = ((100.0, 50.0), 1600.0, 1200.0)  # origin, width, height
    want = {}
    want["proj0"], _ = ref_project(cam, vp, (0.0, 0.0, 0.0))
    want["proj1"], _ = ref_project(cam, vp, (100.0, -50.0, 25.0))
    ro, rd = ref_ray(cam, vp, (1234.0, 567.0))
    want["ray_o"], want["ray_d"] = ro, rd

    ocam = {
        "projection": "Orthographic", "target": (0.0, 0.0, 0.0),
        "yaw_deg": 0.0, "pitch_deg": 0.0, "distance": 1000.0,
        "fov_deg": 90.0, "near": 10.0, "far": 100000.0,
    }
    ovp = ((0.0, 0.0), 2000.0, 2000.0)
    ang = -math.atan2(1.0, 2.0)
    q12 = (0.0, math.sin(ang / 2), 0.0, math.cos(ang / 2))
    a12 = quat_rotate(q12, (1.0, 0.0, 0.0))
    c12 = quat_rotate(q12, (0.0, 1.0, 0.0))
    wro, wrd = ref_ray(ocam, ovp, (1080.0, 1000.0))
    hit12, loc12 = ray_plane(wro, wrd, (0.0, 0.0, 0.0), a12, c12, 100 * math.sqrt(5), 20.0)
    hit3, loc3 = ray_plane(wro, wrd, (80.0, 0.0, 20.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0), 20.0, 20.0)
    _, d3 = ref_project(ocam, ovp, (80.0, 0.0, 20.0))
    _, d12 = ref_project(ocam, ovp, (0.0, 0.0, 0.0))
    want["hit12"], want["loc12"] = hit12, loc12
    want["loc3"], want["depth3"], want["depth12"] = loc3, d3, d12

    # Build and run the Odin harness on an isolated mirror in the evidence dir.
    vm = EVIDENCE / "vecmirror"
    (vm / "odin").mkdir(parents=True)
    shutil.copytree(ROOT / "odin" / "space", vm / "odin" / "space")
    (vm / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    shutil.copyfile(ROOT / "mise.toml", vm / "mise.toml")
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

    def close(key, expected, tol=1e-6):
        got = vals.get(key)
        expect(got is not None, f"harness did not emit {key}")
        limit = tol * max(1.0, abs(expected))
        expect(abs(got - expected) <= limit,
               f"vector mismatch {key}: odin {got} python {expected}")

    close("proj0_x", want["proj0"][0])
    close("proj0_y", want["proj0"][1])
    close("proj1_x", want["proj1"][0])
    close("proj1_y", want["proj1"][1])
    for axis, component in zip("xyz", want["ray_o"]):
        close(f"ray_o{axis}", component)
    for axis, component in zip("xyz", want["ray_d"]):
        close(f"ray_d{axis}", component)
    expect(vals.get("paint0") == 1.0 and vals.get("paint1") == 2.0,
           f"harness witness paint mismatch: {vals.get('paint0')} {vals.get('paint1')}")
    close("depth3", want["depth3"])
    close("depth12", want["depth12"])
    expect(vals.get("pick_handle") == 2.0, "harness witness pick must be plane 12")
    for axis, component in zip("xyz", want["hit12"]):
        close(f"pick_w{axis}", component)
    close("pick_lx", want["loc12"][0])
    close("pick_ly", want["loc12"][1])
    close("loc3_x", want["loc3"][0])
    close("loc3_y", want["loc3"][1])
    close("raster11", raster(1.1), tol=1e-9)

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
