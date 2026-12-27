#+build darwin
package main

// Offscreen A/B benchmark for `odin/diagram_view` comparing the scalar production
// `dv.view_encode` (A) against the evaluated 127-sprite batched candidate (B) on the exact
// same prepared `View` generation, device, queue, target and sprites.
//
// Build and run from checkout root:
//   odin build odin/diagram_view/bench_interleave -vet -o:speed -out:.raven/diagram-interleave-bench
//   env MTL_DEBUG_LAYER=0 .raven/diagram-interleave-bench [--scale 1|2|both] [--case all|<name>]
//       [--warmup 30] [--pairs 120] [--raw-dir .raven/raw-run1]
//
// Prebuilt preparation, BGRA readback parity verification, observed counting and allocation
// checks run outside timing. Timing uses warmed AB/BA alternating pairs, one command per
// sample, no readback and no observation during timing.
//
// Every GPU resource comes from vendor/gekko/gputest and vendor/gekko/gpu: this program holds
// no native handle, selector, descriptor, blit or instrumentation of its own. Diagnostic
// counts are read from `gputest.observe`, never derived from frame histograms.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import dg "../../diagram"
import dv ".."
import NS "core:sys/darwin/Foundation"
import gpu "../../../vendor/gekko/gpu"
import gputest "../../../vendor/gekko/gputest"
import paths "../../../vendor/gekko/paths"
import text "../../../vendor/gekko/text"

LW :: 800.0
LH :: 600.0
DENSE_TARGET_SPRITES :: 260

Route :: enum {
	Scalar_A,
	Batched_B,
}

Case_Id :: enum {
	Dense_Labels,
	Singleton_Spans,
	Mixed_Spans,
	Geometry_Only,
}

case_name :: proc(c: Case_Id) -> string {
	switch c {
	case .Dense_Labels:    return "dense-labels"
	case .Singleton_Spans: return "singleton-spans"
	case .Mixed_Spans:     return "mixed-spans"
	case .Geometry_Only:   return "geometry-only"
	}
	return "unknown"
}

Config :: struct {
	scale_mode:  int, // 0 = both, 1 = 1x, 2 = 2x
	case_filter: string,
	warmup:      int,
	pairs:       int,
	raw_dir:     string,
}

// The fixture owns the renderer. Host lives at one stable address on the creating thread.
Host :: struct {
	fixture:      gputest.Fixture,
	path_painter: paths.Painter,
	text_painter: text.Painter,
	view:         dv.View,
}

Span_Histogram :: struct {
	quad_spans:         int,
	path_spans:         int,
	sprite_spans:       int,
	total_quads:        int,
	total_paths:        int,
	total_sprites:      int,
	sprite_len_1:       int,
	sprite_len_2_127:   int,
	sprite_len_gt_127:  int,
	sprite_min_len:     int,
	sprite_max_len:     int,
}

// Observed, never estimated: every field is summed from the events of one observed pass.
Encode_Counts :: struct {
	passes:         u64,
	quad_draws:     u64,
	path_draws:     u64,
	sprite_draws:   u64,
	sprite_uploads: u64,
	sprite_bytes:   u64,
}

Sample :: struct {
	cpu_ms:   f64,
	gpu_ms:   f64,
	complete: bool,
	timed:    bool,
	bad_ts:   bool,
}

Pair_Record :: struct {
	idx:    int,
	order:  string, // "AB" or "BA"
	a:      Sample,
	b:      Sample,
	cpu_dp: f64, // 100 * (B - A) / A
	gpu_dp: f64,
}

// ---------------------------------------------------------------------------------------
// Benchmark-only 127-sprite batched candidate mirroring `interleave-design.md`.
// Identical preflight, span traversal, full-clip restoration and submission accounting
// as production scalar `dv.view_encode`. Constants are uploaded once per chunk of a span;
// every sprite still binds its own texture and clip and draws at its own record index.
// ---------------------------------------------------------------------------------------

// The published batch bound is the one this candidate uploads.
#assert(text.PREPARED_BATCH_CAP == 127)
#assert(size_of(text.Sprite_Constants) == 32)
#assert(align_of(text.Sprite_Constants) == 16)
#assert(offset_of(text.Sprite_Constants, rect) == 0)
#assert(offset_of(text.Sprite_Constants, origin) == 16)
#assert(offset_of(text.Sprite_Constants, size) == 24)
#assert(size_of([text.PREPARED_BATCH_CAP]text.Sprite_Constants) == 4064)
#assert(size_of([text.PREPARED_BATCH_CAP]text.Sprite_Constants) < 4096)

view_usable_ref :: #force_inline proc(v: ^dv.View) -> bool {
	if v == nil || !v.ready || v.renderer == nil {return false}
	r := v.renderer
	return gpu.ready(r) && paths.bound_to(v.path_painter, r) && text.bound_to(v.text_painter, r)
}

to_error_paths_ref :: proc(e: paths.Error) -> dv.Error {
	switch e {
	case .None:        return .None
	case .Limit:       return .Limit
	case .Allocation:  return .Allocation
	case .Metal:       return .Metal
	case .Not_Ready:   return .Not_Ready
	case .Bad_Input, .Unsupported_Target, .Already_Initialized:
		return .Paths
	}
	return .Paths
}

emit_sprite_span_batched_candidate :: proc(enc: ^gpu.Encoder, ops: []dv.Sprite_Op) {
	consts: [text.PREPARED_BATCH_CAP]text.Sprite_Constants = ---
	off := 0
	rem := len(ops)
	for rem > 0 {
		k := min(rem, text.PREPARED_BATCH_CAP)
		chunk := ops[off:off + k]
		for j in 0 ..< k {consts[j] = chunk[j].consts}
		text.upload_prepared_constants(enc, consts[:k])
		for j in 0 ..< k {
			op := &chunk[j]
			text.draw_prevalidated_at(enc, &op.rec.sprite, &op.prepared, j)
		}
		off += k
		rem -= k
	}
}

view_encode_batched_candidate :: proc(v: ^dv.View, enc: ^gpu.Encoder, target: paths.Target) -> (sub: dv.Submission, err: dv.Error) {
	if !view_usable_ref(v) {return {}, .Not_Ready}
	f := v.current
	if f == nil {return {}, .Not_Ready}
	if enc == nil {return {}, .Bad_Input}
	if f.target != target {return {}, .Stale}
	if !gpu.owns_encoder(v.renderer, enc) {return {}, .Metal}
	if e := dv.validate_frame(v, f); e != .None {return {}, e}
	if len(f.spans) == 0 {return {}, .None}
	if perr := paths.validate_draws(v.path_painter, target, f.draws[:]); perr != .None {return {}, to_error_paths_ref(perr)}

	gpu.reset_clip(enc, target.pixels)
	for sp in f.spans {
		switch sp.kind {
		case .Quads:
			gpu.emit_quads(v.renderer, enc, target.logical, target.pixels, f.quads[sp.first:sp.first + sp.count], nil)
		case .Paths:
			if perr := paths.emit_paths(v.path_painter, enc, target, f.draws[sp.first:sp.first + sp.count]); perr != .None {
				gpu.reset_clip(enc, target.pixels)
				return {}, to_error_paths_ref(perr)
			}
		case .Sprites:
			if !text.bind_prepared(v.text_painter, enc) {return {}, .Metal}
			if sp.count == 1 {
				op := &f.sprites[sp.first]
				text.emit_prevalidated(enc, &op.rec.sprite, &op.prepared)
			} else {
				#force_no_inline emit_sprite_span_batched_candidate(enc, f.sprites[sp.first:sp.first + sp.count])
			}
			gpu.reset_clip(enc, target.pixels)
		}
	}
	gpu.reset_clip(enc, target.pixels)
	f.in_flight += 1
	v.stats.encodes += 1
	return dv.Submission{frame = f}, .None
}

