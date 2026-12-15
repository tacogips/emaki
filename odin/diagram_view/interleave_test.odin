#+build darwin
#+test
package emaki_diagram_view

// CPU, contract, preflight, lifetime and allocator-tracking tests for the scalar
// production `view_encode` and the evaluated 127-sprite batched candidate.
// See interleave-design.md and interleave-results.md.

import "base:runtime"
import "core:math"
import "core:mem"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import gpu "../../vendor/gekko/gpu"
import gputest "../../vendor/gekko/gputest"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

// The independent trace oracle keeps its own copy of the batch bound. The GPU consumers
// assert it equals the published `text.PREPARED_BATCH_CAP`.
@(private = "file")
SPRITE_BATCH_CAP :: 127

#assert(size_of(text.Sprite_Constants) == 32)
#assert(align_of(text.Sprite_Constants) == 16)
#assert(offset_of(text.Sprite_Constants, rect) == 0)
#assert(offset_of(text.Sprite_Constants, origin) == 16)
#assert(offset_of(text.Sprite_Constants, size) == 24)
#assert(size_of([SPRITE_BATCH_CAP]text.Sprite_Constants) == 4064)
#assert(size_of([SPRITE_BATCH_CAP]text.Sprite_Constants) < 4096)

// The recorded sprite is a borrowed pointer to the caller's in-place record: it is only
// compared, never dereferenced for native state, and nothing here touches a GPU resource.
@(private = "file")
Sprite_Trace_Sink :: struct {
	upload: proc(ctx: rawptr, consts: []text.Sprite_Constants),
	draw:   proc(ctx: rawptr, sprite: ^text.Sprite, scissor: [4]int, vertex_start: int),
	ctx:    rawptr,
}

// Prepared half-open edges (left, top, right, bottom) as (x, y, width, height).
@(private = "file")
sprite_scissor_rect :: #force_inline proc "contextless" (sc: [4]int) -> [4]int {
	return {sc[0], sc[1], sc[2] - sc[0], sc[3] - sc[1]}
}

@(private = "file")
emit_sprite_span_traced :: proc(sink: ^Sprite_Trace_Sink, ops: []Sprite_Op) {
	if len(ops) == 0 {return}
	if len(ops) == 1 {
		op := &ops[0]
		c := [1]text.Sprite_Constants{op.consts}
		sink.upload(sink.ctx, c[:])
		sink.draw(sink.ctx, &op.rec.sprite, sprite_scissor_rect(op.scissor), 0)
		return
	}
	consts: [SPRITE_BATCH_CAP]text.Sprite_Constants = ---
	off := 0
	rem := len(ops)
	for rem > 0 {
		k := min(rem, SPRITE_BATCH_CAP)
		chunk := ops[off:off + k]
		for j in 0 ..< k {consts[j] = chunk[j].consts}
		sink.upload(sink.ctx, consts[:k])
		for j in 0 ..< k {
			op := &chunk[j]
			sink.draw(sink.ctx, &op.rec.sprite, sprite_scissor_rect(op.scissor), 4 * j)
		}
		off += k
		rem -= k
	}
}

@(private = "file")
Trace_Upload :: struct {
	consts: [dynamic]text.Sprite_Constants,
	nbytes: int,
}

@(private = "file")
Trace_Draw :: struct {
	sprite:       ^text.Sprite, // borrowed from the caller's record
	scissor:      [4]int, // x, y, width, height
	vertex_start: int,
	consts:       text.Sprite_Constants, // resolved from active upload at vertex_start/4
	upload_idx:   int,
}

@(private = "file")
Trace_Recorder :: struct {
	uploads: [dynamic]Trace_Upload,
	draws:   [dynamic]Trace_Draw,
	bad_vid: int,
}

@(private = "file")
trace_recorder_destroy :: proc(r: ^Trace_Recorder) {
	for &u in r.uploads {
		delete(u.consts)
	}
	delete(r.uploads)
	delete(r.draws)
}

