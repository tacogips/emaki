#+build darwin
package main

// External consumer for the finite reading-session media provider.
// Public Emaki packages only (via -collection:emaki=odin), plus core/base
// standard libraries. No vendor, fixture, internal or test-helper imports.

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"

import re "emaki:rich_editor"
import rich "emaki:rich"
import ri "emaki:rich_images"
import rp "emaki:rich_paint"
import rl "emaki:rich_layout"
import typography "emaki:typography"

failures := 0

// Live-allocation probe for the steady-state per-draw check (set in main).
cur_tracking: ^mem.Tracking_Allocator

live_allocs :: proc() -> int {
	if cur_tracking == nil {return -1}
	return len(cur_tracking.allocation_map)
}

// Cumulative allocations ever made (includes transient alloc/free pairs a
// retained-count check cannot see).
total_allocs :: proc() -> i64 {
	if cur_tracking == nil {return -1}
	return cur_tracking.total_allocation_count
}

check :: proc(cond: bool, msg: string) {
	if !cond {
		failures += 1
		fmt.eprintfln("FAIL %s", msg)
	}
}

checkf :: proc(cond: bool, format: string, args: ..any) {
	if !cond {
		failures += 1
		fmt.eprint("FAIL ")
		fmt.eprintfln(format, ..args)
	}
}

// ---------------------------------------------------------------------------
// Independent deterministic PNG encoder (stored zlib, own CRC). No fixtures.