// The one encode entry shared by parity, observation, allocation and timing runs. The caller
// owns the encoder and ends it.
encode_route :: proc(h: ^Host, enc: ^gpu.Encoder, target: paths.Target, route: Route) -> (sub: dv.Submission, err: dv.Error) {
	switch route {
	case .Scalar_A:
		return dv.view_encode(&h.view, enc, target)
	case .Batched_B:
		return view_encode_batched_candidate(&h.view, enc, target)
	}
	return {}, .Bad_Input
}

// ---------------------------------------------------------------------------------------
// Checked command helpers over gputest (outside timing).
// ---------------------------------------------------------------------------------------

expect_ok :: proc(what: string, st: gputest.Status) -> bool {
	if st != .Ok {
		fmt.eprintfln("  gputest.%s: %v", what, st)
		return false
	}
	return true
}

// Discards unsubmitted work. Safe on an already empty command; never used after commit.
discard_checked :: proc(k: ^gputest.Command) {
	expect_ok("discard", gputest.discard(k))
}

// Waits to a terminal status. `.Pending` keeps the pin and permits another wait.
wait_terminal :: proc(k: ^gputest.Command) -> gputest.Status {
	st := gputest.wait(k)
	for st == .Pending {
		st = gputest.wait(k)
	}
	return st
}

// Ends the fixture encoder, stages, submits, waits to a terminal status and takes tightly
// packed top-down BGRA (4 * w * h bytes, caller deletes). Unsubmitted work is discarded;
// submitted work is waited and closed. Every path leaves `k` empty.
readback_bgra :: proc(k: ^gputest.Command, size: [2]int) -> (bytes: []u8, ok: bool) {
	if !expect_ok("end", gputest.end(k)) {
		discard_checked(k)
		return
	}
	if !expect_ok("stage_bgra", gputest.stage_bgra(k, size)) {
		discard_checked(k)
		return
	}
	if !expect_ok("commit", gputest.commit(k)) {
		discard_checked(k)
		return
	}
	waited := expect_ok("wait", wait_terminal(k))
	if waited {
		got, tst := gputest.take_bgra(k)
		if expect_ok("take_bgra", tst) && len(got) == 4 * size.x * size.y {
			bytes = got
		} else if got != nil {
			delete(got)
		}
	}
	closed := expect_ok("close", gputest.close(k))
	ok = waited && closed && bytes != nil
	if !ok && bytes != nil {
		delete(bytes)
		bytes = nil
	}
	return
}

// ---------------------------------------------------------------------------------------
// Observed counting (outside timing). The diagnostic command goes through gputest.observe:
// its events are the only source of the counts.
// ---------------------------------------------------------------------------------------

Observe_Ctx :: struct {
	h:      ^Host,
	pass:   ^gpu.Pass, // configured by gputest.pass for this command only
	target: paths.Target,
	route:  Route,
	sub:    dv.Submission, // caller storage, kept even if the callback later fails
	err:    dv.Error,
	opened: int,
	ended:  int,
}

// Synchronous callback. Uses only the borrowed command and the configured pass: no owner call
// and nothing escapes. A successful open is always ended.
observed_callback :: proc(cmd: ^gpu.Command, user: rawptr) -> bool {
	c := (^Observe_Ctx)(user)
	enc := gpu.begin_overlay(cmd, c.pass)
	if enc == nil {return false}
	c.opened += 1
	c.sub, c.err = encode_route(c.h, enc, c.target, c.route)
	gpu.end_overlay(enc)
	c.ended += 1
	return c.err == .None
}

// Checked upper bound of events for one encode of the frame: two delimiters, up to two events
// per quad or sprite and three per path draw.
events_bound :: proc(f: ^dv.Frame) -> (n: int, ok: bool) {
	n = 2
	terms := [3][2]int{{len(f.quads), 2}, {len(f.sprites), 2}, {len(f.draws), 3}}
	for t in terms {
		if t[0] < 0 || t[0] > (max(int) - n) / t[1] {return 0, false}
		n += t[0] * t[1]
	}
	return n, true
}

add_checked :: proc(dst: ^u64, v: u64, ok: ^bool) {
	r := dst^ + v
	if r < dst^ {ok^ = false}
	dst^ = r
}

Parsed :: struct {
	counts:         gputest.Counts, // recomputed from the events
	quad_draws:     u64, // summed instances of quad groups
	path_draws:     u64,
	sprite_draws:   u64,
	sprite_uploads: u64,
	sprite_bytes:   u64,
}

// Parses the written prefix with checked lookahead. Encoder 1 throughout, one initial Open and
// one final End; the interior is consumed in paint order as quad, path and sprite groups only.
parse_events :: proc(ev: []gputest.Event) -> (p: Parsed, msg: string) {
	n := len(ev)
	if n < 2 {return {}, "fewer than two events"}
	if ev[0].kind != .Open || ev[0].encoder != 1 {return {}, "first event is not Open of encoder 1"}
	if ev[n - 1].kind != .End || ev[n - 1].encoder != 1 {return {}, "last event is not End of encoder 1"}

	sums_ok := true
	for e in ev {
		if e.encoder != 1 {return {}, "event on an encoder other than 1"}
		switch e.kind {
		case .Open:
			add_checked(&p.counts.opens, 1, &sums_ok)
		case .End:
			add_checked(&p.counts.ends, 1, &sums_ok)
		case .Vertex:
			add_checked(&p.counts.vertex_calls, 1, &sums_ok)
			add_checked(&p.counts.vertex_bytes, e.length, &sums_ok)
		case .Fragment:
			add_checked(&p.counts.fragment_calls, 1, &sums_ok)
			add_checked(&p.counts.fragment_bytes, e.length, &sums_ok)
		case .Draw:
			add_checked(&p.counts.draws, 1, &sums_ok)
			add_checked(&p.counts.instances, 1, &sums_ok)
		case .Draw_Instanced:
			add_checked(&p.counts.draws, 1, &sums_ok)
			add_checked(&p.counts.instances, e.instances, &sums_ok)
		}
	}
	if !sums_ok {return {}, "event sums overflow"}
	if p.counts.opens != 1 || p.counts.ends != 1 {return {}, "not exactly one Open and one End"}

	last := n - 1 // index of the final End
	i := 1
	for i < last {
		v := ev[i]
		if v.kind != .Vertex || v.index != 0 || v.length == 0 {return {}, "group does not start with a positive upload at slot 0"}
		if i + 1 >= last {return {}, "truncated group after upload"}
		nx := ev[i + 1]
		switch nx.kind {
		case .Draw_Instanced:
			if nx.start != 0 || nx.vertices != 4 || nx.instances < 1 || nx.instances > 127 || v.length != 32 * nx.instances {
				return {}, "malformed quad group"
			}
			add_checked(&p.quad_draws, nx.instances, &sums_ok)
			i += 2
		case .Fragment:
			if nx.index != 0 || nx.length != v.length {return {}, "path upload lengths differ"}
			if i + 2 >= last {return {}, "truncated path group"}
			d := ev[i + 2]
			if d.kind != .Draw || d.start != 0 || d.vertices != 4 || d.instances != 1 {return {}, "malformed path draw"}
			add_checked(&p.path_draws, 1, &sums_ok)
			i += 3
		case .Draw:
			if v.length % 32 != 0 {return {}, "sprite upload length is not a multiple of 32"}
			k := int(v.length / 32)
			if k < 1 || k > 127 {return {}, "sprite upload record count outside 1..127"}
			if i + k >= last {return {}, "truncated sprite group"}
			for j in 0 ..< k {
				d := ev[i + 1 + j]
				if d.kind != .Draw || d.start != u64(4 * j) || d.vertices != 4 || d.instances != 1 {
					return {}, "malformed sprite draw"
				}
			}
			add_checked(&p.sprite_uploads, 1, &sums_ok)
			add_checked(&p.sprite_bytes, v.length, &sums_ok)
			add_checked(&p.sprite_draws, u64(k), &sums_ok)
			i += 1 + k
		case .Open, .End, .Vertex:
			return {}, "unmatched event after upload"
		}
	}
	if !sums_ok {return {}, "group sums overflow"}
	return p, ""
}