@(private = "file")
trace_upload_cb :: proc(ctx: rawptr, consts: []text.Sprite_Constants) {
	r := (^Trace_Recorder)(ctx)
	u := Trace_Upload {
		consts = make([dynamic]text.Sprite_Constants, len(consts)),
		nbytes = len(consts) * size_of(text.Sprite_Constants),
	}
	copy(u.consts[:], consts)
	append(&r.uploads, u)
}

@(private = "file")
trace_draw_cb :: proc(ctx: rawptr, sprite: ^text.Sprite, scissor: [4]int, vertex_start: int) {
	r := (^Trace_Recorder)(ctx)
	if len(r.uploads) == 0 || vertex_start % 4 != 0 {
		r.bad_vid += 1
		return
	}
	u_idx := len(r.uploads) - 1
	u := &r.uploads[u_idx]
	rec_idx := vertex_start / 4
	if rec_idx < 0 || rec_idx >= len(u.consts) {
		r.bad_vid += 1
		return
	}
	append(&r.draws, Trace_Draw{
		sprite       = sprite,
		scissor      = scissor,
		vertex_start = vertex_start,
		consts       = u.consts[rec_idx],
		upload_idx   = u_idx,
	})
}

@(private = "file")
make_synthetic_ops :: proc(count: int, recs: []Sprite_Rec, allocator := context.allocator) -> []Sprite_Op {
	ops := make([]Sprite_Op, count, allocator)
	for i in 0 ..< count {
		// Alternate repeated runs and texture switches right across 127 / 254 boundaries.
		rec_idx: int
		switch {
		case i == 126:
			rec_idx = 0
		case i == 127:
			rec_idx = 1 % len(recs)
		case i == 253:
			rec_idx = 2 % len(recs)
		case i == 254:
			rec_idx = 3 % len(recs)
		case (i / 3) % 2 == 0:
			rec_idx = 0
		case:
			rec_idx = i % len(recs)
		}
		x0 := (i * 7) % 180
		y0 := (i * 5) % 120
		w := 1 if (i % 11 == 0 || i == 127 || i == 254) else 12 + (i % 19)
		h := 1 if (i % 13 == 0 || i == 126) else 10 + (i % 15)
		ops[i] = Sprite_Op {
			rec = &recs[rec_idx],
			consts = text.Sprite_Constants {
				rect   = {f32(i) * 0.001 - 0.9, f32(i) * 0.002 - 0.8, f32(i) * 0.001 - 0.5, f32(i) * 0.002 - 0.4},
				origin = {i32(x0 - 10), i32(y0 - 5)},
				size   = {i32(w), i32(h)},
			},
			scissor = {x0, y0, x0 + w, y0 + h},
		}
	}
	return ops
}

