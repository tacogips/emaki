#!/usr/bin/env python3
"""Executable controls for odin/space_paint.

Usage: python -B odin/space_paint/controls.py <fresh-evidence-directory>

Stages: directed Quint runs replayed through the Odin replay;
tampered traces rejected at their intended fields; independent
vectors plus GPU failure modes on an isolated mirror; baseline,
left-inset mutation and restored body-edge runs. Full subprocess
logs are preserved in the evidence directory. Prints
SPACE_PAINT_CONTROLS_OK only after every stage passes.
"""

import json
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls

ROOT = Path(__file__).resolve().parents[2]
PKG = "odin/space_paint"
EVIDENCE: Path


class ControlError(RuntimeError):
    pass


def expect(cond, msg):
    if not cond:
        raise ControlError(msg)


def run(name, cmd, cwd=None, env=None):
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
    (EVIDENCE / (name + ".log")).write_text(text, encoding="utf-8")
    print(f"stage {name}: exit={code} (log {name}.log)", flush=True)
    return code, out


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


def bump_int(value):
    if isinstance(value, bool):
        raise ControlError("field unexpectedly boolean")
    if isinstance(value, int):
        return value + 1
    if isinstance(value, dict) and set(value) == {"#bigint"}:
        return {"#bigint": str(int(value["#bigint"]) + 1)}
    raise ControlError(f"unexpected int encoding: {value!r}")


def as_int(value):
    if isinstance(value, int) and not isinstance(value, bool):
        return value
    if isinstance(value, dict) and set(value) == {"#bigint"}:
        return int(value["#bigint"])
    return None


