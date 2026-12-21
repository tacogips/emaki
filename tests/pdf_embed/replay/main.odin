#+build darwin
package main

// Replays odin/pdf_embed/embed.qnt traces through the public pdf_embed API. Only the typed
// action of a row is applied. The expected state of the row is compared with what init,
// resolve, snapshot, can_scroll, frame_fresh and the provider report, and is never copied back.
//
// Slot 0 is a "pdf-page" with an off-center crop and slot 1 is a "pdf-book" over pages 2 to 4
// of the same source. Gesture coordinates are fixed per layout so each gesture is a
// nondegenerate polygon. Exit codes are those of the quint-odin driver, plus 4 when teardown
// leaves a lease, a texture or a frame behind.

import "base:runtime"
import "core:fmt"
import "core:os"
import eh "emaki:element_host"
import page "emaki:page"
import pc "emaki:pdf_cache"
import pe "emaki:pdf_embed"
import rd "emaki:pdf_reader"
import q "../../../quint-odin"

ELEMENT_BASE :: u64(100)
PAGE_ABS :: 1
KINDS := [SLOTS]string{"pdf-page", "pdf-book"}
PAYLOADS := [SLOTS]string{"doc.pdf#page=2&crop=0.25,0.25,0.75,0.75", "doc.pdf#pages=2-4"}
BAD_PAYLOAD :: "doc.pdf#bogus"
HIGHLIGHT_RECT :: page.Norm_Rect{3000, 3000, 4000, 4000}
WHEEL_NOTCH :: f32(3)
FRAME_SCALE :: f32(1)

// The operations of the model in the order they are reported.
OPS :: [?]string {
	"init", "report", "host_visible", "resolve", "deny", "layout", "set_visible", "set_tool", "highlights",
	"choose", "wheel", "down", "move", "up", "cancel", "prepare", "complete", "poll", "release", "destroy",
}

op_hits: [len(OPS)]int
steps_applied: int
teardown_failures: int

State :: struct {
	ready:                      bool,
	fx:                         Fx,
	cache:                      pc.Page_Bitmap_Cache,
	reg:                        rd.Registry,
	e:                          pe.Embeds,
	cache_up, reg_up, embeds_up: bool,
	destroyed:                  bool,
	acquired, dropped:          int,
	deny:                       bool,
	host:                       eh.Host,
	rev:                        u64,
	variant:                    [SLOTS]int, // key variant of the last accepted report
	held:                       [SLOTS]pe.Token,
	geom:                       [SLOTS]int, // last valid layout of the slot
	frames:                     [dynamic]pe.Frame,
	total:                      int,
	out:                        Out_E,
}

// --- provider ------------------------------------------------------------------------------

provider_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	s := cast(^State)user
	if s.deny {
		return {}, .Unavailable
	}
	s.acquired += 1
	return eh.Lease{handle = s, source = page.Page_Source{state = &s.fx, table = &fx_table}}, .None
}

provider_drop :: proc(user: rawptr, handle: rawptr) {
	(cast(^State)user).dropped += 1
}

drop_sink :: proc(state: rawptr, ev: pc.Drop) {}

// --- names shared with the model ------------------------------------------------------------

error_name :: proc(err: pe.Error) -> string {
	#partial switch err {
	case .None:
		return "none"
	case .Stale:
		return "stale"
	case .Invalid:
		return "invalid"
	case .Hidden:
		return "hidden"
	case .No_Layout:
		return "no_layout"
	case .Out_Of_Range:
		return "out_of_range"
	}
	return "other"
}

fallback_name :: proc(err: eh.Error) -> string {
	#partial switch err {
	case .Stale:
		return "stale"
	case .Hidden:
		return "hidden"
	case .Unavailable:
		return "unavailable"
	case .Invalid_Spec:
		return "invalid_spec"
	}
	return "other"
}

tool_of :: proc(n: int) -> rd.Tool {
	switch n {
	case 1:
		return .Text_Drag
	case 2:
		return .Lasso
	}
	return .Browse
}

tool_number :: proc(t: rd.Tool) -> int {
	switch t {
	case .Browse:
		return 0
	case .Text_Drag:
		return 1
	case .Lasso:
		return 2
	}
	return -1
}

rect_of :: proc(layout: int) -> pe.Rect {
	switch layout {
	case 1:
		return pe.Rect{0, 0, 200, 150}
	case 2:
		return pe.Rect{0, 0, 100, 75}
	}
	return {}
}

// The three samples of a gesture: a corner, the next corner and the opposite corner of the
// content, so a text drag has area and a lasso with one move is a triangle.
Gesture :: struct {
	down, move, up: [2]f32,
}