@(test)
interleave_batch_chunking_and_scalar_oracle :: proc(t: ^testing.T) {
	// Four in-place records whose addresses identify the sprites. They stay put through the
	// comparison and hold no GPU resource.
	recs: [4]Sprite_Rec
	for i in 0 ..< len(recs) {
		recs[i].sprite.ready = true
	}

	// Build a backing array big enough for nonzero starts + 255 sprites.
	backing := make_synthetic_ops(280, recs[:])
	defer delete(backing)

	lengths := [?]int{0, 1, 2, 126, 127, 128, 254, 255}
	starts := [?]int{0, 1, 13}

	for start in starts {
		for n in lengths {
			slice_ops := backing[start:start + n]
			rec: Trace_Recorder
			defer trace_recorder_destroy(&rec)
			sink := Sprite_Trace_Sink {
				upload = trace_upload_cb,
				draw   = trace_draw_cb,
				ctx    = &rec,
			}
			emit_sprite_span_traced(&sink, slice_ops)

			testing.expect_value(t, rec.bad_vid, 0)
			want_uploads := (n + SPRITE_BATCH_CAP - 1) / SPRITE_BATCH_CAP
			testing.expectf(t, len(rec.uploads) == want_uploads, "start=%d n=%d: uploads got %d want %d", start, n, len(rec.uploads), want_uploads)
			testing.expectf(t, len(rec.draws) == n, "start=%d n=%d: draws got %d want %d", start, n, len(rec.draws), n)

			// Verify every upload size, byte cap (< 4096), and total bytes == 32 * n.
			total_bytes := 0
			total_records := 0
			for u, ui in rec.uploads {
				k := len(u.consts)
				testing.expectf(t, k >= 1 && k <= SPRITE_BATCH_CAP, "start=%d n=%d upload %d: bad k=%d", start, n, ui, k)
				testing.expect_value(t, u.nbytes, k * size_of(text.Sprite_Constants))
				testing.expect(t, u.nbytes <= 4064 && u.nbytes < 4096)
				total_bytes += u.nbytes
				total_records += k
			}
			testing.expect_value(t, total_records, n)
			testing.expect_value(t, total_bytes, n * size_of(text.Sprite_Constants))

			// Verify every draw matches the independent scalar oracle in exact order,
			// with vertex_start restarting at 0 on every upload chunk (including 1-op tails).
			for i in 0 ..< n {
				want := &slice_ops[i]
				got := rec.draws[i]
				want_upload_idx := i / SPRITE_BATCH_CAP
				want_local_j := i % SPRITE_BATCH_CAP
				testing.expect_value(t, got.upload_idx, want_upload_idx)
				testing.expect_value(t, got.vertex_start, 4 * want_local_j)
				testing.expect(t, got.vertex_start + 3 <= 507)
				testing.expect_value(t, got.consts, want.consts)
				testing.expect(t, got.sprite == &want.rec.sprite, "draw borrows the op's own sprite record")
				testing.expect_value(t, got.scissor, sprite_scissor_rect(want.scissor))
			}
		}
	}
}

@(test)
interleave_alternating_spans_preserve_boundaries :: proc(t: ^testing.T) {
	// Exercise alternating quads, paths, and sprites (1, 128, 255, 1) and verify
	// upload counts, ordering and non-merging across span boundaries.
	recs: [4]Sprite_Rec
	for i in 0 ..< len(recs) {
		recs[i].sprite.ready = true
	}
	ops := make_synthetic_ops(1 + 128 + 255 + 1, recs[:])
	defer delete(ops)

	spans := [?]Span {
		{.Quads, 0, 2},
		{.Sprites, 0, 1},
		{.Paths, 0, 1}, // boundary even if path is invisible
		{.Sprites, 1, 128},
		{.Quads, 2, 1},
		{.Sprites, 129, 255},
		{.Paths, 1, 1},
		{.Sprites, 384, 1},
	}

	Event :: struct {
		kind: Op_Kind,
		idx:  int,
	}
	scalar_events := make([dynamic]Event)
	defer delete(scalar_events)
	batched_events := make([dynamic]Event)
	defer delete(batched_events)

	scalar_uploads := 0
	batched_uploads := 0
	for sp in spans {
		switch sp.kind {
		case .Quads:
			for i in sp.first ..< sp.first + sp.count {
				append(&scalar_events, Event{.Quads, i})
				append(&batched_events, Event{.Quads, i})
			}
		case .Paths:
			for i in sp.first ..< sp.first + sp.count {
				append(&scalar_events, Event{.Paths, i})
				append(&batched_events, Event{.Paths, i})
			}
		case .Sprites:
			scalar_uploads += sp.count
			for i in sp.first ..< sp.first + sp.count {
				append(&scalar_events, Event{.Sprites, i})
			}
			rec: Trace_Recorder
			defer trace_recorder_destroy(&rec)
			sink := Sprite_Trace_Sink{upload = trace_upload_cb, draw = trace_draw_cb, ctx = &rec}
			emit_sprite_span_traced(&sink, ops[sp.first:sp.first + sp.count])
			batched_uploads += len(rec.uploads)
			testing.expect_value(t, len(rec.draws), sp.count)
			for j in 0 ..< len(rec.draws) {
				testing.expect_value(t, rec.draws[j].consts, ops[sp.first + j].consts)
				append(&batched_events, Event{.Sprites, sp.first + j})
			}
		}
	}

	testing.expect_value(t, scalar_uploads, 385)
	// 1 -> 1, 128 -> 2, 255 -> 3, 1 -> 1 => 7 uploads total (never merged across boundaries).
	testing.expect_value(t, batched_uploads, 7)
	testing.expect_value(t, len(batched_events), len(scalar_events))
	for i in 0 ..< len(scalar_events) {
		testing.expect_value(t, batched_events[i], scalar_events[i])
	}
}