def main():
    global EVIDENCE
    enabled = fault_controls.wanted("verify:space", [("bodyedge", Path(PKG) / "geometry.odin", BODY_EDGE_MUTATION)])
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
        stage_mutations(enabled)
    except ControlError as exc:
        print(f"SPACE_PAINT_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("SPACE_PAINT_CONTROLS_OK" if enabled else "SPACE_PAINT_CHECKS_OK")
    return 0


def stage_quint_and_replay():
    trace_dir = EVIDENCE / "quint"
    trace_dir.mkdir()
    code, out = run(
        "quint-directed",
        [
            "mise", "exec", "--", "quint", "test", f"{PKG}/paint.qnt",
            "--match", "Test$", "--backend", "rust", "--seed=12345",
            "--out-itf", str(trace_dir / "{test}.itf.json"),
        ],
    )
    expect(code == 0, f"directed quint test failed: {out[-2000:]}")
    traces = sorted(trace_dir.glob("*.itf.json"))
    names = {t.name for t in traces}
    expect(names == {"reverseTest.itf.json", "cancelTest.itf.json"},
           f"unexpected directed traces: {sorted(names)}")
    replay_bin = EVIDENCE / "space-paint-replay"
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
    expect("Replayed 2 traces" in out, "combined replay did not report two traces")


def stage_tamper():
    replay_bin = EVIDENCE / "space-paint-replay"
    src = EVIDENCE / "quint" / "reverseTest.itf.json"
    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        pins = row.get("pins")
        if isinstance(pins, list) and len(pins) == 2:
            serial = as_int(pins[1].get("serial")) if isinstance(pins[1], dict) else None
            if serial is not None and serial > 0:
                pins[1]["serial"] = bump_int(pins[1]["serial"])
                hit_step = step_idx
                break
    expect(hit_step >= 0, "reverseTest has no live pins[1] row to tamper")
    tampered = EVIDENCE / "tampered-pins.itf.json"
    tampered.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-pins", [replay_bin, tampered])
    expect(code != 0, "tampered pins[1].serial trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"tamper mismatch missing step/kind: {out[-2000:]}")
    expect("pins[1].serial" in out, f"tamper field missing: {out[-2000:]}")

    malformed = EVIDENCE / "malformed.itf.json"
    malformed.write_text("{ not json", encoding="utf-8")
    code, out = run("replay-malformed", [replay_bin, malformed])
    expect(code != 0, "malformed trace unexpectedly replayed")

    empty = EVIDENCE / "empty.itf.json"
    empty.write_text(json.dumps({"states": []}), encoding="utf-8")
    code, out = run("replay-empty", [replay_bin, empty])
    expect(code != 0, "empty trace unexpectedly replayed")
    expect("step 0" in out and "BAD_TRACE" in out,
           f"empty-trace rejection missing intended step/kind: {out[-2000:]}")

    src_trace = json.loads(src.read_text(encoding="utf-8"))
    src_trace["states"].insert(1, json.loads(json.dumps(src_trace["states"][0])))
    repeated = EVIDENCE / "repeated-init.itf.json"
    repeated.write_text(json.dumps(src_trace), encoding="utf-8")
    code, out = run("replay-repeated-init", [replay_bin, repeated])
    expect(code != 0, "repeated init unexpectedly replayed")
    expect("step 1 action init kind ACTION_REJECTED" in out,
           f"repeated-init rejection missing intended step/kind: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        if row.get("op") == "encode":
            row["dimArg"] = bump_int(row["dimArg"])
            hit_step = step_idx
            break
    expect(hit_step >= 0, "reverseTest has no encode step to tamper")
    unused = EVIDENCE / "tampered-unused.itf.json"
    unused.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-unused", [replay_bin, unused])
    expect(code != 0, "non-zero dimArg on encode unexpectedly replayed")
    expect(f"step {hit_step} action encode kind ACTION_REJECTED" in out,
           f"unused-field rejection missing intended step/kind: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        pins = row.get("pins")
        if isinstance(pins, list) and len(pins) == 2 and isinstance(pins[0], dict):
            serial = as_int(pins[0].get("serial"))
            dim_val = as_int(pins[0].get("dim"))
            if serial is not None and serial > 0 and dim_val is not None:
                repl = 1 if dim_val != 1 else 2
                orig = pins[0]["dim"]
                pins[0]["dim"] = {"#bigint": str(repl)} if isinstance(orig, dict) else repl
                hit_step = step_idx
                break
    expect(hit_step >= 0, "reverseTest has no live pins[0] row to tamper")
    tampered_dim = EVIDENCE / "tampered-pin-dim.itf.json"
    tampered_dim.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-pin-dim", [replay_bin, tampered_dim])
    expect(code != 0, "tampered pins[0].dim trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"pin-dim mismatch missing step/kind: {out[-2000:]}")
    expect("pins[0].dim" in out, f"pin-dim field missing: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        slots = row.get("slots")
        if step_idx >= 1 and isinstance(slots, list) and len(slots) == 2 and isinstance(slots[0], dict):
            ph = as_int(slots[0].get("ph"))
            if ph is not None and 0 <= ph <= 3:
                slots[0]["ph"] = bump_int(slots[0]["ph"])
                hit_step = step_idx
                break
    expect(hit_step >= 0, "reverseTest has no slots[0].ph row to tamper")
    tampered_ph = EVIDENCE / "tampered-slot-ph.itf.json"
    tampered_ph.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-slot-ph", [replay_bin, tampered_ph])
    expect(code != 0, "tampered slots[0].ph trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"slot-ph mismatch missing step/kind: {out[-2000:]}")
    expect("slots[0].ph" in out, f"slot-ph field missing: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        status = row.get("status")
        if step_idx >= 1 and isinstance(status, str) and status in {"ok", "busy", "pending", "stale"}:
            row["status"] = "busy" if status != "busy" else "pending"
            hit_step = step_idx
            break
    expect(hit_step >= 0, "reverseTest has no status row to tamper")
    tampered_status = EVIDENCE / "tampered-status.itf.json"
    tampered_status.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-status", [replay_bin, tampered_status])
    expect(code != 0, "tampered status trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"status mismatch missing step/kind: {out[-2000:]}")
    expect("status" in out, f"status field missing: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        pins = row.get("pins")
        if isinstance(pins, list) and len(pins) == 2 and isinstance(pins[1], dict):
            serial = as_int(pins[1].get("serial"))
            dim_val = as_int(pins[1].get("dim"))
            if serial is not None and serial > 0 and dim_val is not None:
                repl = 1 if dim_val != 1 else 2
                orig = pins[1]["dim"]
                pins[1]["dim"] = {"#bigint": str(repl)} if isinstance(orig, dict) else repl
                hit_step = step_idx
                break
    expect(hit_step >= 0, "reverseTest has no live pins[1] row to tamper")
    tampered_dim1 = EVIDENCE / "tampered-pin1-dim.itf.json"
    tampered_dim1.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-pin1-dim", [replay_bin, tampered_dim1])
    expect(code != 0, "tampered pins[1].dim trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"pin1-dim mismatch missing step/kind: {out[-2000:]}")
    expect("pins[1].dim" in out, f"pin1-dim field missing: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        slots = row.get("slots")
        if step_idx >= 1 and isinstance(slots, list) and len(slots) == 2 and isinstance(slots[1], dict):
            gen = as_int(slots[1].get("gen"))
            if gen is not None and 0 <= gen <= 3:
                slots[1]["gen"] = bump_int(slots[1]["gen"])
                hit_step = step_idx
                break
    expect(hit_step >= 0, "reverseTest has no slots[1].gen row to tamper")
    tampered_gen = EVIDENCE / "tampered-slot1-gen.itf.json"
    tampered_gen.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-slot1-gen", [replay_bin, tampered_gen])
    expect(code != 0, "tampered slots[1].gen trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"slot1-gen mismatch missing step/kind: {out[-2000:]}")
    expect("slots[1].gen" in out, f"slot1-gen field missing: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        if step_idx >= 1 and row.get("live") is True:
            row["live"] = False
            hit_step = step_idx
            break
    expect(hit_step >= 0, "reverseTest has no live row to tamper")
    tampered_live = EVIDENCE / "tampered-live.itf.json"
    tampered_live.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-live", [replay_bin, tampered_live])
    expect(code != 0, "tampered live trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"live mismatch missing step/kind: {out[-2000:]}")
    expect("live" in out, f"live field missing: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        slots = row.get("slots")
        if step_idx >= 1 and isinstance(slots, list) and len(slots) == 2 and isinstance(slots[1], dict):
            ph = as_int(slots[1].get("ph"))
            if ph is not None and 0 <= ph <= 3:
                slots[1]["ph"] = bump_int(slots[1]["ph"])
                hit_step = step_idx
                break
    expect(hit_step >= 0, "reverseTest has no slots[1].ph row to tamper")
    tampered_ph1 = EVIDENCE / "tampered-slot1-ph.itf.json"
    tampered_ph1.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-slot1-ph", [replay_bin, tampered_ph1])
    expect(code != 0, "tampered slots[1].ph trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"slot1-ph mismatch missing step/kind: {out[-2000:]}")
    expect("slots[1].ph" in out, f"slot1-ph field missing: {out[-2000:]}")

    trace = json.loads(src.read_text(encoding="utf-8"))
    hit_step = -1
    for step_idx, row in enumerate(trace["states"]):
        if step_idx >= 1 and row.get("legal") is True:
            row["legal"] = False
            hit_step = step_idx
            break
    expect(hit_step >= 0, "reverseTest has no legal row to tamper")
    tampered_legal = EVIDENCE / "tampered-legal.itf.json"
    tampered_legal.write_text(json.dumps(trace), encoding="utf-8")
    code, out = run("replay-tampered-legal", [replay_bin, tampered_legal])
    expect(code != 0, "tampered legal trace unexpectedly replayed")
    expect(f"step {hit_step}" in out and "STATE_MISMATCH" in out,
           f"legal mismatch missing step/kind: {out[-2000:]}")
    expect("legal" in out, f"legal field missing: {out[-2000:]}")


HARNESS1 = r'''
#+build darwin
package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import sp "../odin/space_paint"
import dec "../odin/space_paint/decisions"
import space "../odin/space"
import se "../odin/space_editor"
import re "../odin/rich_editor"
import typography "../odin/typography"
import gt "../vendor/gekko/gputest"
import gpu "../vendor/gekko/gpu"
import proj "../vendor/gekko/projected"

fail :: proc(msg: string) -> ! {
	fmt.eprintfln("HARNESS_FAIL: %s", msg)
	os.exit(1)
}

check :: proc(cond: bool, msg: string) {
	if !cond {
		fail(msg)
	}
}

emit_int :: proc(name: string, v: i64) {
	fmt.printfln("%s %d", name, v)
}

emit_bool :: proc(name: string, v: bool) {
	fmt.printfln("%s %d", name, 1 if v else 0)
}

emit_f64 :: proc(name: string, v: f64) {
	fmt.printfln("%s %.10f", name, v)
}

Fail_Alloc :: struct {
	backing: mem.Allocator,
	fail_at: int,
	count:   int,
}

fail_alloc_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size: int, alignment: int, old_ptr: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	fa := (^Fail_Alloc)(data)
	is_alloc := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	if is_alloc {
		fa.count += 1
		if fa.count == fa.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

Provider :: struct {
	fx:           ^gt.Fixture,
	colors:       [2][32]gt.Color,
	live:         [2][32]bool,
	cookies:      [2][32]u64,
	next_cookie:  u64,
	calls:        int,
	releases:     int,
	fail_on_call: int,
	dup_on_call:  int,
	first_cookie: u64,
	first_tex:    ^gpu.Texture,
	close_host:   ^se.Host,
	probed:       bool,
	probe_status: se.Status,
}

provider_make :: proc(user: rawptr, bank: int, cell: int, pixels: [2]int) -> (sp.Lease, bool) {
	p := (^Provider)(user)
	p.calls += 1
	if p.probed && p.close_host != nil {
		p.probe_status = se.close(p.close_host)
		p.probed = false
	}
	if p.fail_on_call > 0 && p.calls == p.fail_on_call {
		return {}, false
	}
	if p.dup_on_call > 0 && p.calls == p.dup_on_call {
		return sp.Lease{cookie = p.first_cookie, texture = p.first_tex}, true
	}
	color := &p.colors[bank][cell]
	if st := gt.make_color(p.fx, color, pixels, .Private, sampled = true); st != .Ok {
		return {}, false
	}
	cookie := p.next_cookie
	p.next_cookie += 1
	p.live[bank][cell] = true
	p.cookies[bank][cell] = cookie
	if p.calls == 1 {
		p.first_cookie = cookie
		p.first_tex = gt.target(color)
	}
	return sp.Lease{cookie = cookie, texture = gt.target(color)}, true
}

provider_release :: proc(user: rawptr, lease: sp.Lease) {
	p := (^Provider)(user)
	for bi in 0 ..< 2 {
		for ci in 0 ..< 32 {
			if p.live[bi][ci] && p.cookies[bi][ci] == lease.cookie {
				_ = gt.release_color(&p.colors[bi][ci])
				p.live[bi][ci] = false
				p.releases += 1
				return
			}
		}
	}
}

Ctx :: struct {
	fx:       gt.Fixture,
	comp:     sp.Composer,
	host:     se.Host,
	prov:     Provider,
	dst:      gt.Color,
	dst_live: bool,
	cmd:      gt.Command,
	cur:      sp.Ticket,
	back:     se.Key,
	front:    se.Key,
}

make_style :: proc() -> re.Style {
	font, fst := typography.named_font("Helvetica")
	check(fst == .Ok, "named_font")
	return re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
}

setup_host :: proc(c: ^Ctx) {
	style := make_style()
	cam := space.Camera{projection = .Orthographic, target = {}, distance = 120, fov_deg = 90, near = 1, far = 500}
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	check(se.init(&c.host, context.allocator, se.Capacities{planes = 4, links = 4, spans = 64}, cam, vp, style) == .Ok, "host init")
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	back_plane := space.Plane{centre = {-40, 0, 0}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	front_plane := space.Plane{centre = {40, 0, 20}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	bk, s1 := se.add(&c.host, back_plane, body, "████████", false)
	check(s1 == .Ok, "add back")
	fk, s2 := se.add(&c.host, front_plane, body, "", false)
	check(s2 == .Ok, "add front")
	c.back = bk
	c.front = fk
}

setup :: proc(c: ^Ctx) {
	check(gt.init(&c.fx) == .Ok, "fixture init")
	setup_host(c)
	c.prov.fx = &c.fx
	c.prov.next_cookie = 1
	pool := sp.Pool{user = &c.prov, make = provider_make, release = provider_release}
	res := sp.init(&c.comp, context.allocator, gt.renderer(&c.fx), &c.host, pool)
	check(res.status == .Ok, fmt.tprintf("composer init %v", res.status))
}

teardown :: proc(c: ^Ctx) {
	check(sp.drain(&c.comp).status == .Ok, "drain")
	if c.dst_live {
		check(gt.release_color(&c.dst) == .Ok, "release dst")
		c.dst_live = false
	}
	check(se.close(&c.host) == .Ok, "close host")
	check(gt.destroy(&c.fx) == .Ok, "destroy fixture")
}

attempt_encode_rep :: proc(c: ^Ctx, dpi: f64) -> (sp.Report, sp.Result) {
	size := [2]int{320, 240}
	ticket, ares := sp.acquire(&c.comp, 0, size)
	check(ares.status == .Ok, fmt.tprintf("acquire %v", ares.status))
	c.cur = ticket
	if !c.dst_live {
		check(gt.make_color(&c.fx, &c.dst, size, .Private, sampled = false) == .Ok, "make dst")
		c.dst_live = true
	}
	check(gt.begin(&c.fx, &c.cmd, &c.dst, size) == .Ok, "gt begin")
	enc, ost := gt.open(&c.cmd, .Clear, gpu.Clear_Color{0, 0, 1, 1})
	_ = enc
	check(ost == .Ok, "gt open")
	check(gt.end(&c.cmd) == .Ok, "gt end")
	frame := proj.Frame{renderer = gt.renderer(&c.fx), command = gt.handle(&c.cmd), target = gt.target(&c.dst), pixels = size}
	rep, eres := sp.encode(&c.comp, ticket, frame, dpi, gpu.Pixel_Box{0, 0, 320, 240}, false)
	return rep, eres
}

attempt_encode :: proc(c: ^Ctx, dpi: f64) -> sp.Result {
	_, eres := attempt_encode_rep(c, dpi)
	return eres
}

finish_encoded :: proc(c: ^Ctx) {
	check(gt.stage_bgra(&c.cmd, {320, 240}) == .Ok, "stage")
	check(gt.commit(&c.cmd) == .Ok, "commit")
	check(sp.submitted(&c.comp, c.cur).status == .Ok, "submitted")
	for {
		wst := gt.wait(&c.cmd)
		if wst == .Pending {
			continue
		}
		check(wst == .Ok, "wait")
		break
	}
	check(sp.complete(&c.comp, c.cur).status == .Ok, "complete")
	px, tst := gt.take_bgra(&c.cmd)
	check(tst == .Ok, "take")
	if px != nil {
		o := (145 * 320 + 80) * 4
		check(px[o] >= 249 && px[o] <= 251 && px[o+1] >= 246 && px[o+1] <= 248, fmt.tprintf("paper pixel %v", px[o:o+4]))
		delete(px)
	}
	check(gt.close(&c.cmd) == .Ok, "close")
}

finish_render :: proc(c: ^Ctx) {
	res := attempt_encode(c, 1)
	check(res.status == .Ok, fmt.tprintf("finish encode %v", res.status))
	finish_encoded(c)
}

stats_half :: proc(c: ^Ctx) -> sp.Stats {
	s, res := sp.stats(&c.comp)
	check(res.status == .Ok, "stats")
	return s
}
'''

HARNESS2 = r'''
body_clients :: proc() -> ([4]space.Vec2, [4]f64) {
	return [4]space.Vec2{{60, 80}, {220, 80}, {220, 180}, {60, 180}}, [4]f64{120, 120, 120, 120}
}

body_tl_client_x :: proc() -> f64 {
	cam := space.Camera{projection = .Orthographic, target = {}, distance = 120, fov_deg = 90, near = 1, far = 500}
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	plane := space.Plane{centre = {-40, 0, 0}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	clients, depths := body_clients()
	hom, ok := sp.plane_body_corners(cam, vp, plane, body, clients, depths)
	check(ok, "body corners")
	div, dok := sp.divide_prim(hom)
	check(dok, "body divide")
	ndc := f64(div[0][0]) / f64(div[0][3])
	return vp.origin.x + (ndc + 1) / 2 * vp.width
}

run_vectors :: proc() {
	st := dec.fresh(4)
	_ = dec.apply(&st, dec.Event{op = 0, idx = 0, dim = 1, obs = 1})
	a_ph := st.slots[0].phase
	_ = dec.apply(&st, dec.Event{op = 1, idx = 0, token = 1, obs = 1})
	b_ph := st.slots[0].phase
	_ = dec.apply(&st, dec.Event{op = 3, idx = 0, token = 1, obs = 1})
	c_ph := st.slots[0].phase
	_, ok1 := dec.reserve(dec.Usage{count = 31, bytes = 67108864}, 4096, 4096)
	_, ok2 := dec.reserve(dec.Usage{count = 31, bytes = 67108865}, 4096, 4096)
	_, ok3 := dec.reserve(dec.Usage{count = 32}, 1, 1)
	_ = dec.apply(&st, dec.Event{op = 4, idx = 0, token = 0, obs = 1})
	pin_stale := dec.pin_of(st.slots[0]).serial
	_ = dec.apply(&st, dec.Event{op = 4, idx = 0, token = 1, obs = 0})
	pin_pending := dec.pin_of(st.slots[0]).serial
	_ = dec.apply(&st, dec.Event{op = 4, idx = 0, token = 1, obs = 2})
	pin_terminal := dec.pin_of(st.slots[0]).serial
	lean := [13]i64 {
		i64(dec.raster_bytes(0, 1)), i64(dec.raster_bytes(4096, 4096)),
		i64(dec.raster_bytes(4097, 1)), i64(dec.raster_bytes(17, 19)),
		1 if ok1 else 0, 1 if ok2 else 0, 1 if ok3 else 0,
		i64(a_ph), i64(b_ph), i64(c_ph),
		i64(pin_stale), i64(pin_pending), i64(pin_terminal),
	}
	for v, i in lean {
		emit_int(fmt.tprintf("lean_%d", i), v)
	}
	_, book_ok := dec.book([][2]int{{4096, 4096}, {4096, 4096}})
	_, book_over := dec.book([][2]int{{4096, 4096}, {4096, 4096}, {1, 1}})
	emit_bool("book_ok", book_ok)
	emit_bool("book_over", !book_over)
	pm1, pok1 := sp.premultiply_rgba({1e-20, 0, 0, 1e-20})
	check(pok1, "pm1")
	emit_int("pm1_r", i64(transmute(u32)pm1[0]))
	emit_int("pm1_a", i64(transmute(u32)pm1[3]))
	pm2, pok2 := sp.premultiply_rgba({1e-25, 0, 0, 1e-25})
	check(pok2, "pm2")
	emit_int("pm2_r", i64(transmute(u32)pm2[0]))
	emit_int("pm2_a", i64(transmute(u32)pm2[3]))
	pm3, pok3 := sp.premultiply_rgba({1, 0, 0, 1e-40})
	check(pok3, "pm3")
	emit_int("pm3_r", i64(transmute(u32)pm3[0]))
	emit_int("pm3_a", i64(transmute(u32)pm3[3]))
	at256 := [4][4]f64{{0, 0, 0, 256}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ratio_ok := sp.divide_prim(at256)
	emit_bool("ratio256", ratio_ok)
	at257 := [4][4]f64{{0, 0, 0, 257}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, ratio_over := sp.divide_prim(at257)
	emit_bool("ratio257_ok", ratio_over)
	sliver := [2][4]f64{{1, 0, 0, 1}, {1 + 1e-9, 0, 0, 1}}
	div_s, sok := sp.divide_endpoint(sliver)
	emit_bool("sliver_ok", sok)
	emit_bool("sliver_skip", sp.segment_sliver_skip(div_s[0], div_s[1]))
	far_pair := [2][4]f64{{1, 0, 0, 1}, {1.001, 0, 0, 1}}
	div_d, dok := sp.divide_endpoint(far_pair)
	check(dok, "far pair divide")
	emit_bool("distinct_skip", sp.segment_sliver_skip(div_d[0], div_d[1]))
	ta := [4]f32{0, 0, 0, 1}
	tb := [4]f32{1, 0, 0, 1}
	tc := [4]f32{2, 0, 0, 1}
	td := [4]f32{0, 1, 0, 1}
	emit_bool("tri_collinear_ok", sp.triangle_ok(ta, tb, tc))
	emit_bool("tri_reversed_ok", sp.triangle_ok(ta, td, tb))
	// Isolated degenerate triangles: (0,1,2) only, then (0,2,3) only.
	t1a := [4]f32{0, 0, 0, 1}
	t1b := [4]f32{1, 0, 0, 1}
	t1c := [4]f32{0.5, 0, 0, 1}
	t1d := [4]f32{0, 1, 0, 1}
	emit_bool("tri_t1_degenerate", !sp.triangle_ok(t1a, t1b, t1c))
	emit_bool("tri_t1_other_ok", sp.triangle_ok(t1a, t1c, t1d))
	t2a := [4]f32{0, 1, 0, 1}
	t2b := [4]f32{1, 1, 0, 1}
	t2c := [4]f32{1, 0, 0, 1}
	t2d := [4]f32{0.5, 0.5, 0, 1}
	emit_bool("tri_t2_first_ok", sp.triangle_ok(t2a, t2b, t2c))
	emit_bool("tri_t2_degenerate", !sp.triangle_ok(t2a, t2c, t2d))
	emit_f64("body_tl_x", body_tl_client_x())
	da_px, da_st := sp.desired_axis(4096, 1, 1, 1)
	emit_bool("da4096_ok", da_st == .Ok && da_px == 4096)
	_, da_over_st := sp.desired_axis(4097, 1, 1, 1)
	emit_bool("da4097_capacity", da_over_st == .Capacity)
	da_r_px, da_r_st := sp.desired_axis(10, 64, 1, 1)
	emit_bool("da_ratio64_ok", da_r_st == .Ok && da_r_px == 640)
	_, da_r2_st := sp.desired_axis(10, 64, 1, 2)
	emit_bool("da_ratio128_capacity", da_r2_st == .Capacity)
	_, da_small_st := sp.desired_axis(0.01, 1, 1, 1)
	emit_bool("da_small_capacity", da_small_st == .Capacity)
	_, da_of_st := sp.desired_axis(1e308, 10, 1, 1)
	emit_bool("da_overflow_invalid", da_of_st == .Invalid)
	_, da_z_st := sp.desired_axis(0, 1, 1, 1)
	emit_bool("da_zero_invalid", da_z_st == .Invalid)
	dv_cm := [4][4]f64{{100, 0, 0, 100}, {1, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	dv_out, dv_ok := sp.divide_prim(dv_cm)
	check(dv_ok, "dv commonmax")
	emit_f64("dv_cm0", f64(dv_out[0][0]))
	emit_f64("dv_cm1", f64(dv_out[1][0]))
	dv_max := [4][4]f64{{65536, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, dv_max_ok := sp.divide_prim(dv_max)
	emit_bool("dv_65536_ok", dv_max_ok)
	dv_over := [4][4]f64{{65537, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}, {0, 0, 0, 1}}
	_, dv_over_ok := sp.divide_prim(dv_over)
	emit_bool("dv_65537_ok", dv_over_ok)
	dv_neg := [4][4]f64{{0, 0, 0, -1}, {0, 0, 0, -1}, {0, 0, 0, -1}, {0, 0, 0, -1}}
	_, dv_neg_ok := sp.divide_prim(dv_neg)
	emit_bool("dv_negw_ok", dv_neg_ok)
	dv_sub := [4][4]f64{{1, 0, 0, 1e40}, {1, 0, 0, 1e40}, {1, 0, 0, 1e40}, {1, 0, 0, 1e40}}
	_, dv_sub_ok := sp.divide_prim(dv_sub)
	emit_bool("dv_subnorm_ok", dv_sub_ok)
	hc_vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	hc_ocam := space.Camera{projection = .Orthographic, near = 1, far = 500, distance = 120, fov_deg = 90}
	hc_ct, hc_ok := sp.hom_clip(hc_ocam, hc_vp, {180, 130}, 250.5)
	check(hc_ok, "hc centre")
	emit_f64("hc_ortho_cz", hc_ct[2])
	hc_pcam := space.Camera{projection = .Perspective, near = 1, far = 500, distance = 120, fov_deg = 90}
	hc_pc, hc_pok := sp.hom_clip(hc_pcam, hc_vp, {20, 10}, 10)
	check(hc_pok, "hc persp")
	emit_f64("hc_persp_x", hc_pc[0])
	emit_f64("hc_persp_z", hc_pc[2])
	hc_bad := hc_ocam
	hc_bad.far = hc_bad.near
	_, hc_bad_ok := sp.hom_clip(hc_bad, hc_vp, {0, 0}, 10)
	emit_bool("hc_badspan_ok", hc_bad_ok)
	hc_box, hc_cok := sp.clip_intersect(gpu.Pixel_Box{left = -10, top = -5, right = 100, bottom = 100}, {320, 240})
	emit_bool("clip_partial_ok", hc_cok && hc_box.left == 0 && hc_box.top == 0 && hc_box.right == 100)
	_, hc_eok := sp.clip_intersect(gpu.Pixel_Box{left = 320, top = 0, right = 400, bottom = 10}, {320, 240})
	emit_bool("clip_edge_ok", hc_eok)
	emit_bool("clip_shape_rev_ok", sp.clip_shape_ok(gpu.Pixel_Box{left = 10, top = 0, right = 0, bottom = 10}))
	pmx, pmx_ok := sp.premultiply_rgba({0.5, 0.25, 1, 0.5})
	check(pmx_ok, "pmx")
	emit_int("pmx_r", i64(transmute(u32)pmx[0]))
	emit_int("pmx_g", i64(transmute(u32)pmx[1]))
	emit_int("pmx_b", i64(transmute(u32)pmx[2]))
	emit_int("pmx_a", i64(transmute(u32)pmx[3]))
	_, pm_neg_ok := sp.premultiply_rgba({-1e-30, 0, 0, 1})
	emit_bool("pm_neg_ok", pm_neg_ok)
	_, pm_over_ok := sp.premultiply_rgba({0, 0, 0, 1.5})
	emit_bool("pm_over_ok", pm_over_ok)
	rsv_u, rsv_ok := dec.reserve(dec.Usage{count = 31, bytes = dec.BANK_MAX_BYTES - 4}, 1, 1)
	emit_bool("rsv_exact_ok", rsv_ok && rsv_u.bytes == dec.BANK_MAX_BYTES)
	_, rsv_over_ok := dec.reserve(dec.Usage{count = 31, bytes = dec.BANK_MAX_BYTES - 3}, 1, 1)
	emit_bool("rsv_over_ok", rsv_over_ok)
	book32_arr: [32][2]int
	for i in 0 ..< 32 {
		book32_arr[i] = {1, 1}
	}
	_, bk32_ok := dec.book(book32_arr[:])
	emit_bool("book32_ok", bk32_ok)
	book33_arr: [33][2]int
	for i in 0 ..< 33 {
		book33_arr[i] = {1, 1}
	}
	_, bk33_ok := dec.book(book33_arr[:])
	emit_bool("book33_ok", bk33_ok)
	pm_sub, pms_ok := sp.premultiply_rgba({1, 1, 1, 1e-40})
	check(pms_ok, "pm_sub")
	emit_int("pm_sub_r", i64(transmute(u32)pm_sub[0]))
	emit_int("pm_sub_a", i64(transmute(u32)pm_sub[3]))
	_, da_u_st := sp.desired_axis(1e-300, 1e-300, 1, 1)
	emit_bool("da_under_invalid", da_u_st == .Invalid)
	lp2, lp2_ok := sp.lerp4({0, 10, -5, 2}, {10, -10, 5, 6}, 2)
	check(lp2_ok, "lerp2")
	emit_f64("lerp2_x", lp2[0])
	hp0, hp0_ok := sp.hom_clip(hc_pcam, hc_vp, {180, 130}, 0)
	check(hp0_ok, "hc persp depth0")
	emit_f64("hc_p0_w", hp0[3])
	emit_f64("hc_p0_z", hp0[2])
	bp_u, bp_ok := dec.book([][2]int{{1, 1}, {0, 1}, {1, 1}})
	emit_bool("book_partial_ok", bp_ok)
	emit_int("book_partial_count", i64(bp_u.count))
	emit_int("book_partial_bytes", i64(bp_u.bytes))
	fmt.println("VECTORS_OK")
}

run_alloc :: proc() {
	c: Ctx
	check(gt.init(&c.fx) == .Ok, "fixture init alloc")
	setup_host(&c)
	c.prov.fx = &c.fx
	c.prov.next_cookie = 1
	pool := sp.Pool{user = &c.prov, make = provider_make, release = provider_release}
	renderer := gt.renderer(&c.fx)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	track_alloc := mem.tracking_allocator(&track)
	success_at := -1
	for n in 1 ..< 601 {
		fa: Fail_Alloc
		fa.backing = track_alloc
		fa.fail_at = n
		alloc := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
		comp: sp.Composer
		res := sp.init(&comp, alloc, renderer, &c.host, pool)
		if res.status == .Ok {
			check(sp.drain(&comp).status == .Ok, "alloc sweep drain success")
			check(len(track.allocation_map) == 0, fmt.tprintf("alloc sweep success leaked %d", len(track.allocation_map)))
			check(len(track.bad_free_array) == 0, fmt.tprintf("alloc sweep success bad frees %d", len(track.bad_free_array)))
			success_at = n
			break
		}
		zs, zres := sp.stats(&comp)
		check(zres.status == .Closed, fmt.tprintf("alloc sweep failed init not Closed at %d: %v", n, zres.status))
		check(zs.live_leases == [2]int{} && zs.lease_bytes == [2]u64{}, fmt.tprintf("alloc sweep failed init gauges at %d", n))
		check(len(track.allocation_map) == 0, fmt.tprintf("alloc sweep leak at %d: %d live", n, len(track.allocation_map)))
		check(len(track.bad_free_array) == 0, fmt.tprintf("alloc sweep bad frees at %d: %d", n, len(track.bad_free_array)))
	}
	check(success_at > 1, "alloc sweep never succeeded")
	comp2: sp.Composer
	res2 := sp.init(&comp2, context.allocator, renderer, &c.host, pool)
	check(res2.status == .Ok, "alloc sweep final init")
	check(sp.drain(&comp2).status == .Ok, "alloc sweep final drain")
	check(se.close(&c.host) == .Ok, "alloc close host")
	check(gt.destroy(&c.fx) == .Ok, "alloc destroy fixture")
	fmt.printfln("ALLOC_SWEEP_OK success_at=%d", success_at)
}

partial_discard :: proc(c: ^Ctx) -> sp.Result {
	c.prov.fail_on_call = 2
	res := attempt_encode(c, 1)
	check(res.status == .Allocation && res.discard_required, fmt.tprintf("partial encode %v discard=%v", res.status, res.discard_required))
	s := stats_half(c)
	check(s.phase[0] == 3, fmt.tprintf("partial phase=%d want 3", s.phase[0]))
	check(s.active_frames[0] == 1, fmt.tprintf("partial frames=%d want 1", s.active_frames[0]))
	check(s.live_leases[0] == 1, fmt.tprintf("partial leases=%d want 1 (no phantom)", s.live_leases[0]))
	return res
}

run_pending :: proc() {
	c: Ctx
	setup(&c)
	_ = partial_discard(&c)
	saved_cmd := c.comp.st.banks[0].cmd
	saved_target := c.comp.st.banks[0].target
	releases_before := c.prov.releases
	c.prov.fail_on_call = 0
	// Controlled Already_Submitted evidence: a legitimately
	// committed slot-1 command (never the rejected Discard
	// command, which stays uncommitted throughout).
	size := [2]int{320, 240}
	ticket1, ares1 := sp.acquire(&c.comp, 1, size)
	check(ares1.status == .Ok, fmt.tprintf("pending legit acquire %v", ares1.status))
	dst2: gt.Color
	check(gt.make_color(&c.fx, &dst2, size, .Private, sampled = false) == .Ok, "pending legit dst")
	k2: gt.Command
	check(gt.begin(&c.fx, &k2, &dst2, size) == .Ok, "pending legit begin")
	enc2, ost2 := gt.open(&k2, .Clear, gpu.Clear_Color{0, 0, 1, 1})
	_ = enc2
	check(ost2 == .Ok, "pending legit open")
	check(gt.end(&k2) == .Ok, "pending legit end")
	frame2 := proj.Frame{renderer = gt.renderer(&c.fx), command = gt.handle(&k2), target = gt.target(&dst2), pixels = size}
	h2 := gt.handle(&k2)
	check(h2 != nil, "pending legit handle")
	_, eres2 := sp.encode(&c.comp, ticket1, frame2, 1, gpu.Pixel_Box{0, 0, 320, 240}, false)
	check(eres2.status == .Ok, fmt.tprintf("pending legit encode %v", eres2.status))
	check(gt.stage_bgra(&k2, size) == .Ok, "pending legit stage")
	check(gt.commit(&k2) == .Ok, "pending legit commit")
	check(sp.submitted(&c.comp, ticket1).status == .Ok, "pending legit submitted")
	c.comp.st.banks[0].cmd = h2
	res := sp.abort(&c.comp, c.cur)
	check(res.status == .Pending && res.original == u64(gpu.Pass_Error.Already_Submitted),
		fmt.tprintf("pending submitted abort %v original %d", res.status, res.original))
	s := stats_half(&c)
	check(s.phase[0] == 3 && s.active_frames[0] == 1 && s.live_leases[0] == 1,
		fmt.tprintf("pending submitted gauges phase=%d frames=%d leases=%d", s.phase[0], s.active_frames[0], s.live_leases[0]))
	check(c.prov.releases == releases_before, fmt.tprintf("pending submitted releases %d want %d", c.prov.releases, releases_before))
	c.comp.st.banks[0].cmd = saved_cmd
	// Controlled Unavailable evidence: a memoryless target.
	diag: gt.Diagnostic_Pass
	check(gt.make_diagnostic_pass(&c.fx, &diag, size, .Memoryless) == .Ok, "pending diag make")
	c.comp.st.banks[0].target = gt.diagnostic_target(&diag)
	check(c.comp.st.banks[0].target != nil, "pending diag target")
	res2 := sp.abort(&c.comp, c.cur)
	check(res2.status == .Pending && res2.original == u64(gpu.Pass_Error.Unavailable),
		fmt.tprintf("pending unavailable abort %v original %d", res2.status, res2.original))
	s2 := stats_half(&c)
	check(s2.phase[0] == 3 && s2.active_frames[0] == 1 && s2.live_leases[0] == 1,
		fmt.tprintf("pending unavailable gauges phase=%d frames=%d leases=%d", s2.phase[0], s2.active_frames[0], s2.live_leases[0]))
	check(c.prov.releases == releases_before, fmt.tprintf("pending unavailable releases %d want %d", c.prov.releases, releases_before))
	c.comp.st.banks[0].target = saved_target
	check(gt.release_diagnostic_pass(&diag) == .Ok, "pending diag release")
	// Neither projected.cancel nor rich abort ran above (gauges
	// pinned across both refusals); with the real command and
	// target restored, no overlay evidence remains and abort
	// succeeds before the command is discarded uncommitted.
	check(sp.abort(&c.comp, c.cur).status == .Ok, "pending recover abort")
	check(gt.discard(&c.cmd) == .Ok, "pending recover discard")
	for {
		wst := gt.wait(&k2)
		if wst == .Pending {
			continue
		}
		check(wst == .Ok, fmt.tprintf("pending legit wait %v", wst))
		break
	}
	check(sp.complete(&c.comp, ticket1).status == .Ok, "pending legit complete")
	px2, tst2 := gt.take_bgra(&k2)
	check(tst2 == .Ok, "pending legit take")
	if px2 != nil {delete(px2)}
	check(gt.close(&k2) == .Ok, "pending legit close")
	check(gt.release_color(&dst2) == .Ok, "pending legit release dst")
	finish_render(&c)
	teardown(&c)
	fmt.println("PENDING_OK")
}

run_recover :: proc() {
	c: Ctx
	setup(&c)
	_ = partial_discard(&c)
	check(sp.abort(&c.comp, c.cur).status == .Ok, "recover abort")
	check(gt.discard(&c.cmd) == .Ok, "recover discard")
	s := stats_half(&c)
	check(s.phase[0] == 0, "recover idle")
	c.prov.fail_on_call = 0
	finish_render(&c)
	teardown(&c)
	fmt.println("RECOVER_OK")
}

run_join :: proc() {
	c: Ctx
	setup(&c)
	finish_render(&c)
	orig := c.host.st.bindings[0].serial
	c.host.st.bindings[0].serial = 9999
	res := attempt_encode(&c, 1)
	check(res.status != .Ok && res.discard_required, fmt.tprintf("join encode %v", res.status))
	check(sp.abort(&c.comp, c.cur).status == .Ok, "join abort")
	check(gt.discard(&c.cmd) == .Ok, "join discard")
	c.host.st.bindings[0].serial = orig
	finish_render(&c)
	teardown(&c)
	fmt.println("JOIN_OK")
}

run_reenter :: proc() {
	c: Ctx
	setup(&c)
	c.prov.close_host = &c.host
	c.prov.probed = true
	finish_render(&c)
	check(c.prov.probe_status == .Busy, fmt.tprintf("reentrant close %v want Busy", c.prov.probe_status))
	teardown(&c)
	fmt.println("REENTER_OK")
}

run_nonfinite :: proc() {
	c: Ctx
	setup(&c)
	res := attempt_encode(&c, math.inf_f64(1))
	check(res.status == .Invalid && res.discard_required, fmt.tprintf("nonfinite encode %v", res.status))
	check(sp.abort(&c.comp, c.cur).status == .Ok, "nonfinite abort")
	check(gt.discard(&c.cmd) == .Ok, "nonfinite discard")
	finish_render(&c)
	teardown(&c)
	fmt.println("NONFINITE_OK")
}

run_dupcookie :: proc() {
	c: Ctx
	setup(&c)
	c.prov.dup_on_call = 2
	res := attempt_encode(&c, 1)
	check(res.status == .Alias && res.discard_required, fmt.tprintf("dupcookie encode %v", res.status))
	check(c.prov.releases == 0, fmt.tprintf("dupcookie releases=%d want 0", c.prov.releases))
	check(sp.abort(&c.comp, c.cur).status == .Ok, "dupcookie abort")
	check(gt.discard(&c.cmd) == .Ok, "dupcookie discard")
	c.prov.dup_on_call = 0
	finish_render(&c)
	teardown(&c)
	fmt.println("DUP_OK")
}

run_gpuerror :: proc() {
	c: Ctx
	setup(&c)
	finish_render(&c)
	res := attempt_encode(&c, 1)
	check(res.status == .Ok, fmt.tprintf("gpuerror encode %v", res.status))
	check(gt.stage_bgra(&c.cmd, {320, 240}) == .Ok, "stage")
	check(gt.commit(&c.cmd) == .Ok, "commit")
	check(sp.submitted(&c.comp, c.cur).status == .Ok, "submitted")
	for {
		wst := gt.wait(&c.cmd)
		if wst == .Pending {
			continue
		}
		check(wst == .Ok, fmt.tprintf("wait %v", wst))
		break
	}
	// Controlled terminal evidence: journal the terminal GPU
	// failure on this bank only, then complete through the
	// public path. The projected slot is retired directly so
	// the bank can be reused after recovery.
	tok := c.comp.st.banks[0].proj_token
	c.comp.st.banks[0].terminal_done = true
	c.comp.st.banks[0].terminal_error = true
	gres := sp.complete(&c.comp, c.cur)
	check(gres.status == .GPU_Error, fmt.tprintf("gpuerror complete %v want GPU_Error", gres.status))
	s := stats_half(&c)
	check(s.phase[0] == 0, fmt.tprintf("gpuerror phase=%d want 0", s.phase[0]))
	check(s.phase[1] == 0, fmt.tprintf("gpuerror other phase=%d want 0", s.phase[1]))
	any_invalid := false
	for i in 0 ..< 32 {
		cell := &c.comp.st.banks[0].cells[i]
		if cell.occupied && !cell.valid {
			any_invalid = true
		}
		check(!(cell.occupied && cell.valid), "gpuerror bank contents not invalidated")
	}
	check(any_invalid, "gpuerror no occupied invalid cells")
	check(proj.complete(&c.comp.st.pass, tok) == .None, "gpuerror retire projected slot")
	px, tst := gt.take_bgra(&c.cmd)
	check(tst == .Ok, "gpuerror take")
	if px != nil {delete(px)}
	check(gt.close(&c.cmd) == .Ok, "gpuerror close")
	// Recovery must re-rasterize: bank contents were invalidated
	// on GPU failure, so the next render encodes fresh misses
	// (reusing the invalid exact-size leases in place) rather
	// than scoring cache hits, incrementing raster_encodes.
	raster_before := stats_half(&c).raster_encodes
	finish_render(&c)
	raster_after := stats_half(&c).raster_encodes
	check(raster_after > raster_before, fmt.tprintf("gpuerror recovery raster_encodes %d want > %d", raster_after, raster_before))
	any_valid := false
	for i in 0 ..< 32 {
		cell := &c.comp.st.banks[0].cells[i]
		if cell.occupied && cell.valid {
			any_valid = true
		}
	}
	check(any_valid, "gpuerror recovery did not republish valid cells")
	teardown(&c)
	fmt.println("GPU_ERROR_OK")
}

set_conn :: proc(c: ^Ctx, id: u64, from_w, to_w: space.Vec3) {
	link := se.Connector {
		id           = id,
		from         = se.host_world_anchor(from_w),
		to           = se.host_world_anchor(to_w),
		kind         = .Straight,
		stroke_width = 1,
		color        = {1, 0, 0, 1},
	}
	check(se.set_connectors(&c.host, []se.Connector{link}) == .Ok, "set conn")
}

set_conns2 :: proc(c: ^Ctx, a, b: se.Connector) {
	check(se.set_connectors(&c.host, []se.Connector{a, b}) == .Ok, "set conns2")
}

mk_conn :: proc(id: u64, from_w, to_w: space.Vec3) -> se.Connector {
	return se.Connector {
		id           = id,
		from         = se.host_world_anchor(from_w),
		to           = se.host_world_anchor(to_w),
		kind         = .Straight,
		stroke_width = 1,
		color        = {1, 0, 0, 1},
	}
}

// fab_isolated_degenerate moves only client corner 1 (kind 1)
// or only client corner 3 (kind 2) by the exact bilinear amount
// that makes the cropped tr coincide with br (kind 1) or the
// cropped bl coincide with tl (kind 2), so exactly one body
// triangle is degenerate while the complementary triangle keeps
// nonzero area. Verified here against plane_body_corners itself.
fab_isolated_degenerate :: proc(c: ^Ctx, fr: se.Frame_Out, rec_idx: int, kind: int) {
	cam, camst := se.camera(&c.host)
	check(camst == .Ok, "fab degenerate camera")
	vp, vpst := se.viewport(&c.host)
	check(vpst == .Ok, "fab degenerate viewport")
	key := se.Key{epoch = fr.token.epoch, serial = u64(fr.paint[0])}
	plane, gpst := se.get_plane(&c.host, key)
	body, bst := se.body_of(&c.host, key)
	check(gpst == .Ok && bst == .Ok, "fab degenerate plane/body")
	rec := &fr.records[rec_idx]
	hom, hok := sp.plane_body_corners(cam, vp, plane, body, rec.corners_client, rec.depths)
	check(hok, "fab degenerate base corners")
	base, bok := sp.divide_prim(hom)
	check(bok && sp.triangle_ok(base[0], base[1], base[2]) && sp.triangle_ok(base[0], base[2], base[3]), "fab degenerate base triangles")
	pos: [4][2]f64
	for i in 0 ..< 4 {
		pos[i] = {hom[i][0] / hom[i][3], hom[i][1] / hom[i][3]}
	}
	u0 := body.left / plane.width
	u1 := 1 - body.right / plane.width
	v0 := body.top / plane.height
	v1 := 1 - body.bottom / plane.height
	// Bilinear weights w[cropped][client] for tl, tr, br, bl.
	w := [4][4]f64{
		{(1 - u0) * (1 - v0), u0 * (1 - v0), u0 * v0, (1 - u0) * v0},
		{(1 - u1) * (1 - v0), u1 * (1 - v0), u1 * v0, (1 - u1) * v0},
		{(1 - u1) * (1 - v1), u1 * (1 - v1), u1 * v1, (1 - u1) * v1},
		{(1 - u0) * (1 - v1), u0 * (1 - v1), u0 * v1, (1 - u0) * v1},
	}
	client_idx := 1
	delta: [2]f64
	if kind == 1 {
		denom := w[1][1] - w[2][1]
		check(denom != 0, "fab degenerate denom 1")
		delta = {(pos[2][0] - pos[1][0]) / denom, (pos[2][1] - pos[1][1]) / denom}
	} else {
		client_idx = 3
		denom := w[3][3] - w[0][3]
		check(denom != 0, "fab degenerate denom 2")
		delta = {(pos[0][0] - pos[3][0]) / denom, (pos[0][1] - pos[3][1]) / denom}
	}
	rec.corners_client[client_idx].x += delta[0] * vp.width / 2
	rec.corners_client[client_idx].y += -delta[1] * vp.height / 2
	hom2, hok2 := sp.plane_body_corners(cam, vp, plane, body, rec.corners_client, rec.depths)
	check(hok2, "fab degenerate corners")
	div2, dok2 := sp.divide_prim(hom2)
	check(dok2, "fab degenerate divide")
	if kind == 1 {
		check(sp.vertices_coincide(div2[1], div2[2]), "fab degenerate tr/br coincide")
		check(!sp.triangle_ok(div2[0], div2[1], div2[2]) && sp.triangle_ok(div2[0], div2[2], div2[3]), "fab degenerate only (0,1,2)")
	} else {
		check(sp.vertices_coincide(div2[3], div2[0]), "fab degenerate bl/tl coincide")
		check(sp.triangle_ok(div2[0], div2[1], div2[2]) && !sp.triangle_ok(div2[0], div2[2], div2[3]), "fab degenerate only (0,2,3)")
	}
}

// Fabricated-frame geometry case through the encode guard: the
// host span filter suppresses zero-length client spans and the
// host plane mapper never emits degenerate body corners, so
// these two Invalid guards are only reachable by tampering the
// genuine frame fields between se.frame and encode_guarded
// (the same fabrication the unit suite uses). Kind 0 zeroes a
// span's client endpoints, kind 1 degenerates only triangle
// (0,1,2) (cropped tr on br), kind 2 only (0,2,3) (cropped bl
// on tl), each with the complementary triangle passing.
fab_geom_case :: proc(c: ^Ctx, kind: int) -> sp.Result {
	caps, cpst := se.capacities_of(&c.host)
	check(cpst == .Ok, "fab capacities")
	records := make([]space.Plane_Record, caps.planes, context.allocator)
	defer delete(records)
	handles := make([]space.Handle, caps.planes, context.allocator)
	defer delete(handles)
	spans := make([]space.Connector_Span, caps.spans, context.allocator)
	defer delete(spans)
	work := make([]se.Work_Item, caps.planes, context.allocator)
	defer delete(work)
	fr, fst := se.frame(&c.host, records, handles, spans, work)
	check(fst == .Ok, "fab frame")
	if kind == 0 {
		check(len(fr.spans) >= 1 && len(fr.paint) >= 1, "fab zero-span needs a span")
		fr.spans[0].to_client = fr.spans[0].from_client
	} else {
		check(len(fr.paint) >= 1, "fab degenerate needs a paint record")
		rec_idx := -1
		for ri in 0 ..< len(fr.records) {
			if fr.records[ri].handle == fr.paint[0] {
				rec_idx = ri
			}
		}
		check(rec_idx >= 0, "fab record")
		// Kind 1 degenerates only (0,1,2) and kind 2 only
		// (0,2,3); the helper asserts the complementary
		// triangle still passes triangle_ok.
		fab_isolated_degenerate(c, fr, rec_idx, kind)
	}
	size := [2]int{320, 240}
	ticket, ares := sp.acquire(&c.comp, 0, size)
	check(ares.status == .Ok, fmt.tprintf("fab acquire %v", ares.status))
	c.cur = ticket
	if !c.dst_live {
		check(gt.make_color(&c.fx, &c.dst, size, .Private, sampled = false) == .Ok, "fab make dst")
		c.dst_live = true
	}
	check(gt.begin(&c.fx, &c.cmd, &c.dst, size) == .Ok, "fab begin")
	enc, ost := gt.open(&c.cmd, .Clear, gpu.Clear_Color{0, 0, 1, 1})
	_ = enc
	check(ost == .Ok, "fab open")
	check(gt.end(&c.cmd) == .Ok, "fab end")
	frame := proj.Frame{renderer = gt.renderer(&c.fx), command = gt.handle(&c.cmd), target = gt.target(&c.dst), pixels = size}
	c.comp.st.banks[0].cmd = gt.handle(&c.cmd)
	c.comp.st.banks[0].target = gt.target(&c.dst)
	check(se.enter(&c.host) == .Ok, "fab enter")
	_, res := sp.encode_guarded(&c.comp, c.comp.st, ticket, &c.comp.st.banks[0], frame, 1, gpu.Pixel_Box{0, 0, 320, 240}, false, fr)
	se.leave(&c.host)
	return res
}

run_geom :: proc() {
	c: Ctx
	setup(&c)
	finish_render(&c)
	valid := mk_conn(1, {-150, -20.5, -10}, {150, -20.5, -10})
	// Valid link alone: baseline surviving segment count.
	set_conns2(&c, valid, mk_conn(9, {-150, 60, -10}, {150, 60, -10}))
	_, res0 := attempt_encode_rep(&c, 1)
	check(res0.status == .Ok, fmt.tprintf("geom baseline encode %v", res0.status))
	check(sp.abort(&c.comp, c.cur).status == .Ok, "geom baseline abort")
	check(gt.discard(&c.cmd) == .Ok, "geom baseline discard")
	// Re-encode cleanly to learn the valid-only count via a
	// committed frame, then add the sliver alongside it.
	set_conn(&c, 1, {-150, -20.5, -10}, {150, -20.5, -10})
	repv, resv := attempt_encode_rep(&c, 1)
	check(resv.status == .Ok, fmt.tprintf("geom valid encode %v", resv.status))
	valid_count := repv.segment_count
	finish_encoded(&c)
	// Sliver alongside valid geometry: only the sliver is
	// skipped, surviving count unchanged.
	sliver := mk_conn(2, {80 - 1e-9, -60, -10}, {80 + 1e-9, -60, -10})
	set_conns2(&c, valid, sliver)
	reps, ress := attempt_encode_rep(&c, 1)
	check(ress.status == .Ok, fmt.tprintf("geom sliver+valid encode %v", ress.status))
	check(reps.segment_count == valid_count, fmt.tprintf("geom sliver+valid segments=%d want %d", reps.segment_count, valid_count))
	finish_encoded(&c)
	// Sliver alone with no displayed planes: Empty.
	set_conn(&c, 2, {80 - 1e-9, -60, -10}, {80 + 1e-9, -60, -10})
	check(se.set_visible(&c.host, c.back, false) == .Ok, "geom hide back")
	check(se.set_visible(&c.host, c.front, false) == .Ok, "geom hide front")
	res_a := attempt_encode(&c, 1)
	check(res_a.status == .Empty && res_a.discard_required, fmt.tprintf("geom sliver alone %v want Empty", res_a.status))
	check(sp.abort(&c.comp, c.cur).status == .Ok, "geom sliver abort")
	check(gt.discard(&c.cmd) == .Ok, "geom sliver discard")
	check(se.set_visible(&c.host, c.back, true) == .Ok, "geom show back")
	check(se.set_visible(&c.host, c.front, true) == .Ok, "geom show front")
	// Zero-length client span (endpoints distinct in world
	// depth only): space suppresses ca==cb spans before encode,
	// so no segment is emitted on the public path.
	set_conn(&c, 3, {0, -60, -10}, {0, -60, 10})
	repz, resz := attempt_encode_rep(&c, 1)
	check(resz.status == .Ok, fmt.tprintf("geom suppressed zero-span encode %v", resz.status))
	check(repz.segment_count == 0, fmt.tprintf("geom suppressed zero-span segments=%d want 0", repz.segment_count))
	finish_encoded(&c)
	// Fabricated zero f64 span and each degenerate body
	// triangle through the encode guard (unreachable through
	// the host span filter / plane mapper): Invalid, discard
	// required, then abort and discard the uncommitted command.
	set_conn(&c, 1, {-150, -20.5, -10}, {150, -20.5, -10})
	fab_names := [3]string{"zero-span", "degenerate (0,1,2)", "degenerate (0,2,3)"}
	for kind in 0 ..< 3 {
		fres := fab_geom_case(&c, kind)
		check(fres.status == .Host_Error && fres.original == u64(se.Status.Invalid) && fres.discard_required,
			fmt.tprintf("geom fab %s: %v original %d discard=%v", fab_names[kind], fres.status, fres.original, fres.discard_required))
		check(sp.abort(&c.comp, c.cur).status == .Ok, fmt.tprintf("geom fab %s abort", fab_names[kind]))
		check(gt.discard(&c.cmd) == .Ok, fmt.tprintf("geom fab %s discard", fab_names[kind]))
	}
	set_conn(&c, 1, {-150, -20.5, -10}, {150, -20.5, -10})
	finish_render(&c)
	teardown(&c)
	fmt.println("GEOM_OK")
}

main :: proc() {
	if len(os.args) < 2 {
		fail("usage: harness MODE")
	}
	switch os.args[1] {
	case "vectors":
		run_vectors()
	case "bodyedge":
		x := body_tl_client_x()
		if abs(x - 70) > 1e-9 {
			fmt.eprintfln("BODY_EDGE_MISMATCH body_tl_client_x=%.10f expected 70", x)
			os.exit(1)
		}
		fmt.println("BODY_EDGE_OK")
	case "alloc":
		run_alloc()
	case "pending":
		run_pending()
	case "recover":
		run_recover()
	case "join":
		run_join()
	case "reenter":
		run_reenter()
	case "nonfinite":
		run_nonfinite()
	case "dupcookie":
		run_dupcookie()
	case "gpuerror":
		run_gpuerror()
	case "geom":
		run_geom()
	case:
		fail("unknown mode")
	}
}
'''

HARNESS = HARNESS1 + HARNESS2


def f32bits(v):
    return struct.unpack("<I", struct.pack("<f", v))[0]


def build_harness(mirror, out_name, label):
    harness_dir = mirror / "harness"
    code, out = run(
        label + "-build",
        ["mise", "exec", "--", "odin", "build", str(harness_dir), "-vet", f"-out:{EVIDENCE / out_name}"],
    )
    expect(code == 0, f"harness build failed: {out[-2000:]}")
    return EVIDENCE / out_name


def stage_lean_vectors():
    scratch = EVIDENCE / "lean-scratch"
    scratch.mkdir()
    src = (ROOT / PKG / "proofs" / "SpacePaint.lean").read_text(encoding="utf-8")
    (scratch / "Eval.lean").write_text(src + "\n#eval SpacePaint.vectors\n", encoding="utf-8")
    code, out = run("lean-vectors", ["mise", "exec", "--", "lean", str(scratch / "Eval.lean")])
    expect(code == 0, f"lean vectors evaluation failed: {out[-2000:]}")
    want = [0, 67108864, 0, 1292, 1, 0, 0, 1, 2, 4, 1, 1, 0]
    found = None
    for line in out.splitlines():
        text = line.strip()
        if text.startswith("[") and text.endswith("]"):
            try:
                found = [int(part.strip()) for part in text[1:-1].split(",") if part.strip()]
            except ValueError:
                found = None
    expect(found == want, f"lean evaluated vectors {found} want {want}: {out[-2000:]}")


def stage_vectors():
    stage_lean_vectors()
    mirror = make_mirror("mirror")
    harness_dir = mirror / "harness"
    harness_dir.mkdir()
    (harness_dir / "main.odin").write_text(HARNESS, encoding="utf-8")
    # Stash the mirror path for the mutation stage.
    (EVIDENCE / "mirror.path").write_text(str(mirror), encoding="utf-8")
    harness_bin = build_harness(mirror, "harness", "harness")
    code, out = run("vectors", [harness_bin, "vectors"])
    expect(code == 0, f"vectors harness failed: {out[-2000:]}")
    vals = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 2:
            vals[parts[0]] = parts[1]
    lean_want = [0, 67108864, 0, 1292, 1, 0, 0, 1, 2, 4, 1, 1, 0]
    for i, want in enumerate(lean_want):
        got = vals.get(f"lean_{i}")
        expect(got is not None and int(got) == want,
               f"lean vector {i}: got {got} want {want}: {out[-2000:]}")
    expect(vals.get("book_ok") == "1", f"book boundary: {vals}")
    expect(vals.get("book_over") == "1", f"book over boundary: {vals}")
    expect(int(vals.get("pm1_r", "-1")) == 0, f"pm1 red not flushed: {vals}")
    expect(int(vals.get("pm1_a", "-1")) == f32bits(1e-20), f"pm1 alpha: {vals}")
    expect(int(vals.get("pm2_r", "-1")) == 0, f"pm2 red not flushed: {vals}")
    expect(int(vals.get("pm2_a", "-1")) == f32bits(1e-25), f"pm2 alpha: {vals}")
    expect(int(vals.get("pm3_r", "-1")) == 0 and int(vals.get("pm3_a", "-1")) == 0,
           f"subnormal alpha must clear rgb: {vals}")
    expect(vals.get("ratio256") == "1", f"ratio 256 must pass: {vals}")
    expect(vals.get("ratio257_ok") == "0", f"ratio 257 must fail: {vals}")
    expect(vals.get("sliver_ok") == "1" and vals.get("sliver_skip") == "1",
           f"sliver must skip: {vals}")
    expect(vals.get("distinct_skip") == "0", f"distinct must not skip: {vals}")
    expect(vals.get("tri_collinear_ok") == "0", f"collinear must fail: {vals}")
    expect(vals.get("tri_reversed_ok") == "1", f"reversed winding must pass: {vals}")
    expect(vals.get("tri_t1_degenerate") == "1" and vals.get("tri_t1_other_ok") == "1",
           f"isolated (0,1,2) degenerate triangle: {vals}")
    expect(vals.get("tri_t2_first_ok") == "1" and vals.get("tri_t2_degenerate") == "1",
           f"isolated (0,2,3) degenerate triangle: {vals}")
    body_x = float(vals.get("body_tl_x", "nan"))
    expect(abs(body_x - 70.0) < 1e-6, f"body left edge client x={body_x} want 70")
    expect(vals.get("da4096_ok") == "1", f"desired 4096 boundary: {vals}")
    expect(vals.get("da4097_capacity") == "1", f"desired 4097 capacity: {vals}")
    expect(vals.get("da_ratio64_ok") == "1", f"desired ratio 64 pass: {vals}")
    expect(vals.get("da_ratio128_capacity") == "1", f"desired ratio 128 capacity: {vals}")
    expect(vals.get("da_small_capacity") == "1", f"desired subpixel ratio capacity: {vals}")
    expect(vals.get("da_overflow_invalid") == "1", f"desired overflow invalid: {vals}")
    expect(vals.get("da_zero_invalid") == "1", f"desired zero invalid: {vals}")
    expect(abs(float(vals.get("dv_cm0", "nan")) - 1.0) < 1e-6,
           f"common-max vertex 0: {vals}")
    expect(abs(float(vals.get("dv_cm1", "nan")) - 0.01) < 1e-6,
           f"common-max must not divide independently: {vals}")
    expect(vals.get("dv_65536_ok") == "1", f"divide 65536 bound: {vals}")
    expect(vals.get("dv_65537_ok") == "0", f"divide 65537 bound: {vals}")
    expect(vals.get("dv_negw_ok") == "0", f"divide negative w: {vals}")
    expect(vals.get("dv_subnorm_ok") == "0", f"divide normalized subnormal: {vals}")
    expect(abs(float(vals.get("hc_ortho_cz", "nan")) - 0.5) < 1e-9,
           f"ortho centre depth: {vals}")
    expect(abs(float(vals.get("hc_persp_x", "nan")) + 10.0) < 1e-9,
           f"perspective corner x: {vals}")
    expect(abs(float(vals.get("hc_persp_z", "nan")) - (4500.0 / 499.0)) < 1e-6,
           f"perspective corner z: {vals}")
    expect(vals.get("hc_badspan_ok") == "0", f"hom clip empty span: {vals}")
    expect(vals.get("clip_partial_ok") == "1", f"clip partial overlap: {vals}")
    expect(vals.get("clip_edge_ok") == "0", f"clip touching edge empty: {vals}")
    expect(vals.get("clip_shape_rev_ok") == "0", f"clip reversed shape: {vals}")
    expect(int(vals.get("pmx_r", "-1")) == f32bits(0.25), f"pmx red bits: {vals}")
    expect(int(vals.get("pmx_g", "-1")) == f32bits(0.125), f"pmx green bits: {vals}")
    expect(int(vals.get("pmx_b", "-1")) == f32bits(0.5), f"pmx blue bits: {vals}")
    expect(int(vals.get("pmx_a", "-1")) == f32bits(0.5), f"pmx alpha bits: {vals}")
    expect(vals.get("pm_neg_ok") == "0", f"premultiply negative channel: {vals}")
    expect(vals.get("pm_over_ok") == "0", f"premultiply over-range alpha: {vals}")
    expect(vals.get("rsv_exact_ok") == "1", f"reserve exact bank fill: {vals}")
    expect(vals.get("rsv_over_ok") == "0", f"reserve one byte over: {vals}")
    expect(vals.get("book32_ok") == "1", f"book 32 small cells: {vals}")
    expect(vals.get("book33_ok") == "0", f"book 33 small cells: {vals}")
    expect(int(vals.get("pm_sub_r", "-1")) == 0 and int(vals.get("pm_sub_a", "-1")) == 0,
           f"nonzero subnormal alpha must clear all channels: {vals}")
    expect(vals.get("da_under_invalid") == "1", f"desired underflow invalid: {vals}")
    expect(abs(float(vals.get("lerp2_x", "nan")) - 20.0) < 1e-9,
           f"lerp extrapolation at t=2: {vals}")
    expect(abs(float(vals.get("hc_p0_w", "nan"))) < 1e-12,
           f"perspective depth0 w: {vals}")
    expect(abs(float(vals.get("hc_p0_z", "nan")) + (500.0 / 499.0)) < 1e-6,
           f"perspective depth0 z: {vals}")
    expect(vals.get("book_partial_ok") == "0"
           and int(vals.get("book_partial_count", "-1")) == 1
           and int(vals.get("book_partial_bytes", "-1")) == 4,
           f"book partial accumulation: {vals}")
    for mode, marker in [
        ("alloc", "ALLOC_SWEEP_OK"),
        ("pending", "PENDING_OK"),
        ("recover", "RECOVER_OK"),
        ("join", "JOIN_OK"),
        ("reenter", "REENTER_OK"),
        ("nonfinite", "NONFINITE_OK"),
        ("dupcookie", "DUP_OK"),
        ("gpuerror", "GPU_ERROR_OK"),
        ("geom", "GEOM_OK"),
    ]:
        code, out = run(f"gpu-{mode}", [harness_bin, mode])
        expect(code == 0 and marker in out, f"gpu mode {mode} failed: {out[-2000:]}")


BODY_EDGE_MUTATION = "body.left / plane.width"


def stage_mutations(enabled=True):
    mirror = Path((EVIDENCE / "mirror.path").read_text(encoding="utf-8").strip())
    harness_bin = EVIDENCE / "harness"
    code, out = run("bodyedge-baseline", [harness_bin, "bodyedge"])
    expect(code == 0 and "BODY_EDGE_OK" in out, f"baseline bodyedge failed: {out[-2000:]}")
    if not enabled:
        return
    target = mirror / "odin" / "space_paint" / "geometry.odin"
    original = (ROOT / PKG / "geometry.odin").read_text(encoding="utf-8")
    mutated = original.replace(BODY_EDGE_MUTATION, "0.0 / plane.width", 1)
    expect(mutated != original, "mutation anchor not found in geometry.odin")
    target.write_text(mutated, encoding="utf-8")
    mutant_bin = build_harness(mirror, "harness-mutant", "harness-mutant")
    code, out = run("bodyedge-mutant", [mutant_bin, "bodyedge"])
    expect(code != 0 and "BODY_EDGE_MISMATCH" in out,
           f"mutant bodyedge must fail at body edge: code={code} {out[-2000:]}")
    target.write_text(original, encoding="utf-8")
    restored_bin = build_harness(mirror, "harness", "harness-restored")
    code, out = run("bodyedge-restored", [restored_bin, "bodyedge"])
    expect(code == 0 and "BODY_EDGE_OK" in out, f"restored bodyedge failed: {out[-2000:]}")


if __name__ == "__main__":
    raise SystemExit(main())