// Expected sprite uploads from the frame's own span lengths. Used to validate observations
// only; the reported counts always come from the events.
expected_sprite_uploads :: proc(f: ^dv.Frame, route: Route) -> (uploads, draws: u64) {
	for sp in f.spans {
		if sp.kind != .Sprites {continue}
		draws += u64(sp.count)
		switch route {
		case .Scalar_A:
			uploads += u64(sp.count)
		case .Batched_B:
			uploads += u64((sp.count + text.PREPARED_BATCH_CAP - 1) / text.PREPARED_BATCH_CAP)
		}
	}
	return
}

// One diagnostic command through gputest.observe. Every pre-submit failure discards first and
// then balances the view token; submitted work is waited to a terminal status and closed.
observe_route :: proc(h: ^Host, col: ^gputest.Color, target: paths.Target, clear: gpu.Clear_Color, route: Route) -> (counts: Encode_Counts, ok: bool) {
	f := h.view.current
	if f == nil {
		fmt.eprintln("  observe: no current frame")
		return
	}
	ev_bound, bound_ok := events_bound(f)
	if !bound_ok {
		fmt.eprintln("  observe: event bound overflows")
		return
	}
	events := make([]gputest.Event, ev_bound) // outside timing
	defer delete(events)

	size := [2]int{target.pixels.x, target.pixels.y}
	cmd: gputest.Command
	if !expect_ok("begin", gputest.begin(&h.fixture, &cmd, col, size)) {return}
	ctx := Observe_Ctx{h = h, target = target, route = route}
	submitted := false
	defer {
		// Unused work is discarded first, then the view token is balanced exactly once.
		if !submitted {discard_checked(&cmd)}
		if ctx.sub.frame != nil {dv.view_submission_done(&h.view, ctx.sub)}
	}

	// Prepared immediately before observation.
	desc, pst := gputest.pass(&cmd, .Clear, clear)
	if !expect_ok("pass", pst) || desc == nil {return}
	ctx.pass = desc
	gc, event_count, invoked, callback_ok, ost := gputest.observe(&cmd, observed_callback, &ctx, events)
	if !invoked || !callback_ok || ost != .Ok {
		fmt.eprintfln("  observe: invoked=%v callback_ok=%v status=%v route_err=%v", invoked, callback_ok, ost, ctx.err)
		return
	}
	if ctx.opened != 1 || ctx.ended != 1 {
		fmt.eprintfln("  observe: unbalanced open/end %d/%d", ctx.opened, ctx.ended)
		return
	}
	if event_count < 2 || event_count > len(events) {
		fmt.eprintfln("  observe: event count %d outside 2..%d", event_count, len(events))
		return
	}
	p, msg := parse_events(events[:event_count])
	if msg != "" {
		fmt.eprintfln("  observe: %s (%d events)", msg, event_count)
		return
	}
	if p.counts != gc {
		fmt.eprintfln("  observe: recomputed %v differs from observed %v", p.counts, gc)
		return
	}
	want_uploads, want_draws := expected_sprite_uploads(f, route)
	if p.sprite_uploads != want_uploads || p.sprite_draws != want_draws {
		fmt.eprintfln("  observe: route=%v sprite uploads/draws %d/%d want %d/%d", route, p.sprite_uploads, p.sprite_draws, want_uploads, want_draws)
		return
	}

	if !expect_ok("commit", gputest.commit(&cmd)) {return}
	submitted = true
	waited := expect_ok("wait", wait_terminal(&cmd))
	closed := expect_ok("close", gputest.close(&cmd))
	if !waited || !closed {return}
	counts = Encode_Counts {
		passes         = gc.opens,
		quad_draws     = p.quad_draws,
		path_draws     = p.path_draws,
		sprite_draws   = p.sprite_draws,
		sprite_uploads = p.sprite_uploads,
		sprite_bytes   = p.sprite_bytes,
	}
	return counts, true
}

// ---------------------------------------------------------------------------------------
// Deterministic diagram fixtures matching the four required distributions.
// ---------------------------------------------------------------------------------------

LIT0 :: dg.Coord{lit = 0}
LIT100 :: dg.Coord{lit = 100}

rect_cmds := [5]dg.Path_Cmd {
	{kind = .Move_To, c = {LIT0, LIT0, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT100, LIT0, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT100, LIT100, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT0, LIT100, {}, {}, {}, {}}},
	{kind = .Close},
}
rect_paths := [1]dg.Path_Def{{w = i64(100), h = i64(100), fill = .Norm, no_stroke = false, cmds = rect_cmds[:]}}
rect_shapes := [1]dg.Shape_Def {
	{
		id = "rect",
		default_size = {100, 60},
		text_rect = dg.Text_Rect_Def{l = {lit = 0}, t = {lit = 0}, r = {is_var = true, name = "r"}, b = {is_var = true, name = "b"}},
		path_lst = rect_paths[:],
	},
}

Scene_Data :: struct {
	els:       [dynamic]dg.Element,
	conns:     [dynamic]dg.Connector,
	styles:    [dynamic]dv.Style_Entry,
	labels:    [dynamic]dv.Label_Entry,
	owned_str: [dynamic]string,
	doc:       dg.Diagram_Doc,
	cat:       dg.Shape_Catalog,
	side:      dv.Sidecar_Input,
}

scene_data_destroy :: proc(sd: ^Scene_Data) {
	for s in sd.owned_str {delete(s)}
	delete(sd.owned_str)
	delete(sd.els)
	delete(sd.conns)
	delete(sd.styles)
	delete(sd.labels)
}

make_multiline_label :: proc(sd: ^Scene_Data, prefix: string, lines: int) -> string {
	sb := strings.builder_make()
	for i in 0 ..< lines {
		if i > 0 {strings.write_byte(&sb, '\n')}
		fmt.sbprintf(&sb, "%s %03d αβ", prefix, i)
	}
	s := strings.to_string(sb)
	append(&sd.owned_str, s)
	return s
}