gesture_of :: proc(layout: int) -> Gesture {
	if layout == 2 {
		return Gesture{{5, 5}, {95, 5}, {95, 70}}
	}
	return Gesture{{10, 10}, {190, 10}, {190, 140}}
}

key_of :: proc(slot, variant: int) -> eh.Key {
	id := ELEMENT_BASE + 1 + u64(slot)
	switch variant {
	case 1:
		return eh.Key{id, KINDS[slot], PAYLOADS[slot]}
	case 2:
		return eh.Key{id, KINDS[slot], BAD_PAYLOAD}
	}
	return {}
}

// Unused action fields are zero in a well-formed trace.
shape :: proc(a: Action, slot, rev, ka, kb, n, flag: bool) -> bool {
	unused_zero := (slot || a.slot == 0) && (rev || a.rev == 0) && (ka || a.ka == 0)
	unused_zero = unused_zero && (kb || a.kb == 0) && (n || a.n == 0) && (flag || !a.flag)
	return unused_zero && a.slot >= 0 && a.slot < SLOTS
}

op_index :: proc(name: string) -> int {
	for op, i in OPS {
		if op == name {
			return i
		}
	}
	return -1
}

// --- driver ----------------------------------------------------------------------------------

fresh_out :: proc() -> Out_E {
	return Out_E{err = "none"}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || s.ready || !shape(a, false, false, false, false, false, false) {
		return false
	}
	steps_applied += 1
	op_hits[0] += 1
	fx_init(&s.fx)
	if pc.cache_init(&s.cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, nil, context.allocator) != .None {
		return false
	}
	s.cache_up = true
	if rd.registry_init(&s.reg, &s.cache, rd.Drop_Sink{state = s, drop = drop_sink}, context.allocator) != .None {
		return false
	}
	s.reg_up = true
	provider := eh.Provider {
		user    = s,
		acquire = provider_acquire,
		drop    = provider_drop,
	}
	if pe.init(&s.e, context.allocator, provider, &s.cache, &s.reg) != .None {
		return false
	}
	s.embeds_up = true
	host, err := pe.open(&s.e)
	if err != .None {
		return false
	}
	s.host = host
	s.out = fresh_out()
	s.ready = true
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	index := op_index(a.op)
	if !s.ready || s.destroyed || index <= 0 {
		return false
	}
	if a.slot < 0 || a.slot >= SLOTS {
		return false
	}
	steps_applied += 1
	op_hits[index] += 1
	s.out = fresh_out()
	slot := a.slot
	tok := s.held[slot]
	switch a.op {
	case "report":
		if !shape(a, false, true, true, true, false, false) || a.ka < 0 || a.ka > 2 || a.kb < 0 || a.kb > 2 || a.rev < 0 {
			return false
		}
		keys: [SLOTS]eh.Key
		count := 0
		for i in 0 ..< SLOTS {
			variant := a.ka if i == 0 else a.kb
			if variant != 0 {
				keys[count] = key_of(i, variant)
				count += 1
			}
		}
		err := pe.report(&s.e, s.host, u64(a.rev), keys[:count])
		s.out.err = error_name(err)
		if err == .None {
			s.rev = u64(a.rev)
			s.variant = {a.ka, a.kb}
		}
	case "host_visible":
		if !shape(a, false, true, false, false, false, true) || a.rev < 0 {
			return false
		}
		s.out.err = error_name(pe.set_host_visible(&s.e, s.host, u64(a.rev), a.flag))
	case "resolve":
		if !shape(a, true, true, true, false, false, false) || a.rev < 0 || a.ka < 1 || a.ka > 2 {
			return false
		}
		r := pe.resolve(&s.e, eh.Context{s.host, u64(a.rev), key_of(slot, a.ka)}, 0)
		if r.ok {
			s.held[slot] = r.resolved.token
			s.out.fb = "ok"
		} else {
			s.out.fb = fallback_name(r.fallback.err)
		}
	case "deny":
		if !shape(a, false, false, false, false, false, true) {
			return false
		}
		s.deny = a.flag
	case "layout":
		if !shape(a, true, false, false, false, true, false) || a.n < 0 || a.n > 2 {
			return false
		}
		rect := rect_of(a.n)
		err := pe.layout(&s.e, tok, rect, rect)
		s.out.err = error_name(err)
		if err == .None && a.n != 0 {
			s.geom[slot] = a.n
		}
	case "set_visible":
		if !shape(a, true, false, false, false, false, true) {
			return false
		}
		s.out.err = error_name(pe.set_visible(&s.e, tok, a.flag))
	case "set_tool":
		if !shape(a, true, false, false, false, true, false) || a.n < 0 || a.n > 2 {
			return false
		}
		s.out.err = error_name(pe.set_tool(&s.e, tok, tool_of(a.n)))
	case "highlights":
		if !shape(a, true, false, false, false, true, false) || a.n < 0 || a.n > 2 {
			return false
		}
		rects := [1]page.Norm_Rect{HIGHLIGHT_RECT}
		hs: [2]page.Page_Highlight
		for i in 0 ..< a.n {
			hs[i] = page.Page_Highlight {
				id    = u64(i + 1),
				page  = PAGE_ABS,
				rects = rects[:],
				rgba  = {1, 1, 0, 0.5},
			}
		}
		s.out.err = error_name(pe.set_highlights(&s.e, tok, hs[:a.n]))
	case "choose":
		if !shape(a, true, false, false, false, true, false) || a.n < 0 {
			return false
		}
		how, err := pe.choose_page(&s.e, tok, u32(a.n))
		s.out.err = error_name(err)
		s.out.chose = "deferred" if how == .Deferred else "done"
	case "wheel":
		if !shape(a, true, false, false, false, false, true) {
			return false
		}
		res := pe.scroll(&s.e, tok, WHEEL_NOTCH if a.flag else -WHEEL_NOTCH, .Lines)
		s.out.consumed = res.consumed
		s.out.err = error_name(res.err)
	case "down":
		if !shape(a, false, false, false, false, false, false) {
			return false
		}
		at := gesture_of(s.geom[0]).down
		res := pe.down(&s.e, s.held[0], at.x, at.y)
		s.out.consumed = res.consumed
		s.out.cap_out = int(res.capture.serial)
		s.out.err = error_name(res.err)
	case "move":
		if !shape(a, false, false, false, false, true, false) || a.n < 0 {
			return false
		}
		at := gesture_of(s.geom[0]).move
		res := pe.move(&s.e, s.held[0], pe.Capture{s.held[0].uid, u64(a.n)}, at.x, at.y)
		s.out.consumed = res.consumed
		s.out.err = error_name(res.err)
	case "up":
		if !shape(a, false, false, false, false, true, false) || a.n < 0 {
			return false
		}
		at := gesture_of(s.geom[0]).up
		res := pe.up(&s.e, s.held[0], pe.Capture{s.held[0].uid, u64(a.n)}, at.x, at.y)
		s.out.consumed = res.consumed
		s.out.err = error_name(res.err)
		if sel, has := res.selection.?; has {
			s.out.emitted = 1
			s.total += 1
			if id, with_id := sel.embed_id.?; with_id {
				s.out.sel_id = int(id)
			}
			s.out.sel_source = int(sel.source_rev)
			s.out.sel_page = int(sel.abs_page)
			page.selection_destroy(&sel)
		}
	case "cancel":
		if !shape(a, true, false, false, false, false, false) {
			return false
		}
		res := pe.cancel(&s.e, tok)
		s.out.consumed = res.consumed
		s.out.err = error_name(res.err)
	case "prepare":
		if !shape(a, true, false, false, false, false, false) {
			return false
		}
		ctx := eh.Context{s.host, s.rev, key_of(slot, s.variant[slot])}
		frame, err := pe.frame_prepare(&s.e, tok, ctx, FRAME_SCALE)
		s.out.err = error_name(err)
		if err == .None {
			if _, aerr := append(&s.frames, frame); aerr != nil {
				pe.frame_destroy(&frame)
				return false
			}
		}
	case "complete":
		if !shape(a, false, false, false, false, true, false) || a.n < 0 || a.n >= len(s.frames) {
			return false
		}
		pe.frame_destroy(&s.frames[a.n])
		ordered_remove(&s.frames, a.n)
	case "poll":
		if !shape(a, false, false, false, false, false, false) {
			return false
		}
		left, err := pe.poll(&s.e)
		s.out.pending = left
		s.out.err = error_name(err)
	case "release":
		if !shape(a, false, false, false, false, false, false) {
			return false
		}
		s.out.err = error_name(pe.release(&s.e, s.host))
	case "destroy":
		if !shape(a, false, false, false, false, false, false) || len(s.frames) != 0 {
			return false
		}
		err := pe.destroy(&s.e)
		s.out.err = error_name(err)
		s.destroyed = err == .None
	case:
		return false
	}
	return true
}