put_be32 :: proc(d: ^[dynamic]u8, v: u32) {
	append(d, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

// png_solid_bytes builds an opaque solid RGBA PNG independently.
png_solid_bytes :: proc(w, h: int, px: [4]u8) -> []u8 {
	raw: [dynamic]u8
	defer delete(raw)
	for _ in 0 ..< h {
		append(&raw, 0)
		for _ in 0 ..< w {
			append(&raw, px[0], px[1], px[2], px[3])
		}
	}
	// zlib stored
	z: [dynamic]u8
	defer delete(z)
	append(&z, 0x78, 0x01)
	for off := 0; true; {
		n := min(len(raw) - off, 65535)
		final := off + n >= len(raw)
		append(&z, 1 if final else 0, u8(n), u8(n >> 8), u8(~n), u8((~n) >> 8))
		append(&z, ..raw[off:off + n])
		off += n
		if final {break}
	}
	sum1, sum2: u32 = 1, 0
	for b in raw {
		sum1 = (sum1 + u32(b)) % 65521
		sum2 = (sum2 + sum1) % 65521
	}
	// RFC 1950 Adler-32: (sum2 << 16) | sum1, big-endian.
	adler := (sum2 << 16) | sum1
	append(&z, u8(adler >> 24), u8(adler >> 16), u8(adler >> 8), u8(adler))

	out: [dynamic]u8
	append(&out, 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A)
	chunk :: proc(d: ^[dynamic]u8, kind: string, data: []u8) {
		put_be32(d, u32(len(data)))
		k := transmute([]u8)kind
		append(d, ..k)
		append(d, ..data)
		// crc over kind+data
		c: u32 = 0xFFFF_FFFF
		for b in k {
			c ~= u32(b)
			for _ in 0 ..< 8 {c = (c >> 1) ~ (0xEDB8_8320 & (0 - (c & 1)))}
		}
		for b in data {
			c ~= u32(b)
			for _ in 0 ..< 8 {c = (c >> 1) ~ (0xEDB8_8320 & (0 - (c & 1)))}
		}
		put_be32(d, ~c)
	}
	ihdr: [dynamic]u8
	defer delete(ihdr)
	put_be32(&ihdr, u32(w))
	put_be32(&ihdr, u32(h))
	append(&ihdr, 8, 6, 0, 0, 0)
	chunk(&out, "IHDR", ihdr[:])
	chunk(&out, "IDAT", z[:])
	chunk(&out, "IEND", nil)
	return out[:]
}

// ---------------------------------------------------------------------------
// Recorder (live tombstone after release; scalar copies only, no borrows)

MAX_EVENTS :: 256

Rect_S :: struct {x, y, width, height: f64}
Pixel_Box_S :: struct {left, top, right, bottom: int}

Draw_Event :: struct {
	view:         View_Snap,
	id:           u64,
	phase:        int,
	slot:         Rect_S,
	clip:         Rect_S,
	clip_px:      Pixel_Box_S,
	logical:      [2]f64,
	pixels:       [2]int,
	scale:        [2]f64,
	delegated_ok: bool,
	returned:     bool,
	uploads_at:   u64,
}

View_Snap :: struct {
	ok:           bool,
	found:        bool,
	raw:          rl.IRect,
	pub:          rl.IRect,
	viewport:     rl.IRect,
	panel_bounds: Rect_S,
	panel_clip:   Rect_S,
	gen:          u64,
	acked:        u64,
	content_key:  u64,
}

Recorder :: struct {
	orig:            rp.Media_Provider,
	panel:           ^re.Panel,
	store2:          ^rich.Rich_Store,
	set:             ^ri.Set,
	phase:           int,
	events:          [MAX_EVENTS]Draw_Event,
	event_count:     int,
	overflow:        bool,
	draw_calls:      int,
	delegate_calls:  int,
	handler_calls:   int,
	handler_bad_user: bool,
	expected_hc:     ^Handler_Ctx,
	dirty_after_replace: bool,
	handler_bad_key: bool,
	replace_err:     re.Error,
	replace_gen_before: u64,
	replace_gen_after:  u64,
	gen_at_entry:    u64,
	acked_at_entry:  u64,
	dirty_at_entry:  bool,
	current_at_entry: bool,
	dropped:         bool,
	fail_first:      bool,
	fail_after_replace: bool,
	first_phase1_done: bool,
	reentry_checked: bool,
	nested_status:   re.Reading_Session_Status,
	nested_err:      re.Error,
	nested_ok:       bool,
	nested_safe:     bool,
	nested_replace:  re.Error,
	nested_destroy:  re.Error,
	nested_side_effect: bool,
	released:        bool,
	late_calls:      int,
	snap0:           View_Snap,
	snap1:           View_Snap,
	got_snap1:       bool,
	seen1, seen2:    bool, // a delegated draw for this id already uploaded/encoded
	alloc_bad:       bool, // live allocations grew across a steady-state draw
	alloc_checked:   int,
}

Handler_Ctx :: struct {
	rec:   ^Recorder,
	magic: u64,
}

MAGIC :: u64(0x5245_4144_494E_4701)

snapshot_view :: proc(p: ^re.Panel, want_id: u64) -> View_Snap {
	v, ok := re.view(p)
	if !ok {return {}}
	s := View_Snap{ok = true, gen = p.generation, acked = p.acked, content_key = v.inputs.content_key}
	s.viewport = v.inputs.viewport
	s.panel_bounds = Rect_S{p.vp.bounds.x, p.vp.bounds.y, p.vp.bounds.width, p.vp.bounds.height}
	s.panel_clip = Rect_S{p.vp.clip.x, p.vp.clip.y, p.vp.clip.width, p.vp.clip.height}
	for m in v.raw_media {
		if m.id == want_id {s.raw = m.rect; s.found = true}
	}
	for m in v.media {
		if m.id == want_id {s.pub = m.rect; if !s.found {s.found = true}}
	}
	return s
}

count_draws :: proc(r: ^Recorder, id: u64, phase: int) -> int {
	n := 0
	for i in 0 ..< r.event_count {
		if r.events[i].id == id && r.events[i].phase == phase {n += 1}
	}
	return n
}

reading_handler :: proc(user: rawptr, p: ^re.Panel, key: re.Reading_Key) -> re.Error {
	hc := (^Handler_Ctx)(user)
	if hc == nil || hc.magic != MAGIC {
		return .Invalid
	}
	r := hc.rec
	if r.expected_hc != nil && user != r.expected_hc {
		r.handler_bad_user = true
	}
	r.handler_calls += 1
	if key != .Next {r.handler_bad_key = true}
	// Only the first key replaces the store. Later keys are no-op redraws
	// of the already-uploaded second image (steady-state mode).
	if r.handler_calls > 1 {return .None}
	r.snap0 = snapshot_view(p, 1)
	st := re.state(p)
	r.gen_at_entry = st.generation
	r.acked_at_entry = p.acked
	r.dirty_at_entry = st.dirty
	r.current_at_entry = st.current
	if count_draws(r, 1, 0) == 0 {
		r.dropped = true
		fmt.eprintfln("READING_MEDIA_PROVIDER_DROPPED no first provider draw before replacement uploads=%v", r.set.uploads if r.set != nil else 0)
	}
	r.replace_gen_before = st.generation
	r.replace_err = re.replace_reading(p, rich.PLACEHOLDER, r.store2)
	r.replace_gen_after = re.state(p).generation
	r.dirty_after_replace = re.state(p).dirty
	if r.replace_err == .None {
		r.phase = 1
	}
	return r.replace_err
}

dummy_handler :: proc(user: rawptr, p: ^re.Panel, key: re.Reading_Key) -> re.Error {
	return .None
}

// Recorder draw: encoder parameter type derived from rp.Media_Proc (no vendor import).
recorder_draw :: proc(
	user: rawptr,
	enc: intrinsics.type_proc_parameter_type(rp.Media_Proc, 1),
	draw: ^rp.Media_Draw,
) -> bool {
	r := (^Recorder)(user)
	if r == nil {
		return false
	}
	if r.released {
		r.late_calls += 1
		return false
	}
	r.draw_calls += 1
	// Guarded reentry probe on the very first draw only.
	if !r.reentry_checked && r.panel != nil {
		r.reentry_checked = true
		h_before := r.handler_calls
		d_before := r.draw_calls
		hc := Handler_Ctx{rec = r, magic = MAGIC}
		keys := [1]re.Reading_Key{.Next}
		nested := re.run_reading_session(
			r.panel, "nested", &hc, reading_handler, keys[:], 1000,
			rp.Media_Provider{user = r, draw = recorder_draw},
		)
		r.nested_status = nested.status
		r.nested_err = nested.err
		r.nested_ok = nested.ok
		r.nested_safe = nested.safe
		r.nested_replace = re.replace_reading(r.panel, rich.PLACEHOLDER, r.store2)
		r.nested_destroy = re.destroy(r.panel)
		if r.handler_calls != h_before || r.draw_calls != d_before {
			r.nested_side_effect = true
		}
	}
	// Steady-state allocation check: once this id has been drawn (uploaded),
	// a further delegated draw must not retain new live allocations. The
	// first draw of an id may lazily create the painter and upload.
	steady := (draw.id == 1 && r.seen1) || (draw.id == 2 && r.seen2)
	allocs_before := live_allocs()
	total_before := total_allocs()
	ok := r.orig.draw(r.orig.user, enc, draw)
	if steady && allocs_before >= 0 && total_before >= 0 {
		r.alloc_checked += 1
		if live_allocs() != allocs_before || total_allocs() != total_before {
			r.alloc_bad = true
		}
	}
	if ok {
		if draw.id == 1 {r.seen1 = true}
		if draw.id == 2 {r.seen2 = true}
	}
	r.delegate_calls += 1
	ret := ok
	is_first := r.draw_calls == 1
	if r.fail_first && is_first {
		ret = false
	}
	if r.fail_after_replace && r.phase == 1 && !r.first_phase1_done {
		r.first_phase1_done = true
		ret = false
	}
	if r.event_count < MAX_EVENTS {
		ev := &r.events[r.event_count]
		// AppKit may resize between draws. Retain only scalar geometry.
		ev.view = snapshot_view(r.panel, draw.id)
		ev.id = draw.id
		ev.phase = r.phase
		ev.slot = Rect_S{draw.slot.x, draw.slot.y, draw.slot.width, draw.slot.height}
		ev.clip = Rect_S{draw.clip.x, draw.clip.y, draw.clip.width, draw.clip.height}
		ev.clip_px = Pixel_Box_S{draw.clip_px.left, draw.clip_px.top, draw.clip_px.right, draw.clip_px.bottom}
		ev.logical = draw.logical
		ev.pixels = draw.pixels
		ev.scale = draw.scale
		ev.delegated_ok = ok
		ev.returned = ret
		ev.uploads_at = r.set.uploads if r.set != nil else 0
		r.event_count += 1
	} else {
		r.overflow = true
	}
	return ret
}

// Independent geometry: clamped ceil(edge/logical*pixels - 0.5)
edge_px :: proc(e, length: f64, pixels: int) -> int {
	v := math.ceil((e / length) * f64(pixels) - 0.5)
	if !(v > 0) {return 0}
	if v > f64(pixels) {return pixels}
	return int(v)
}

rect_intersect_s :: proc(a, b: Rect_S) -> Rect_S {
	x := max(a.x, b.x)
	y := max(a.y, b.y)
	r := min(a.x + a.width, b.x + b.width)
	bot := min(a.y + a.height, b.y + b.height)
	return Rect_S{x, y, max(r - x, 0), max(bot - y, 0)}
}

to_rect :: proc(ir: rl.IRect, ox, oy: f64) -> Rect_S {
	return Rect_S{f64(ir.x) + ox, f64(ir.y) + oy, f64(ir.w), f64(ir.h)}
}

verify_phase_geometry :: proc(r: ^Recorder, phase: int, id: u64, snap: View_Snap, label: string) {
	checkf(snap.ok, "%s view ok", label)
	checkf(snap.found, "%s media present in view", label)
	if !snap.ok || !snap.found {return}
	settled := false
	n := count_draws(r, id, phase)
	checkf(n >= 1, "%s at least one draw id=%v phase=%v count=%v", label, id, phase, n)
	for i in 0 ..< r.event_count {
		ev := r.events[i]
		if ev.phase != phase {continue}
		checkf(ev.id == id, "%s no cross-phase id ev_id=%v want=%v", label, ev.id, id)
		at_draw := ev.view
		checkf(at_draw.ok && at_draw.found, "%s layout at draw", label)
		checkf(at_draw.gen <= snap.gen, "%s generation order", label)
		if at_draw.gen == snap.gen {
			checkf(at_draw.content_key == snap.content_key && at_draw.raw == snap.raw && at_draw.pub == snap.pub &&
				at_draw.viewport == snap.viewport && at_draw.panel_bounds == snap.panel_bounds &&
				at_draw.panel_clip == snap.panel_clip, "%s settled geometry", label)
			settled = true
		}
		ox := at_draw.panel_bounds.x
		oy := at_draw.panel_bounds.y
		exp_slot := to_rect(at_draw.raw, ox, oy)
		exp_pub := to_rect(at_draw.pub, ox, oy)
		exp_vp := to_rect(at_draw.viewport, ox, oy)
		exp_clip := rect_intersect_s(rect_intersect_s(exp_slot, exp_pub), rect_intersect_s(exp_vp, rect_intersect_s(at_draw.panel_bounds, at_draw.panel_clip)))
		checkf(exp_slot.width > 0 && exp_slot.height > 0, "%s slot positive", label)
		checkf(exp_clip.height < exp_slot.height && exp_clip.height > 0, "%s strict partial clipping clip_h=%v slot_h=%v", label, exp_clip.height, exp_slot.height)
		checkf(ev.slot == exp_slot, "%s slot ev=%v exp=%v", label, ev.slot, exp_slot)
		checkf(ev.clip == exp_clip, "%s clip ev=%v exp=%v", label, ev.clip, exp_clip)
		checkf(ev.delegated_ok, "%s delegated true", label)
		checkf(ev.logical.x > 0 && ev.logical.y > 0 && ev.scale[0] > 0 && ev.scale[1] > 0 &&
			abs(f64(ev.pixels[0]) - ev.logical.x * ev.scale[0]) <= 2 &&
			abs(f64(ev.pixels[1]) - ev.logical.y * ev.scale[1]) <= 2, "%s logical/scale/pixels consistent", label)
		// clip_px via independent edge rule against logical/pixels of the event
		if ev.logical.x > 0 && ev.logical.y > 0 && ev.pixels[0] > 0 && ev.pixels[1] > 0 {
			exp_px := Pixel_Box_S{
				edge_px(ev.clip.x, ev.logical.x, ev.pixels[0]),
				edge_px(ev.clip.y, ev.logical.y, ev.pixels[1]),
				edge_px(ev.clip.x + ev.clip.width, ev.logical.x, ev.pixels[0]),
				edge_px(ev.clip.y + ev.clip.height, ev.logical.y, ev.pixels[1]),
			}
			checkf(ev.clip_px == exp_px, "%s clip_px ev=%v exp=%v", label, ev.clip_px, exp_px)
			checkf(exp_px.left < exp_px.right && exp_px.top < exp_px.bottom, "%s clip_px nonempty", label)
			checkf(exp_px.left >= 0 && exp_px.top >= 0 && exp_px.right <= ev.pixels[0] && exp_px.bottom <= ev.pixels[1], "%s clip_px in target", label)
		} else {
			checkf(false, "%s logical/pixels positive", label)
		}
	}
	checkf(settled, "%s draw of acknowledged generation", label)
}

// ---------------------------------------------------------------------------
// Scenario environment

Env :: struct {
	panel:  re.Panel,
	store1: rich.Rich_Store,
	store2: rich.Rich_Store,
	set:    ri.Set,
	png1:   []u8,
	png2:   []u8,
	rec:    Recorder,
	hc:     Handler_Ctx,
	id1:    u64,
	id2:    u64,
}

make_store :: proc(store: ^rich.Rich_Store, id: u64, mw, mh: f32, src: string) -> bool {
	rich.store_init(store)
	items := [1]rich.Rich_Element{{
		id = id, pos = 0, display = .Block,
		media = rich.Image{src = src, alt = ""},
		metrics = rich.clamp_metrics(mw, mh, mh),
	}}
	err := rich.store_restore(store, rich.PLACEHOLDER, nil, nil, items[:])
	checkf(err == .None, "store_restore id=%v err=%v", id, err)
	return err == .None
}

env_setup :: proc(e: ^Env) -> bool {
	e.png1 = png_solid_bytes(24, 12, {255, 0, 0, 255})
	e.png2 = png_solid_bytes(12, 24, {0, 0, 255, 255})
	check(len(e.png1) > 8 && len(e.png2) > 8 && len(e.png1) != len(e.png2), "png bytes distinct")
	id1, w1, h1 := ri.add(&e.set, e.png1, 101)
	id2, w2, h2 := ri.add(&e.set, e.png2, 102)
	e.id1, e.id2 = id1, id2
	checkf(id1 == 1 && w1 == 24 && h1 == 12, "add1 id=%v %vx%v", id1, w1, h1)
	checkf(id2 == 2 && w2 == 12 && h2 == 24, "add2 id=%v %vx%v", id2, w2, h2)
	ok1 := make_store(&e.store1, id1, 500, 900, "one")
	ok2 := make_store(&e.store2, id2, 620, 1000, "two")
	if !ok1 || !ok2 {return false}
	font, fstatus := typography.named_font("Helvetica")
	check(fstatus == .Ok, "named_font Helvetica")
	style := re.Style{
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1, wrap = true, cursor = .Bar,
		foreground = {0, 0, 0, 1}, caret = {0, 0, 0, 1}, composition = {0.2, 0.2, 0.9, 1},
	}
	err := re.init(&e.panel, rich.PLACEHOLDER, &e.store1, style)
	checkf(err == .None, "panel init err=%v", err)
	return err == .None
}

env_teardown :: proc(e: ^Env) {
	derr := re.destroy(&e.panel)
	checkf(derr == .None, "panel destroy err=%v", derr)
	ri.destroy(&e.set)
	rich.store_destroy(&e.store1)
	rich.store_destroy(&e.store2)
	delete(e.png1)
	delete(e.png2)
	e.rec.released = true
}

provider_for :: proc(e: ^Env) -> rp.Media_Provider {
	e.rec.orig = ri.provider(&e.set)
	e.rec.panel = &e.panel
	e.rec.store2 = &e.store2
	e.rec.set = &e.set
	e.hc = Handler_Ctx{rec = &e.rec, magic = MAGIC}
	e.rec.expected_hc = &e.hc
	return rp.Media_Provider{user = &e.rec, draw = recorder_draw}
}

run_happy :: proc(do_tombstone: bool) {
	e: Env
	if !env_setup(&e) {return}
	prov := provider_for(&e)
	keys := [1]re.Reading_Key{.Next}
	res := re.run_reading_session(&e.panel, "reading media", &e.hc, reading_handler, keys[:], 10000, prov)
	pst := re.state(&e.panel)
	fmt.eprintfln("happy result status=%v err=%v ok=%v safe=%v actions=%v presentations=%v last_seq=%v last_gen=%v draws=%v uploads=%v handler=%v steady_alloc_checked=%v alloc_bad=%v panel_gen=%v acked=%v dirty=%v current=%v", res.status, res.err, res.ok, res.safe, res.actions, res.presentations, res.last_sequence, res.last_generation, e.rec.draw_calls, e.set.uploads, e.rec.handler_calls, e.rec.alloc_checked, e.rec.alloc_bad, pst.generation, e.panel.acked, pst.dirty, pst.current)
	check(res.status == .Success, "happy status Success")
	check(res.err == .None, "happy err None")
	check(res.ok && res.safe, "happy ok safe")
	check(res.actions == 1, "happy actions=1")
	check(res.presentations == 2, "happy presentations=2")
	check(res.last_sequence >= 2, "happy last_sequence>=2")
	check(!e.rec.handler_bad_key, "happy handler key Next")
	check(!e.rec.handler_bad_user, "happy handler original context")
	check(e.rec.dirty_after_replace, "happy dirty after replace")
	check(e.rec.handler_calls == 1, "happy exactly one handler")
	check(e.rec.replace_err == .None, "happy replace_reading None")
	check(e.rec.replace_gen_after > e.rec.replace_gen_before, "happy generation advanced on replace")
	check(e.rec.gen_at_entry == e.rec.acked_at_entry, "happy entry acked==generation")
	check(!e.rec.dirty_at_entry, "happy entry clean")
	check(e.rec.current_at_entry, "happy entry current")
	check(e.rec.reentry_checked, "happy reentry checked")
	check(e.rec.nested_status == .Busy, "happy nested session Busy")
	check(e.rec.nested_err == .Busy && e.rec.nested_safe && !e.rec.nested_ok, "happy nested Busy safe !ok")
	check(e.rec.nested_replace == .Busy, "happy nested replace Busy")
	check(e.rec.nested_destroy == .Busy, "happy nested destroy Busy")
	check(!e.rec.nested_side_effect, "happy no recursive handler/draw")
	check(!e.rec.overflow, "happy no recorder overflow")
	check(!e.rec.alloc_bad, "happy no retained allocation across steady-state draws")
	check(e.set.uploads == 2, "happy uploads 1 then 2 (total 2)")
	{
		first1, first2: u64
		for i in 0 ..< e.rec.event_count {
			if e.rec.events[i].id == 1 && first1 == 0 {first1 = e.rec.events[i].uploads_at}
			if e.rec.events[i].id == 2 && first2 == 0 {first2 = e.rec.events[i].uploads_at}
		}
		checkf(first1 == 1, "happy first id1 upload ordinal=%v", first1)
		checkf(first2 == 2, "happy first id2 upload ordinal=%v", first2)
	}
	// uploads ordering: first phase1 event already uploads>=1, phase2 reaches 2
	verify_phase_geometry(&e.rec, 0, 1, e.rec.snap0, "phase0")
	// phase1 snapshot from current view before destruction
	e.rec.snap1 = snapshot_view(&e.panel, 2)
	e.rec.got_snap1 = true
	verify_phase_geometry(&e.rec, 1, 2, e.rec.snap1, "phase1")
	st := re.state(&e.panel)
	check(!st.dirty, "final clean")
	check(st.current, "final current")
	check(res.last_generation == st.generation, "final generation matches last_generation")
	check(e.panel.acked == st.generation, "final acked==generation")
	if e.rec.dropped {
		check(false, "READING_MEDIA_PROVIDER_DROPPED detected")
	}
	// snapshot tombstone counters before release
	draws_before := e.rec.draw_calls
	events_before := e.rec.event_count
	handler_before := e.rec.handler_calls
	env_teardown(&e)
	check(e.rec.released, "tombstone released flag")
	if do_tombstone {
		// Another bounded window in-process; tombstone recorder must stay untouched.
		e2: Env
		if env_setup(&e2) {
			keys2 := [0]re.Reading_Key{}
			res2 := re.run_reading_session(&e2.panel, "second window", rawptr(nil), dummy_handler, keys2[:], 10000)
			checkf(res2.status == .Success && res2.ok && res2.safe, "second window success st=%v ok=%v safe=%v", res2.status, res2.ok, res2.safe)
			env_teardown(&e2)
		}
		check(e.rec.draw_calls == draws_before, "tombstone draw counters unchanged")
		check(e.rec.event_count == events_before, "tombstone events unchanged")
		check(e.rec.handler_calls == handler_before, "tombstone handler unchanged")
		check(e.rec.late_calls == 0, "no late callback after release")
	}
}

// Steady-state redraw: first Next replaces the store (id 1 -> id 2 upload);
// the second Next is a no-op handler key that still demands a fresh settled
// presentation, redrawing the already-uploaded id 2. That redraw must make
// zero allocations, retained or transient.
run_steady :: proc() {
	e: Env
	if !env_setup(&e) {return}
	prov := provider_for(&e)
	keys := [2]re.Reading_Key{.Next, .Next}
	res := re.run_reading_session(&e.panel, "reading media steady", &e.hc, reading_handler, keys[:], 10000, prov)
	pst := re.state(&e.panel)
	fmt.eprintfln("steady result status=%v err=%v ok=%v safe=%v actions=%v presentations=%v last_seq=%v draws=%v uploads=%v handler=%v steady_alloc_checked=%v alloc_bad=%v panel_gen=%v acked=%v dirty=%v current=%v", res.status, res.err, res.ok, res.safe, res.actions, res.presentations, res.last_sequence, e.rec.draw_calls, e.set.uploads, e.rec.handler_calls, e.rec.alloc_checked, e.rec.alloc_bad, pst.generation, e.panel.acked, pst.dirty, pst.current)
	check(res.status == .Success && res.err == .None && res.ok && res.safe, "steady success")
	check(res.actions == 2, "steady actions=2")
	check(res.presentations == 3, "steady presentations=3")
	check(res.last_sequence >= 3, "steady last_sequence>=3")
	check(e.rec.handler_calls == 2, "steady two handlers")
	check(!e.rec.handler_bad_key && !e.rec.handler_bad_user, "steady handler key/user")
	check(e.rec.replace_err == .None, "steady replace None")
	check(!e.rec.dropped, "steady provider not dropped")
	check(e.set.uploads == 2, "steady uploads still 2 after redraw")
	check(count_draws(&e.rec, 1, 0) >= 1, "steady id1 drawn")
	check(count_draws(&e.rec, 2, 1) >= 2, "steady id2 redrawn after upload")
	check(e.rec.alloc_checked >= 1, "steady alloc checked at least once")
	check(!e.rec.alloc_bad, "steady no retained/transient allocation across redraw")
	check(!e.rec.overflow, "steady no recorder overflow")
	verify_phase_geometry(&e.rec, 0, 1, e.rec.snap0, "steady-phase0")
	e.rec.snap1 = snapshot_view(&e.panel, 2)
	e.rec.got_snap1 = true
	verify_phase_geometry(&e.rec, 1, 2, e.rec.snap1, "steady-phase1")
	st := re.state(&e.panel)
	check(!st.dirty && st.current, "steady final clean current")
	check(res.last_generation == st.generation && e.panel.acked == st.generation, "steady final generation/ack")
	draws_before := e.rec.draw_calls
	env_teardown(&e)
	check(e.rec.late_calls == 0, "steady no late callback after release")
	check(e.rec.draw_calls == draws_before, "steady tombstone draws unchanged")
}

run_nil_variant :: proc(seven_arg: bool) {
	e: Env
	if !env_setup(&e) {return}
	_ = provider_for(&e) // recorder exists but its draw is never invoked below
	keys := [0]re.Reading_Key{}
	res: re.Reading_Session_Result
	if seven_arg {
		// Non-nil media.user with a nil draw callback: slots stay empty.
		res = re.run_reading_session(&e.panel, "nil draw", rawptr(nil), dummy_handler, keys[:], 10000, rp.Media_Provider{user = &e.rec, draw = nil})
	} else {
		res = re.run_reading_session(&e.panel, "nil provider", rawptr(nil), dummy_handler, keys[:], 10000)
	}
	nst := re.state(&e.panel)
	fmt.eprintfln("nil result seven_arg=%v status=%v err=%v ok=%v safe=%v actions=%v presentations=%v last_seq=%v uploads=%v draws=%v panel_gen=%v acked=%v dirty=%v current=%v", seven_arg, res.status, res.err, res.ok, res.safe, res.actions, res.presentations, res.last_sequence, e.set.uploads, e.rec.draw_calls, nst.generation, e.panel.acked, nst.dirty, nst.current)
	check(res.status == .Success && res.err == .None && res.ok && res.safe, "nil success")
	check(res.actions == 0 && res.presentations == 1, "nil actions0 presentations1")
	check(res.last_sequence >= 1, "nil last_sequence>=1")
	check(e.set.uploads == 0, "nil no upload")
	check(e.rec.draw_calls == 0, "nil no draw")
	check(!nst.dirty && nst.current, "nil final clean current")
	check(e.panel.acked == nst.generation && res.last_generation == nst.generation, "nil final ack/generation")
	env_teardown(&e)
}

run_nil_provider :: proc() {
	run_nil_variant(false)
	run_nil_variant(true)
}

run_fail_first :: proc() {
	e: Env
	if !env_setup(&e) {return}
	e.rec.fail_first = true
	prov := provider_for(&e)
	keys := [1]re.Reading_Key{.Next}
	res := re.run_reading_session(&e.panel, "fail first", &e.hc, reading_handler, keys[:], 10000, prov)
	fmt.eprintfln("fail-first result status=%v err=%v ok=%v safe=%v actions=%v presentations=%v draws=%v", res.status, res.err, res.ok, res.safe, res.actions, res.presentations, e.rec.draw_calls)
	check(res.status == .Host_Error, "fail-first Host_Error")
	check(res.err == .Paint, "fail-first Paint")
	check(res.safe && !res.ok, "fail-first safe !ok")
	check(res.actions == 0 && res.presentations == 0, "fail-first (0,0)")
	check(e.rec.handler_calls == 0, "fail-first no handler")
	check(e.rec.draw_calls == 1, "fail-first exactly one draw, no retry after rejection")
	check(e.rec.delegate_calls == 1, "fail-first exactly one delegation")
	check(e.set.uploads >= 1, "fail-first upload happened before rejection")
	env_teardown(&e)
	check(e.rec.late_calls == 0, "fail-first no later callback after release")
}

run_fail_second :: proc() {
	e: Env
	if !env_setup(&e) {return}
	e.rec.fail_after_replace = true
	prov := provider_for(&e)
	keys := [1]re.Reading_Key{.Next}
	res := re.run_reading_session(&e.panel, "fail second", &e.hc, reading_handler, keys[:], 10000, prov)
	fmt.eprintfln("fail-second result status=%v err=%v ok=%v safe=%v actions=%v presentations=%v draws=%v handler=%v", res.status, res.err, res.ok, res.safe, res.actions, res.presentations, e.rec.draw_calls, e.rec.handler_calls)
	check(res.status == .Host_Error, "fail-second Host_Error")
	check(res.err == .Paint, "fail-second Paint")
	check(res.safe && !res.ok, "fail-second safe !ok")
	check(res.actions == 1 && res.presentations == 1, "fail-second (1,1)")
	check(e.rec.handler_calls == 1, "fail-second one handler")
	check(count_draws(&e.rec, 2, 1) == 1, "fail-second exactly one phase1 draw, no retry after rejection")
	check(e.rec.draw_calls == count_draws(&e.rec, 1, 0) + 1, "fail-second no draw beyond phase0 draws plus the rejected one")
	env_teardown(&e)
	check(e.rec.late_calls == 0, "fail-second no later callback after release")
}

// Observer callbacks (minimal, counting only)
Obs_Ctx :: struct {invalidated, layouts: int}
obs_invalidated :: proc(user: rawptr, items: []rich.Rich_Element, replaced: bool) {
	(^Obs_Ctx)(user).invalidated += 1
}
obs_layout :: proc(user: rawptr, view: rl.View, items: []rich.Rich_Element, viewport: re.Viewport, generation: u64) {
	(^Obs_Ctx)(user).layouts += 1
}

run_observer :: proc() {
	e: Env
	if !env_setup(&e) {return}
	prov := provider_for(&e)
	// Failed setup acquires nothing and draws nothing (preflight, no window).
	{
		keys := [1]re.Reading_Key{.Next}
		r_nil := re.run_reading_session(&e.panel, "x", &e.hc, nil, keys[:], 1000, prov)
		check(r_nil.status == .Invalid && r_nil.safe, "preflight nil handler Invalid")
		r_to := re.run_reading_session(&e.panel, "x", &e.hc, reading_handler, keys[:], 0, prov)
		check(r_to.status == .Invalid && r_to.safe, "preflight timeout 0 Invalid")
		many := [257]re.Reading_Key{}
		r_ov := re.run_reading_session(&e.panel, "x", &e.hc, reading_handler, many[:], 1000, prov)
		check(r_ov.status == .Overflow && r_ov.safe, "preflight 257 keys Overflow")
		r_np := re.run_reading_session(nil, "x", &e.hc, reading_handler, keys[:], 1000, prov)
		check(r_np.status == .Invalid && r_np.safe, "preflight nil panel Invalid")
		check(e.rec.draw_calls == 0 && e.rec.handler_calls == 0, "preflight no callback")
	}
	obs_ctx: Obs_Ctx
	observer := re.Media_Observer{user = &obs_ctx, invalidated = obs_invalidated, layout = obs_layout}
	aerr := re.attach_media_observer(&e.panel, observer)
	checkf(aerr == .None, "observer attach err=%v", aerr)
	keys := [1]re.Reading_Key{.Next}
	res := re.run_reading_session(&e.panel, "observer", &e.hc, reading_handler, keys[:], 10000, prov)
	fmt.eprintfln("observer result status=%v err=%v draws=%v", res.status, res.err, e.rec.draw_calls)
	check(res.status == .Busy && res.err == .Busy, "observer session Busy")
	check(e.rec.draw_calls == 0, "observer no draw before rejection")
	check(e.rec.handler_calls == 0, "observer no handler")
	derr := re.detach_media_observer(&e.panel, &obs_ctx)
	checkf(derr == .None, "observer detach err=%v", derr)
	env_teardown(&e)
}

// Reproduce two layout generations in the same chapter without relying on
// AppKit delivering resize callbacks at a particular time.
resize_trace :: proc(corrupt: bool) {
	r := Recorder{event_count = 2}
	for i in 0 ..< 2 {
		w := i32(756 - i * 192)
		g := u64(i + 1)
		v := View_Snap{
			ok = true, found = true, gen = g, content_key = g,
			raw = {0, 0, w, 900}, pub = {0, 0, w, 656},
			viewport = {0, 0, w, 656},
			panel_bounds = {32, 32, f64(w), 656},
			panel_clip = {32, 32, f64(w), 656},
		}
		r.events[i] = {
			view = v, id = 1, delegated_ok = true,
			slot = {32, 32, f64(w), 900}, clip = {32, 32, f64(w), 656},
			logical = {f64(w + 64), 720}, pixels = {2 * int(w + 64), 1440},
			scale = {2, 2}, clip_px = {64, 64, 2 * int(w + 32), 1376},
		}
	}
	if corrupt {r.events[0].slot.width = r.events[1].slot.width}
	final := r.events[1].view
	final.acked = final.gen
	verify_phase_geometry(&r, 0, 1, final, "resize")
}

main :: proc() {
	tracking: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, context.allocator)
	context.allocator = mem.tracking_allocator(&tracking)
	cur_tracking = &tracking
	defer mem.tracking_allocator_destroy(&tracking)

	mode := "happy"
	if len(os.args) > 1 {mode = os.args[1]}
	switch mode {
	case "resize", "resize-wrong":
		resize_trace(mode == "resize-wrong")
	case "happy":
		run_happy(true)
	case "steady":
		run_steady()
	case "nilprovider":
		run_nil_provider()
	case "fail-first":
		run_fail_first()
	case "fail-second":
		run_fail_second()
	case "observer":
		run_observer()
	case:
		check(false, "unknown mode")
		fmt.eprintfln("unknown mode %s", mode)
	}
	// Allocation checks after all cleanup in the scenarios.
	leaks := len(tracking.allocation_map)
	bad := len(tracking.bad_free_array)
	checkf(leaks == 0, "tracking leaks=%v", leaks)
	checkf(bad == 0, "tracking bad frees=%v", bad)
	if failures > 0 {
		fmt.eprintfln("READING_MEDIA_FAIL mode=%s failures=%v", mode, failures)
		os.exit(1)
	}
	fmt.eprintfln("READING_MEDIA_OK mode=%s", mode)
}