build_scene_data :: proc(cid: Case_Id) -> (sd: Scene_Data) {
	sd.cat = dg.Shape_Catalog{shapes = rect_shapes[:]}
	switch cid {
	case .Dense_Labels:
		// One large box holding a dense 260-line Unicode label (260 * 1.8 = 468pt < 560pt height).
		// Plus a second overlapping translucent box behind it so real diagram geometry is present.
		append(&sd.els, dg.Element{id = "bg", shape = "rect", x = 16, y = 16, w = 260, h = 200, z = "000"})
		append(&sd.styles, dv.Style_Entry{id = "bg", fields = dv.Style_Fields{fill = "#dbeafe", stroke = "#1d4ed8", opacity = 0.55}})
		append(&sd.els, dg.Element{id = "dense", shape = "rect", x = 32, y = 16, w = 736, h = 568, z = "001"})
		append(&sd.styles, dv.Style_Entry{id = "dense", fields = dv.Style_Fields{fill = "#f8fafc", stroke = "#334155", opacity = 0.85, font_size = 1.5}})
		txt := make_multiline_label(&sd, "DenseLine", DENSE_TARGET_SPRITES)
		append(&sd.labels, dv.Label_Entry{id = "dense", slot = "main", text = txt})

	case .Singleton_Spans:
		// 260 elements arranged in a 20x13 grid, each with real geometry + a 1-line label,
		// yielding exact 260 singleton sprite spans interleaved with path spans.
		cols :: 20
		rows :: 13
		for i in 0 ..< DENSE_TARGET_SPRITES {
			c := i % cols
			r := i / cols
			id := fmt.aprintf("n%03d", i)
			append(&sd.owned_str, id)
			z := fmt.aprintf("%04d", i)
			append(&sd.owned_str, z)
			lbl := fmt.aprintf("S%02d", i % 64)
			append(&sd.owned_str, lbl)
			x := 8.0 + f64(c) * 39.2
			y := 8.0 + f64(r) * 45.0
			append(&sd.els, dg.Element{id = id, shape = "rect", x = x, y = y, w = 36.0, h = 40.0, z = z})
			fill_hex := "#e0f2fe" if i % 2 == 0 else "#fef3c7"
			append(&sd.styles, dv.Style_Entry{id = id, fields = dv.Style_Fields{fill = fill_hex, stroke = "#334155", opacity = 0.75, font_size = 7.0}})
			append(&sd.labels, dv.Label_Entry{id = id, slot = "main", text = lbl})
		}

	case .Mixed_Spans:
		// Mixed short, medium and long spans summing to 260 sprites:
		// 1 + 1 + 3 + 8 + 24 + 63 + 160 = 260 sprites across 7 elements.
		counts := [7]int{1, 1, 3, 8, 24, 63, 160}
		fonts := [7]f64{10.0, 10.0, 9.0, 8.0, 5.0, 3.0, 2.2}
		xs := [7]f64{12, 110, 208, 310, 420, 550, 20}
		ys := [7]f64{12, 12, 12, 12, 12, 12, 130}
		ws := [7]f64{88, 88, 92, 100, 120, 230, 760}
		hs := [7]f64{48, 48, 60, 100, 180, 260, 456}
		for cnt, i in counts {
			id := fmt.aprintf("m%02d", i)
			append(&sd.owned_str, id)
			z := fmt.aprintf("%03d", i)
			append(&sd.owned_str, z)
			append(&sd.els, dg.Element{id = id, shape = "rect", x = xs[i], y = ys[i], w = ws[i], h = hs[i], z = z})
			fill_hex := "#ede9fe" if i % 2 == 0 else "#dcfce7"
			append(&sd.styles, dv.Style_Entry{id = id, fields = dv.Style_Fields{fill = fill_hex, stroke = "#1e293b", opacity = 0.70, font_size = fonts[i]}})
			pfx := fmt.aprintf("Mix%d", i)
			append(&sd.owned_str, pfx)
			txt := make_multiline_label(&sd, pfx, cnt)
			append(&sd.labels, dv.Label_Entry{id = id, slot = "main", text = txt})
		}

	case .Geometry_Only:
		// No-label control: 64 filled/stroked boxes + 16 connectors, 0 sprites.
		for i in 0 ..< 64 {
			c := i % 8
			r := i / 8
			id := fmt.aprintf("g%02d", i)
			append(&sd.owned_str, id)
			z := fmt.aprintf("%03d", i)
			append(&sd.owned_str, z)
			append(&sd.els, dg.Element{id = id, shape = "rect", x = 16 + f64(c) * 96, y = 16 + f64(r) * 70, w = 80, h = 54, z = z})
			fill_hex := "#fee2e2" if i % 2 == 0 else "#dbeafe"
			append(&sd.styles, dv.Style_Entry{id = id, fields = dv.Style_Fields{fill = fill_hex, stroke = "#334155", opacity = 0.65}})
		}
		for i in 0 ..< 16 {
			id := fmt.aprintf("c%02d", i)
			append(&sd.owned_str, id)
			z := fmt.aprintf("9%02d", i)
			append(&sd.owned_str, z)
			append(&sd.conns, dg.Connector{
				id    = id,
				z     = z,
				from  = dg.Free_Endpoint{pt = {24 + f64(i) * 44, 40}},
				to    = dg.Free_Endpoint{pt = {48 + f64(i) * 44, 540}},
				style = dg.Visual_Style{stroke_width = 2.0},
				heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Triangle},
			})
		}
	}
	sd.doc = dg.Diagram_Doc{elements = sd.els[:], connectors = sd.conns[:]}
	sd.side = dv.Sidecar_Input{elements = sd.styles[:], element_labels = sd.labels[:]}
	return
}

compute_histogram :: proc(f: ^dv.Frame) -> (h: Span_Histogram) {
	for sp in f.spans {
		switch sp.kind {
		case .Quads:
			h.quad_spans += 1
			h.total_quads += sp.count
		case .Paths:
			h.path_spans += 1
			h.total_paths += sp.count
		case .Sprites:
			h.sprite_spans += 1
			h.total_sprites += sp.count
			if sp.count == 1 {
				h.sprite_len_1 += 1
			} else if sp.count <= 127 {
				h.sprite_len_2_127 += 1
			} else {
				h.sprite_len_gt_127 += 1
			}
			if h.sprite_min_len == 0 || sp.count < h.sprite_min_len {h.sprite_min_len = sp.count}
			if sp.count > h.sprite_max_len {h.sprite_max_len = sp.count}
		}
	}
	return
}

validate_fixture_distribution :: proc(cid: Case_Id, h: Span_Histogram) -> bool {
	switch cid {
	case .Dense_Labels:
		return h.sprite_spans == 1 && h.total_sprites == DENSE_TARGET_SPRITES && h.sprite_max_len >= 255 && h.sprite_len_gt_127 == 1
	case .Singleton_Spans:
		return h.sprite_spans == DENSE_TARGET_SPRITES && h.total_sprites == DENSE_TARGET_SPRITES && h.sprite_len_1 == DENSE_TARGET_SPRITES && h.sprite_max_len == 1 && h.path_spans >= DENSE_TARGET_SPRITES
	case .Mixed_Spans:
		return h.total_sprites == DENSE_TARGET_SPRITES && h.sprite_len_1 >= 2 && h.sprite_len_2_127 >= 3 && h.sprite_len_gt_127 >= 1
	case .Geometry_Only:
		return h.sprite_spans == 0 && h.total_sprites == 0 && h.total_paths > 0
	}
	return false
}

// ---------------------------------------------------------------------------------------
// Offscreen BGRA parity verification (outside timing).
// ---------------------------------------------------------------------------------------

// Renders one route into its own private color and reads back tightly packed BGRA.
render_route_bgra :: proc(h: ^Host, col: ^gputest.Color, target: paths.Target, clear: gpu.Clear_Color, route: Route) -> (bgra: []u8, ok: bool) {
	size := [2]int{target.pixels.x, target.pixels.y}
	cmd: gputest.Command
	if !expect_ok("begin", gputest.begin(&h.fixture, &cmd, col, size)) {return}
	defer discard_checked(&cmd) // empty (a no-op) once readback_bgra finished
	enc, ost := gputest.open(&cmd, .Clear, clear)
	if !expect_ok("open", ost) || enc == nil {return}
	sub: dv.Submission
	err: dv.Error
	{
		NS.scoped_autoreleasepool()
		sub, err = encode_route(h, enc, target, route)
	}
	if err != .None {
		fmt.eprintfln("  verify: route %v encode failed: %v", route, err)
		dv.view_submission_done(&h.view, sub)
		return
	}
	b, rok := readback_bgra(&cmd, size)
	// Exactly once, after the terminal wait or the discard of unused work.
	dv.view_submission_done(&h.view, sub)
	if !rok {return}
	return b, true
}