@(private = "file")
verify_clear_image :: proc(t: ^testing.T, img: Image, what: string) {
	want := [4]u8{
		u8(math.round(f64(CLEAR[0]) * 255)),
		u8(math.round(f64(CLEAR[1]) * 255)),
		u8(math.round(f64(CLEAR[2]) * 255)),
		u8(math.round(f64(CLEAR[3]) * 255)),
	}
	bad := 0
	for i := 0; i < len(img.px); i += 4 {
		if img.px[i] != want[0] || img.px[i + 1] != want[1] || img.px[i + 2] != want[2] || img.px[i + 3] != want[3] {
			bad += 1
		}
	}
	testing.expectf(t, bad == 0, "%s: %d pixels were modified on rejected encode", what, bad)
}

@(private = "file")
render_expect_rejected :: proc(
	t: ^testing.T,
	r: ^Rig,
	target, encode_target: paths.Target,
	want_err: Error,
	encodes_before: u64,
	what: string,
) {
	size := [2]int{target.pixels.x, target.pixels.y}
	color: gputest.Color
	if st := gputest.make_color(&r.fixture, &color, size, .Private); !testing.expectf(t, st == .Ok, "%s: gputest.make_color: %v", what, st) {return}
	defer testing.expect_value(t, gputest.release_color(&color), gputest.Status.Ok)
	cmd: gputest.Command
	if st := gputest.begin(&r.fixture, &cmd, &color, size); !testing.expectf(t, st == .Ok, "%s: gputest.begin: %v", what, st) {return}
	defer command_discard(t, &cmd)
	enc, ost := gputest.open(&cmd, .Clear, clear_color(CLEAR))
	if !testing.expectf(t, ost == .Ok && enc != nil, "%s: gputest.open: %v", what, ost) {return}

	sub: Submission
	err: Error
	{
		NS.scoped_autoreleasepool()
		sub, err = view_encode(&r.view, enc, encode_target)
	}

	// Assert nil submission and unchanged counters directly before any view_submission_done.
	testing.expectf(t, err == want_err, "%s: err got %v want %v", what, err, want_err)
	testing.expectf(t, sub.frame == nil, "%s: expected nil submission on rejected/empty encode", what)
	if r.view.current != nil {
		testing.expectf(t, r.view.current.in_flight == 0, "%s: in_flight got %d want 0", what, r.view.current.in_flight)
	}
	testing.expectf(t, r.view.stats.encodes == encodes_before, "%s: encodes changed on %s", what, what)

	// Even a rejected encode is submitted and every clear pixel inspected.
	bgra, rok := readback_bgra(t, &cmd, size)
	view_submission_done(&r.view, sub)
	if !testing.expectf(t, rok, "%s: readback", what) {return}
	defer delete(bgra)
	verify_clear_image(t, bgra_to_image(bgra, size.x, size.y), what)
}