observe :: proc(s: ^State, slot: int) -> Obs_E {
	tok := s.held[slot]
	snap, err := pe.snapshot(&s.e, tok)
	if err != .None {
		return {}
	}
	return Obs_E {
		valid = true,
		page = int(snap.page) - int(snap.lo),
		tool = tool_number(snap.tool),
		visible = snap.visible,
		laid = snap.has_layout,
		cap = snap.capture_active,
		points = snap.points,
		hl = snap.highlights,
		can_up = pe.can_scroll(&s.e, tok, .Up),
	}
}

compare :: proc(s: ^State, ex: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "out.err", ex.out.err, s.out.err) && ok
	ok = q.check_field(diffs, "out.fb", ex.out.fb, s.out.fb) && ok
	ok = q.check_field(diffs, "out.consumed", ex.out.consumed, s.out.consumed) && ok
	ok = q.check_field(diffs, "out.emitted", ex.out.emitted, s.out.emitted) && ok
	ok = q.check_field(diffs, "out.capOut", ex.out.cap_out, s.out.cap_out) && ok
	ok = q.check_field(diffs, "out.chose", ex.out.chose, s.out.chose) && ok
	ok = q.check_field(diffs, "out.selId", ex.out.sel_id, s.out.sel_id) && ok
	ok = q.check_field(diffs, "out.selSource", ex.out.sel_source, s.out.sel_source) && ok
	ok = q.check_field(diffs, "out.selPage", ex.out.sel_page, s.out.sel_page) && ok
	ok = q.check_field(diffs, "out.pending", ex.out.pending, s.out.pending) && ok
	// Live leases are the provider's acquisitions that have not been dropped.
	ok = q.check_field(diffs, "st.live", ex.live, s.acquired - s.dropped) && ok
	ok = q.check_field(diffs, "st.total", ex.total, s.total) && ok
	ok = q.check_field(diffs, "st.frames", ex.frames, len(s.frames)) && ok
	for i in 0 ..< SLOTS {
		ok = q.check_field(diffs, fmt.tprintf("st.held[%d].uid", i), ex.held[i].uid, int(s.held[i].uid)) && ok
		ok = q.check_field(diffs, fmt.tprintf("st.held[%d].igen", i), ex.held[i].igen, int(s.held[i].igen)) && ok
		got := observe(s, i)
		want := ex.obs[i]
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].valid", i), want.valid, got.valid) && ok
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].page", i), want.page, got.page) && ok
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].tool", i), want.tool, got.tool) && ok
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].visible", i), want.visible, got.visible) && ok
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].laid", i), want.laid, got.laid) && ok
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].cap", i), want.cap, got.cap) && ok
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].points", i), want.points, got.points) && ok
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].hl", i), want.hl, got.hl) && ok
		ok = q.check_field(diffs, fmt.tprintf("obs[%d].canUp", i), want.can_up, got.can_up) && ok
	}
	fresh := make([]bool, len(s.frames), context.temp_allocator)
	for i in 0 ..< len(s.frames) {
		fresh[i] = pe.frame_fresh(&s.e, &s.frames[i])
	}
	ok = q.check_list(diffs, "fresh", ex.fresh, fresh) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