verify_bgra_parity :: proc(
	h: ^Host,
	ca, cb: ^gputest.Color,
	target: paths.Target,
	clear: gpu.Clear_Color,
) -> (
	counts_a: Encode_Counts,
	counts_b: Encode_Counts,
	non_clear_px: int,
	ok: bool,
) {
	w, h_px := target.pixels.x, target.pixels.y
	bgra_a, a_ok := render_route_bgra(h, ca, target, clear, .Scalar_A)
	if !a_ok {
		fmt.eprintln("  verify: scalar A execution failed")
		return
	}
	defer delete(bgra_a)
	bgra_b, b_ok := render_route_bgra(h, cb, target, clear, .Batched_B)
	if !b_ok {
		fmt.eprintln("  verify: batched B execution failed")
		return
	}
	defer delete(bgra_b)

	// Observed counts of matched diagnostic commands (outside timing), one per route.
	counts_a, a_ok = observe_route(h, ca, target, clear, .Scalar_A)
	if a_ok {counts_b, b_ok = observe_route(h, cb, target, clear, .Batched_B)}
	if !a_ok || !b_ok {
		fmt.eprintln("  verify: observed execution failed")
		return
	}
	if h.view.current != nil && h.view.current.in_flight != 0 {
		fmt.eprintfln("  verify: %d submissions still in flight", h.view.current.in_flight)
		return
	}

	clear_bgra := [4]byte{
		byte(math.round(clear.blue * 255)),
		byte(math.round(clear.green * 255)),
		byte(math.round(clear.red * 255)),
		byte(math.round(clear.alpha * 255)),
	}
	mismatches := 0
	first_x, first_y := -1, -1
	first_a, first_b: [4]byte
	for y in 0 ..< h_px {
		row := y * 4 * w
		for x in 0 ..< w {
			o := row + x * 4
			pa := [4]byte{bgra_a[o], bgra_a[o + 1], bgra_a[o + 2], bgra_a[o + 3]}
			pb := [4]byte{bgra_b[o], bgra_b[o + 1], bgra_b[o + 2], bgra_b[o + 3]}
			if pb != clear_bgra {non_clear_px += 1}
			if pa != pb {
				if mismatches == 0 {
					first_x, first_y = x, y
					first_a, first_b = pa, pb
				}
				for ch in 0 ..< 4 {
					if pa[ch] != pb[ch] {mismatches += 1}
				}
			}
		}
	}
	if mismatches > 0 {
		fmt.eprintfln("  verify: [BGRA=FAIL] %d bytes differ; first (%d,%d) A=%v B=%v", mismatches, first_x, first_y, first_a, first_b)
		return
	}
	if non_clear_px == 0 {
		fmt.eprintln("  verify: [BGRA=FAIL] image is unexpectedly blank")
		return
	}
	if counts_a.passes != 1 || counts_b.passes != 1 ||
	   counts_a.quad_draws != counts_b.quad_draws ||
	   counts_a.path_draws != counts_b.path_draws ||
	   counts_a.sprite_draws != counts_b.sprite_draws ||
	   counts_a.sprite_bytes != counts_b.sprite_bytes {
		fmt.eprintfln("  verify: [COUNTS=FAIL] A=%v B=%v", counts_a, counts_b)
		return
	}
	return counts_a, counts_b, non_clear_px, true
}

// ---------------------------------------------------------------------------------------
// Allocation check during warmed encodes (outside timing).
// ---------------------------------------------------------------------------------------

Alloc_Check :: struct {
	view_allocs: int,
	ctx_allocs:  int,
	tmp_allocs:  int,
	bad_frees:   int,
	peak_bytes:  i64,
}

// Tracks the view, context and temp allocators from command setup through encoder end and
// restores them before any submission. No observation, readback or timing happens here.
measure_encode_allocs :: proc(h: ^Host, col: ^gputest.Color, target: paths.Target, clear: gpu.Clear_Color, route: Route) -> (ac: Alloc_Check, ok: bool) {
	vt, ct, tt: mem.Tracking_Allocator
	mem.tracking_allocator_init(&vt, h.view.allocator)
	mem.tracking_allocator_init(&ct, context.allocator)
	mem.tracking_allocator_init(&tt, context.temp_allocator)
	defer {
		mem.tracking_allocator_destroy(&vt)
		mem.tracking_allocator_destroy(&ct)
		mem.tracking_allocator_destroy(&tt)
	}

	size := [2]int{target.pixels.x, target.pixels.y}
	cmd: gputest.Command
	sub: dv.Submission
	err: dv.Error = .Metal
	st_begin, st_open, st_end: gputest.Status = .Phase, .Phase, .Phase
	enc: ^gpu.Encoder

	saved_v := h.view.allocator
	saved_c := context.allocator
	saved_t := context.temp_allocator
	h.view.allocator = mem.tracking_allocator(&vt)
	context.allocator = mem.tracking_allocator(&ct)
	context.temp_allocator = mem.tracking_allocator(&tt)

	st_begin = gputest.begin(&h.fixture, &cmd, col, size)
	if st_begin == .Ok {
		enc, st_open = gputest.open(&cmd, .Clear, clear)
		if st_open == .Ok && enc != nil {
			{
				NS.scoped_autoreleasepool()
				sub, err = encode_route(h, enc, target, route)
			}
			st_end = gputest.end(&cmd)
		}
	}

	h.view.allocator = saved_v
	context.allocator = saved_c
	context.temp_allocator = saved_t

	ac.view_allocs = int(vt.total_allocation_count)
	ac.ctx_allocs = int(ct.total_allocation_count)
	ac.tmp_allocs = int(tt.total_allocation_count)
	ac.bad_frees = len(vt.bad_free_array) + len(ct.bad_free_array) + len(tt.bad_free_array)
	ac.peak_bytes = vt.peak_memory_allocated + ct.peak_memory_allocated + tt.peak_memory_allocated

	expect_ok("begin", st_begin)
	if st_begin != .Ok {return}
	if st_open != .Ok || enc == nil || st_end != .Ok || err != .None {
		fmt.eprintfln("  allocs: open=%v end=%v encode=%v", st_open, st_end, err)
		// Unsubmitted work is discarded first, then the token (if any) is balanced.
		discard_checked(&cmd)
		dv.view_submission_done(&h.view, sub)
		return
	}
	if !expect_ok("commit", gputest.commit(&cmd)) {
		discard_checked(&cmd)
		dv.view_submission_done(&h.view, sub)
		return
	}
	waited := expect_ok("wait", wait_terminal(&cmd))
	closed := expect_ok("close", gputest.close(&cmd))
	dv.view_submission_done(&h.view, sub)
	ok = waited && closed
	return
}

// ---------------------------------------------------------------------------------------
// Timed single sample: monotonic CPU ticks from the pass open (including the full viewport
// and scissor) through the end of the pass, GPU duration from the completed command's
// start and end timestamps. Command setup, descriptor preparation, commit and wait are
// outside the interval; nothing is observed, read back or allocation-tracked.
// ---------------------------------------------------------------------------------------