@(test)
interleave_preflight_rejection_and_error_invariants :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)

	// Prepare a valid frame with paths, quads, and >128 sprites (130 sprites in one span)
	// so late tail corruption past the 127-sprite batch cap is exercised.
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "Hi")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}
	f := rig.view.current
	if !testing.expect(t, f != nil && len(f.sprites) >= 1 && len(f.draws) >= 1) {return}

	// Clone the first sprite op 129 more times (incrementing refcount properly) to make a 130-op span.
	base_op := f.sprites[0]
	for _ in 0 ..< 129 {
		base_op.rec.refs += 1
		append(&f.sprites, base_op)
	}
	for &sp in f.spans {
		if sp.kind == .Sprites {
			sp.count = len(f.sprites)
		}
	}
	if !testing.expect_value(t, validate_frame(&rig.view, f), Error.None) {return}

	last_idx := len(f.sprites) - 1
	encodes_before := rig.view.stats.encodes

	// 1. Corrupt final sprite record (rec == nil).
	saved_rec := f.sprites[last_idx].rec
	f.sprites[last_idx].rec = nil
	render_expect_rejected(t, &rig, in_.target, in_.target, .Stale, encodes_before, "nil final sprite rec")
	f.sprites[last_idx].rec = saved_rec

	// 2. Corrupt final sprite scissor (out of target bounds).
	saved_sc := f.sprites[last_idx].scissor
	f.sprites[last_idx].scissor[2] = in_.target.pixels.x + 1
	render_expect_rejected(t, &rig, in_.target, in_.target, .Bad_Input, encodes_before, "oob final sprite scissor")
	f.sprites[last_idx].scissor = saved_sc

	// 3. Corrupt final sprite dimensions.
	saved_sz := f.sprites[last_idx].consts.size
	f.sprites[last_idx].consts.size.x += 1
	render_expect_rejected(t, &rig, in_.target, in_.target, .Bad_Input, encodes_before, "mismatched final sprite size")
	f.sprites[last_idx].consts.size = saved_sz

	// 4. Corrupt sprite span range.
	sp_idx := -1
	for sp, idx in f.spans {
		if sp.kind == .Sprites {sp_idx = idx; break}
	}
	if !testing.expect(t, sp_idx >= 0) {return}
	saved_count := f.spans[sp_idx].count
	f.spans[sp_idx].count += 1
	render_expect_rejected(t, &rig, in_.target, in_.target, .Bad_Input, encodes_before, "oob sprite span range")
	f.spans[sp_idx].count = saved_count

	// 5. Stale target.
	wrong_target := in_.target
	wrong_target.pixels.y += 1
	render_expect_rejected(t, &rig, in_.target, wrong_target, .Stale, encodes_before, "stale target")

	// 6. Nil encoder.
	{
		sub, err := view_encode(&rig.view, nil, in_.target)
		testing.expect_value(t, err, Error.Bad_Input)
		testing.expect(t, sub.frame == nil)
		testing.expect_value(t, f.in_flight, 0)
		testing.expect_value(t, rig.view.stats.encodes, encodes_before)
	}

	// 7. Split-span path budget failure during whole-frame encode preflight:
	// two separate 1-draw path spans around the sprite span must exceed `limits.draws = 1`
	// as a whole array so split spans cannot reset the budget and nothing is emitted.
	{
		d0 := f.draws[0]
		d_first := len(f.draws)
		append(&f.draws, d0)
		append(&f.spans, Span{.Paths, d_first, 1})
		testing.expect(t, len(f.draws) >= 2)
		testing.expect_value(t, validate_frame(&rig.view, f), Error.None)

		saved_draws_limit := rig.pp.limits.draws
		rig.pp.limits.draws = len(f.draws) - 1
		render_expect_rejected(t, &rig, in_.target, in_.target, .Limit, encodes_before, "split-span path budget failure")
		rig.pp.limits.draws = saved_draws_limit

		pop(&f.spans)
		pop(&f.draws)
	}

	// 8. Empty spans returns nil submission, .None, and unchanged counters.
	empty_in := in_
	empty_in.clip = gpu.Rect{0, 0, 0, 0}
	if !testing.expect_value(t, view_prepare(&rig.view, &empty_in), Error.None) {return}
	testing.expect_value(t, len(rig.view.current.spans), 0)
	render_expect_rejected(t, &rig, empty_in.target, empty_in.target, .None, encodes_before, "empty frame")
}