teardown_fail :: proc(format: string, args: ..any) {
	teardown_failures += 1
	fmt.eprint("teardown: ")
	fmt.eprintfln(format, ..args)
}

// Completes frames, closes the host, drains and destroys, then checks every count. Whatever a
// trace did not finish is finished here, so each failure names a real leak.
cleanup :: proc(s: ^State) {
	for &f in s.frames {
		pe.frame_destroy(&f)
	}
	delete(s.frames)
	if s.embeds_up && !s.destroyed {
		pe.release(&s.e, s.host) // already released is a stale no-op
		left, perr := pe.poll(&s.e)
		if perr != .None || left != 0 {
			teardown_fail("poll left %d pending leases (%v)", left, perr)
		}
		if derr := pe.destroy(&s.e); derr != .None {
			teardown_fail("destroy returned %v", derr)
		}
	}
	if s.cache_up {
		pc.cache_shutdown(&s.cache)
	}
	if s.reg_up {
		rd.registry_destroy(&s.reg)
	}
	if s.acquired != s.dropped {
		teardown_fail("%d acquired, %d dropped", s.acquired, s.dropped)
	}
	if s.fx.text_acq != s.fx.text_rel || s.fx.reg_acq != s.fx.reg_rel {
		teardown_fail("text %d/%d regions %d/%d", s.fx.text_acq, s.fx.text_rel, s.fx.reg_acq, s.fx.reg_rel)
	}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "pdf_embed",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	code := q.run_cli(driver)
	if code == 0 {
		if teardown_failures > 0 {
			fmt.eprintfln("replay teardown failed %d checks", teardown_failures)
			code = 4
		} else {
			fmt.printfln("pdf_embed replay steps=%d", steps_applied)
			fmt.print("pdf_embed replay ops")
			for op, i in OPS {
				fmt.printf(" %s=%d", op, op_hits[i])
			}
			fmt.println()
		}
	}
	os.exit(code)
}