run_timed_sample :: proc(
	h: ^Host,
	col: ^gputest.Color,
	target: paths.Target,
	clear: gpu.Clear_Color,
	route: Route,
) -> (s: Sample) {
	size := [2]int{target.pixels.x, target.pixels.y}
	cmd: gputest.Command
	if st := gputest.begin(&h.fixture, &cmd, col, size); st != .Ok {
		fmt.eprintfln("  sample: gputest.begin: %v", st)
		return
	}
	submitted := false
	sub: dv.Submission
	defer {
		// Failed encodes are discarded, then any token is retired exactly once.
		if !submitted {discard_checked(&cmd)}
		dv.view_submission_done(&h.view, sub)
	}

	desc, pst := gputest.pass(&cmd, .Clear, clear)
	if pst != .Ok || desc == nil {
		fmt.eprintfln("  sample: gputest.pass: %v", pst)
		return
	}
	raw_cmd := gputest.handle(&cmd)
	if raw_cmd == nil {
		fmt.eprintln("  sample: no recording command handle")
		return
	}

	err: dv.Error = .Metal
	opened := false
	t0, t1: time.Tick
	{
		NS.scoped_autoreleasepool()
		t0 = time.tick_now()
		enc := gpu.begin_overlay(raw_cmd, desc)
		if enc != nil {
			opened = true
			sub, err = encode_route(h, enc, target, route)
			gpu.end_overlay(enc)
		}
		t1 = time.tick_now()
	}
	if !opened || err != .None {return}

	s.cpu_ms = time.duration_milliseconds(time.tick_diff(t0, t1))
	if gputest.commit(&cmd) != .Ok {return}
	submitted = true
	waited := wait_terminal(&cmd) == .Ok
	if waited {
		s.complete = true
		g0, g1, tok := gputest.gpu_interval(&cmd)
		if tok {
			s.timed = true
			s.gpu_ms = (g1 - g0) * 1000.0
		} else {
			s.bad_ts = true
		}
	}
	if gputest.close(&cmd) != .Ok {s.complete = false}
	return
}

percentile :: proc(sorted: []f64, q: f64) -> f64 {
	if len(sorted) == 0 {return math.nan_f64()}
	i := int(math.ceil(q * f64(len(sorted)))) - 1
	return sorted[clamp(i, 0, len(sorted) - 1)]
}

median_of :: proc(vals: []f64) -> f64 {
	if len(vals) == 0 {return math.nan_f64()}
	cp := make([]f64, len(vals))
	defer delete(cp)
	copy(cp, vals)
	slice.sort(cp)
	n := len(cp)
	if n % 2 == 1 {return cp[n / 2]}
	return 0.5 * (cp[n / 2 - 1] + cp[n / 2])
}

p95_of :: proc(vals: []f64) -> f64 {
	if len(vals) == 0 {return math.nan_f64()}
	cp := make([]f64, len(vals))
	defer delete(cp)
	copy(cp, vals)
	slice.sort(cp)
	return percentile(cp, 0.95)
}

parse_args :: proc(cfg: ^Config) -> bool {
	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		if i + 1 >= len(args) {
			fmt.eprintfln("missing value for %s", args[i])
			return false
		}
		switch args[i] {
		case "--scale":
			switch args[i + 1] {
			case "both": cfg.scale_mode = 0
			case "1":    cfg.scale_mode = 1
			case "2":    cfg.scale_mode = 2
			case:
				fmt.eprintfln("bad --scale: %s", args[i + 1])
				return false
			}
		case "--case":
			cfg.case_filter = args[i + 1]
		case "--warmup":
			v, ok := strconv.parse_int(args[i + 1])
			if !ok || v < 0 {return false}
			cfg.warmup = v
		case "--pairs":
			v, ok := strconv.parse_int(args[i + 1])
			if !ok || v <= 0 {return false}
			cfg.pairs = v
		case "--raw-dir":
			cfg.raw_dir = args[i + 1]
		case:
			fmt.eprintfln("unknown option: %s", args[i])
			return false
		}
		i += 1
	}
	return true
}

// An omitted directory is optional. A requested export that cannot be written is a failure.
write_raw_csv :: proc(dir: string, scale_factor: int, cname: string, recs: []Pair_Record) -> bool {
	if len(dir) == 0 {return true}
	if err := os.make_directory(dir); err != nil && !os.is_dir(dir) {
		fmt.eprintfln("FAIL: cannot create raw CSV directory %s: %v", dir, err)
		return false
	}
	path := fmt.tprintf("%s/%s-%dx.csv", dir, cname, scale_factor)
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	strings.write_string(&sb, "pair,order,cpu_a_ms,cpu_b_ms,cpu_pct,gpu_a_ms,gpu_b_ms,gpu_pct\n")
	for r in recs {
		fmt.sbprintfln(&sb, "%d,%s,%.6f,%.6f,%.4f,%.6f,%.6f,%.4f", r.idx, r.order, r.a.cpu_ms, r.b.cpu_ms, r.cpu_dp, r.a.gpu_ms, r.b.gpu_ms, r.gpu_dp)
	}
	if err := os.write_entire_file_from_string(path, strings.to_string(sb)); err != nil {
		fmt.eprintfln("FAIL: cannot write raw CSV %s: %v", path, err)
		return false
	}
	return true
}

// The fixture and color calls of a run. Tests replace them to refuse a step without a device.
Ops :: struct {
	user:    rawptr,
	open:    proc(user: rawptr, f: ^gputest.Fixture) -> gputest.Status,
	close:   proc(user: rawptr, f: ^gputest.Fixture) -> gputest.Status,
	acquire: proc(user: rawptr, f: ^gputest.Fixture, c: ^gputest.Color, size: [2]int) -> gputest.Status,
	release: proc(user: rawptr, c: ^gputest.Color) -> gputest.Status,
}

NATIVE_OPS := Ops {
	open    = proc(_: rawptr, f: ^gputest.Fixture) -> gputest.Status {return gputest.init(f)},
	close   = proc(_: rawptr, f: ^gputest.Fixture) -> gputest.Status {return gputest.destroy(f)},
	acquire = proc(_: rawptr, f: ^gputest.Fixture, c: ^gputest.Color, size: [2]int) -> gputest.Status {
		return gputest.make_color(f, c, size, .Private)
	},
	release = proc(_: rawptr, c: ^gputest.Color) -> gputest.Status {return gputest.release_color(c)},
}

// Releases a color on every path. Deferred cleanup runs after the return value is fixed, so a
// refusal is recorded in the caller's flag and the status is decided after the scope returns.
finish_color :: proc(ops: ^Ops, c: ^gputest.Color, failed: ^bool) {
	if st := ops.release(ops.user, c); st != .Ok {
		fmt.eprintfln("gputest.release_color: %v", st)
		failed^ = true
	}
}

// The fixture is opened first and destroyed last, after everything body owns.
with_fixture :: proc(ops: ^Ops, f: ^gputest.Fixture, data: rawptr, body: proc(data: rawptr, failed: ^bool) -> int) -> int {
	if st := ops.open(ops.user, f); st != .Ok {
		fmt.eprintfln("gputest.init: %v", st)
		return 1
	}
	failed := false
	code := body(data, &failed) // everything body deferred has been released
	if st := ops.close(ops.user, f); st != .Ok {
		fmt.eprintfln("gputest.destroy: %v", st)
		failed = true
	}
	// An earlier failure keeps its own code.
	return 1 if failed && code == 0 else code
}