@(private = "file")
Alloc_Counter :: struct {
	backing: runtime.Allocator,
	calls:   int,
}

@(private = "file")
alloc_counter_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, align: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	c := (^Alloc_Counter)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		c.calls += 1
	}
	return c.backing.procedure(c.backing.data, mode, size, align, old, old_size, loc)
}

@(private = "file")
encode_once_no_done :: proc(t: ^testing.T, r: ^Rig, target: paths.Target) -> (sub: Submission, ok: bool) {
	// Timing, allocation and retirement runs omit staging: nothing is read back.
	size := [2]int{target.pixels.x, target.pixels.y}
	color: gputest.Color
	if st := gputest.make_color(&r.fixture, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {return {}, false}
	defer testing.expect_value(t, gputest.release_color(&color), gputest.Status.Ok)
	cmd: gputest.Command
	if st := gputest.begin(&r.fixture, &cmd, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {return {}, false}
	defer command_discard(t, &cmd)
	enc, ost := gputest.open(&cmd, .Clear, gpu.Clear_Color{0.1, 0.2, 0.3, 1})
	if !testing.expectf(t, ost == .Ok && enc != nil, "gputest.open: %v", ost) {return {}, false}

	// Instrument context.allocator and context.temp_allocator during view_encode only. The
	// allocators are restored before any later exit and before submission.
	ca := Alloc_Counter{backing = context.allocator}
	ta := Alloc_Counter{backing = context.temp_allocator}
	err: Error
	{
		NS.scoped_autoreleasepool()
		saved_ctx := context.allocator
		saved_tmp := context.temp_allocator
		context.allocator = runtime.Allocator{procedure = alloc_counter_proc, data = &ca}
		context.temp_allocator = runtime.Allocator{procedure = alloc_counter_proc, data = &ta}
		sub, err = view_encode(&r.view, enc, target)
		context.allocator = saved_ctx
		context.temp_allocator = saved_tmp
	}
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ca.calls, 0)
	testing.expect_value(t, ta.calls, 0)

	if st := gputest.end(&cmd); !testing.expectf(t, st == .Ok, "gputest.end: %v", st) {
		// Unsubmitted work is discarded by the deferred cleanup; balance its token here.
		command_discard(t, &cmd)
		view_submission_done(&r.view, sub)
		return {}, false
	}
	if st := gputest.commit(&cmd); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		command_discard(t, &cmd)
		view_submission_done(&r.view, sub)
		return {}, false
	}
	st := gputest.wait(&cmd)
	for st == .Pending {
		st = gputest.wait(&cmd)
	}
	completed := testing.expectf(t, st == .Ok, "command did not complete: %v", st)
	testing.expect_value(t, gputest.close(&cmd), gputest.Status.Ok)
	// A completed command transfers its token to the caller for delayed reporting. A failed
	// one was terminal as well, but the test is already failing: hand the token back all
	// the same so the caller balances it exactly once.
	return sub, err == .None && completed
}