// Runs body for each scale over its own A and B colors at stable addresses. B is released
// before A on every path. A nonzero body code ends the run.
for_scales :: proc(
	ops: ^Ops, f: ^gputest.Fixture, scales: []int, failed: ^bool, data: rawptr,
	body: proc(data: rawptr, factor: int, ca, cb: ^gputest.Color) -> int,
) -> int {
	for factor in scales {
		size := [2]int{int(LW) * factor, int(LH) * factor}
		ca, cb: gputest.Color
		if st := ops.acquire(ops.user, f, &ca, size); st != .Ok {
			fmt.eprintfln("target color A allocation failed: %v", st)
			return 1
		}
		defer finish_color(ops, &ca, failed)
		if st := ops.acquire(ops.user, f, &cb, size); st != .Ok {
			fmt.eprintfln("target color B allocation failed: %v", st)
			return 1
		}
		defer finish_color(ops, &cb, failed)
		if c := body(data, factor, &ca, &cb); c != 0 {return c}
	}
	return 0
}

// lifetime: cfg and h are owned by run and outlive every call that borrows the session.
Session :: struct {
	cfg:     ^Config,
	h:       ^Host,
	ops:     ^Ops,
	rev:     u64,
	any_ran: bool,
}

run :: proc() -> int {
	cfg := Config {
		scale_mode  = 0,
		case_filter = "all",
		warmup      = 30,
		pairs       = 120,
	}
	if !parse_args(&cfg) {return 2}

	// Stable owner address on this thread, destroyed last.
	h: Host
	session := Session{cfg = &cfg, h = &h, ops = &NATIVE_OPS}
	return with_fixture(session.ops, &h.fixture, &session, run_session)
}

run_session :: proc(data: rawptr, failed: ^bool) -> int {
	s := (^Session)(data)
	cfg, h := s.cfg, s.h
	rend := gputest.renderer(&h.fixture)
	if rend == nil || !gpu.ready(rend) {
		fmt.eprintln("fixture renderer is not ready")
		return 1
	}
	if err := paths.painter_init(&h.path_painter, rend); err != .None {
		fmt.eprintfln("paths.painter_init: %v", err)
		return 1
	}
	defer paths.painter_destroy(&h.path_painter)
	if err := text.painter_init(&h.text_painter, rend); err != .None {
		fmt.eprintfln("text.painter_init: %v", err)
		return 1
	}
	defer text.painter_destroy(&h.text_painter)
	if err := dv.view_init(&h.view, rend, &h.path_painter, &h.text_painter); err != .None {
		fmt.eprintfln("view_init: %v", err)
		return 1
	}
	defer dv.view_destroy(&h.view)

	dev_name, nst := gputest.device_name(&h.fixture)
	if nst != .Ok {
		fmt.eprintfln("gputest.device_name: %v", nst)
		return 1
	}
	defer delete(dev_name)
	fmt.printfln("device: %s", dev_name)
	fmt.printfln("logical: %.0fx%.0f, warmup=%d pairs, measured=%d pairs (AB/BA alternating), case=%s", LW, LH, cfg.warmup, cfg.pairs, cfg.case_filter)
	fmt.printfln("stack_scratch: singleton=0 B, batched_helper=%d B (127 * 32 B < 4096 B)", size_of([text.PREPARED_BATCH_CAP]text.Sprite_Constants))

	scales_all := [2]int{1, 2}
	scales := scales_all[:]
	if cfg.scale_mode == 1 {scales = scales_all[0:1]}
	if cfg.scale_mode == 2 {scales = scales_all[1:2]}

	if code := for_scales(s.ops, &h.fixture, scales, failed, s, measure_scale); code != 0 {return code}
	if !s.any_ran {
		fmt.eprintfln("no cases matched --case %s", cfg.case_filter)
		return 2
	}
	return 0
}