@(test)
interleave_submissions_retirement_eviction_and_allocations :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	view_destroy(&rig.view)

	va: mem.Tracking_Allocator
	mem.tracking_allocator_init(&va, context.allocator)
	defer mem.tracking_allocator_destroy(&va)
	if !testing.expect_value(t, view_init(&rig.view, gputest.renderer(&rig.fixture), &rig.pp, &rig.tp, mem.tracking_allocator(&va)), Error.None) {return}
	// Registered after the allocator's destroy so an early return destroys the view first.
	defer view_destroy(&rig.view)

	// Outstanding completion tokens: 0 = 1a, 1 = 1b, 2 = 2, 3 = 3. Registered last so an
	// early exit balances them before the view goes away. Reported entries are zeroed.
	toks: [4]Submission
	defer {
		for tok in toks {view_submission_done(&rig.view, tok)}
	}

	// Gen 1: multi-sprite frame (>128 sprites).
	fx1: Pixel_Fixture
	pixel_fixture(&fx1, false, "A1")
	in1 := fixture_input(&fx1.doc, &fx1.cat, &fx1.side, 10000, 1, 1)
	if !testing.expect_value(t, view_prepare(&rig.view, &in1), Error.None) {return}
	f1 := rig.view.current
	testing.expect_value(t, len(f1.sprites), 1)
	base_op := f1.sprites[0]
	for _ in 0 ..< 139 {
		base_op.rec.refs += 1
		append(&f1.sprites, base_op)
	}
	for &sp in f1.spans {
		if sp.kind == .Sprites {sp.count = len(f1.sprites)}
	}
	testing.expect_value(t, len(f1.sprites), 140)

	allocs_before := va.total_allocation_count
	ok1a, ok1b: bool
	toks[0], ok1a = encode_once_no_done(t, &rig, in1.target)
	toks[1], ok1b = encode_once_no_done(t, &rig, in1.target)
	if !ok1a || !ok1b {return}
	// View allocator also had zero calls during batched view_encode.
	testing.expect_value(t, va.total_allocation_count, allocs_before)
	testing.expect_value(t, f1.in_flight, 2)

	// Gen 2: replaces Gen 1 with different label (evicts A1 from cache, retires Gen 1).
	fx2: Pixel_Fixture
	pixel_fixture(&fx2, false, "B2")
	in2 := fixture_input(&fx2.doc, &fx2.cat, &fx2.side, 10000, 1, 2)
	if !testing.expect_value(t, view_prepare(&rig.view, &in2), Error.None) {return}
	testing.expect_value(t, len(rig.view.retired), 1)
	testing.expect_value(t, len(rig.view.cache), 1)
	ok2: bool
	toks[2], ok2 = encode_once_no_done(t, &rig, in2.target)
	if !ok2 {return}

	// Gen 3: replaces Gen 2 with another label (2 retired + 1 current == limits.generations == 3).
	fx3: Pixel_Fixture
	pixel_fixture(&fx3, false, "C3")
	in3 := fixture_input(&fx3.doc, &fx3.cat, &fx3.side, 10000, 1, 3)
	if !testing.expect_value(t, view_prepare(&rig.view, &in3), Error.None) {return}
	testing.expect_value(t, len(rig.view.retired), 2)
	ok3: bool
	toks[3], ok3 = encode_once_no_done(t, &rig, in3.target)
	if !ok3 {return}

	// Complete in reverse order: sub3, sub2, sub1b, sub1a.
	view_submission_done(&rig.view, toks[3])
	toks[3] = {}
	testing.expect_value(t, rig.view.current.in_flight, 0)
	testing.expect_value(t, len(rig.view.retired), 2)

	view_submission_done(&rig.view, toks[2])
	toks[2] = {}
	testing.expect_value(t, len(rig.view.retired), 1) // Gen 2 reaped; Gen 1 still has 2 in_flight

	view_submission_done(&rig.view, toks[1])
	toks[1] = {}
	testing.expect_value(t, len(rig.view.retired), 1) // Gen 1 still has 1 in_flight

	view_submission_done(&rig.view, toks[0])
	toks[0] = {}
	testing.expect_value(t, len(rig.view.retired), 0) // Gen 1 reaped cleanly

	view_destroy(&rig.view)
	testing.expect_value(t, len(va.bad_free_array), 0)
	testing.expect_value(t, len(va.allocation_map), 0)
}