measure_scale :: proc(data: rawptr, factor: int, ca, cb: ^gputest.Color) -> int {
	s := (^Session)(data)
	cfg, h := s.cfg, s.h
	cases := [4]Case_Id{.Dense_Labels, .Singleton_Spans, .Mixed_Spans, .Geometry_Only}
	clear := gpu.Clear_Color{0.12, 0.14, 0.18, 1}
	lsize := [2]f64{LW, LH}
	W, H := int(LW) * factor, int(LH) * factor
	target := paths.Target{logical = lsize, pixels = {W, H}}

	fmt.printfln("\n=== scale %dx (%dx%d pixels) ===", factor, W, H)

	for cid in cases {
		cname := case_name(cid)
		if cfg.case_filter != "all" && cfg.case_filter != cname {continue}
		s.any_ran = true

		sd := build_scene_data(cid)
		defer scene_data_destroy(&sd)

		s.rev += 1
		in_ := dv.Prepare_Input {
			doc            = &sd.doc,
			catalog        = &sd.cat,
			sidecar        = &sd.side,
			scene_revision = s.rev,
			camera         = dg.camera_make(0, 0, 10000),
			origin         = {0, 0},
			size           = lsize,
			clip           = gpu.Rect{0, 0, LW, LH},
			target         = target,
		}
		sprites_before := h.view.stats.sprites_made
		if err := dv.view_prepare(&h.view, &in_); err != .None {
			fmt.eprintfln("case %s: view_prepare failed: %v", cname, err)
			return 1
		}
		prep_tex_uploads := h.view.stats.sprites_made - sprites_before
		f := h.view.current
		hist := compute_histogram(f)
		fmt.printfln(
			"case=%s scale=%dx hist: spans(q=%d p=%d s=%d) ops(q=%d p=%d s=%d) sprite_len(1:%d 2..127:%d >127:%d min=%d max=%d) prep_tex_uploads=%d frame_bytes=%d cache_bytes=%d retired=%d",
			cname, factor,
			hist.quad_spans, hist.path_spans, hist.sprite_spans,
			hist.total_quads, hist.total_paths, hist.total_sprites,
			hist.sprite_len_1, hist.sprite_len_2_127, hist.sprite_len_gt_127,
			hist.sprite_min_len, hist.sprite_max_len,
			prep_tex_uploads, f.bytes, h.view.cache_bytes, len(h.view.retired),
		)
		if !validate_fixture_distribution(cid, hist) {
			fmt.eprintfln("FAIL: fixture %s scale %dx missed intended span distribution!", cname, factor)
			return 1
		}

		// 1. Exact BGRA parity + observed counts (outside timing).
		counts_a, counts_b, non_clear, pok := verify_bgra_parity(h, ca, cb, target, clear)
		if !pok {return 1}

		// 2. Warmed encode heap-allocation checks (outside timing).
		alloc_a, aok := measure_encode_allocs(h, ca, target, clear, .Scalar_A)
		alloc_b, bok := measure_encode_allocs(h, cb, target, clear, .Batched_B)
		if !aok || !bok {
			fmt.eprintfln("FAIL: alloc measurement failed on %s %dx", cname, factor)
			return 1
		}
		if alloc_a.view_allocs != 0 || alloc_a.ctx_allocs != 0 || alloc_a.tmp_allocs != 0 ||
		   alloc_a.bad_frees != 0 || alloc_a.peak_bytes != 0 ||
		   alloc_b.view_allocs != 0 || alloc_b.ctx_allocs != 0 || alloc_b.tmp_allocs != 0 ||
		   alloc_b.bad_frees != 0 || alloc_b.peak_bytes != 0 {
			fmt.eprintfln("FAIL: non-zero encode heap allocations or bad frees A=%v B=%v", alloc_a, alloc_b)
			return 1
		}

		// 3. Device allocated bytes before the warmed run.
		mem_before := gputest.memory(&h.fixture)
		if !mem_before.device_valid {
			fmt.eprintfln("FAIL: device memory sample unavailable before warmup on %s %dx", cname, factor)
			return 1
		}

		// Warmup pairs (alternating AB/BA).
		for p in 0 ..< cfg.warmup {
			if p % 2 == 0 {
				sa := run_timed_sample(h, ca, target, clear, .Scalar_A)
				sb := run_timed_sample(h, cb, target, clear, .Batched_B)
				if !sa.complete || !sb.complete {
					fmt.eprintfln("FAIL: warmup failure on %s %dx", cname, factor)
					return 1
				}
			} else {
				sb := run_timed_sample(h, cb, target, clear, .Batched_B)
				sa := run_timed_sample(h, ca, target, clear, .Scalar_A)
				if !sa.complete || !sb.complete {
					fmt.eprintfln("FAIL: warmup failure on %s %dx", cname, factor)
					return 1
				}
			}
		}

		// Measured pairs (alternating AB/BA).
		recs := make([dynamic]Pair_Record, 0, cfg.pairs)
		defer delete(recs)
		cpu_a := make([dynamic]f64, 0, cfg.pairs)
		cpu_b := make([dynamic]f64, 0, cfg.pairs)
		gpu_a := make([dynamic]f64, 0, cfg.pairs)
		gpu_b := make([dynamic]f64, 0, cfg.pairs)
		cpu_dp_all := make([dynamic]f64, 0, cfg.pairs)
		cpu_dp_ab := make([dynamic]f64, 0, cfg.pairs / 2 + 1)
		cpu_dp_ba := make([dynamic]f64, 0, cfg.pairs / 2 + 1)
		gpu_dp_all := make([dynamic]f64, 0, cfg.pairs)
		gpu_dp_ab := make([dynamic]f64, 0, cfg.pairs / 2 + 1)
		gpu_dp_ba := make([dynamic]f64, 0, cfg.pairs / 2 + 1)
		defer {
			delete(cpu_a); delete(cpu_b); delete(gpu_a); delete(gpu_b)
			delete(cpu_dp_all); delete(cpu_dp_ab); delete(cpu_dp_ba)
			delete(gpu_dp_all); delete(gpu_dp_ab); delete(gpu_dp_ba)
		}

		failures := 0
		bad_ts := 0
		for p in 0 ..< cfg.pairs {
			sa, sb: Sample
			ord: string
			if p % 2 == 0 {
				ord = "AB"
				sa = run_timed_sample(h, ca, target, clear, .Scalar_A)
				sb = run_timed_sample(h, cb, target, clear, .Batched_B)
			} else {
				ord = "BA"
				sb = run_timed_sample(h, cb, target, clear, .Batched_B)
				sa = run_timed_sample(h, ca, target, clear, .Scalar_A)
			}
			if !sa.complete || !sb.complete {
				failures += 1
				continue
			}
			if !sa.timed || !sb.timed || sa.bad_ts || sb.bad_ts {
				bad_ts += 1
				continue
			}
			cdp := 100.0 * (sb.cpu_ms - sa.cpu_ms) / sa.cpu_ms
			gdp := 100.0 * (sb.gpu_ms - sa.gpu_ms) / sa.gpu_ms
			append(&recs, Pair_Record{idx = p, order = ord, a = sa, b = sb, cpu_dp = cdp, gpu_dp = gdp})
			append(&cpu_a, sa.cpu_ms)
			append(&cpu_b, sb.cpu_ms)
			append(&gpu_a, sa.gpu_ms)
			append(&gpu_b, sb.gpu_ms)
			append(&cpu_dp_all, cdp)
			append(&gpu_dp_all, gdp)
			if ord == "AB" {
				append(&cpu_dp_ab, cdp)
				append(&gpu_dp_ab, gdp)
			} else {
				append(&cpu_dp_ba, cdp)
				append(&gpu_dp_ba, gdp)
			}
		}

		mem_after := gputest.memory(&h.fixture)
		// Every command was waited to a terminal status synchronously; verify in_flight == 0.
		in_flight_after := h.view.current.in_flight
		mem_drained := gputest.memory(&h.fixture)

		if failures > 0 || bad_ts > 0 || len(recs) != cfg.pairs || in_flight_after != 0 {
			fmt.eprintfln("FAIL: case=%s scale=%dx failures=%d bad_ts=%d samples=%d/%d in_flight=%d",
				cname, factor, failures, bad_ts, len(recs), cfg.pairs, in_flight_after)
			return 1
		}
		if !mem_after.device_valid || !mem_drained.device_valid {
			fmt.eprintfln("FAIL: device memory sample unavailable after samples on %s %dx", cname, factor)
			return 1
		}

		if !write_raw_csv(cfg.raw_dir, factor, cname, recs[:]) {return 1}

		c_a_med := median_of(cpu_a[:])
		c_a_p95 := p95_of(cpu_a[:])
		c_b_med := median_of(cpu_b[:])
		c_b_p95 := p95_of(cpu_b[:])
		c_dp_med := median_of(cpu_dp_all[:])
		c_dp_ab := median_of(cpu_dp_ab[:])
		c_dp_ba := median_of(cpu_dp_ba[:])
		c_p95_dp := 100.0 * (c_b_p95 - c_a_p95) / c_a_p95

		g_a_med := median_of(gpu_a[:])
		g_a_p95 := p95_of(gpu_a[:])
		g_b_med := median_of(gpu_b[:])
		g_b_p95 := p95_of(gpu_b[:])
		g_dp_med := median_of(gpu_dp_all[:])
		g_dp_ab := median_of(gpu_dp_ab[:])
		g_dp_ba := median_of(gpu_dp_ba[:])
		g_p95_dp := 100.0 * (g_b_p95 - g_a_p95) / g_a_p95

		fmt.printfln(
			"  [BGRA=OK non_clear=%d] passes=%d/%d draws(q=%d p=%d s=%d) sprite_uploads(A=%d B=%d) sprite_bytes(A=%d B=%d) allocs(A=%d/%d/%d peak=%dB bad=%d B=%d/%d/%d peak=%dB bad=%d)",
			non_clear, counts_a.passes, counts_b.passes,
			counts_b.quad_draws, counts_b.path_draws, counts_b.sprite_draws,
			counts_a.sprite_uploads, counts_b.sprite_uploads,
			counts_a.sprite_bytes, counts_b.sprite_bytes,
			alloc_a.view_allocs, alloc_a.ctx_allocs, alloc_a.tmp_allocs, alloc_a.peak_bytes, alloc_a.bad_frees,
			alloc_b.view_allocs, alloc_b.ctx_allocs, alloc_b.tmp_allocs, alloc_b.peak_bytes, alloc_b.bad_frees,
		)
		fmt.printfln(
			"  CPU(ms): A med=%.4f p95=%.4f | B med=%.4f p95=%.4f | paired_pct med=%+.2f%% (AB=%+.2f%% BA=%+.2f%%) p95_pct=%+.2f%%",
			c_a_med, c_a_p95, c_b_med, c_b_p95, c_dp_med, c_dp_ab, c_dp_ba, c_p95_dp,
		)
		fmt.printfln(
			"  GPU(ms): A med=%.4f p95=%.4f | B med=%.4f p95=%.4f | paired_pct med=%+.2f%% (AB=%+.2f%% BA=%+.2f%%) p95_pct=%+.2f%%",
			g_a_med, g_a_p95, g_b_med, g_b_p95, g_dp_med, g_dp_ab, g_dp_ba, g_p95_dp,
		)
		fmt.printfln(
			"  MEM: frame_bytes=%d cache_bytes=%d retired=%d dev_alloc(before=%d after=%d drained=%d) fail=%d bad_ts=%d",
			f.bytes, h.view.cache_bytes, len(h.view.retired),
			mem_before.device_allocated, mem_after.device_allocated, mem_drained.device_allocated, failures, bad_ts,
		)
	}
	return 0
}

main :: proc() {
	os.exit(run())
}
