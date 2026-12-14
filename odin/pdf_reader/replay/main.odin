#+build darwin
package main

// Real Odin replay of odin/pdf_reader/reader.qnt ITF traces.
//
// Inputs come only from the decoded action fields (op, in_a, in_b). Every transition runs
// through the PUBLIC pdf_reader API on a real reader, a real registry and a real headless
// page bitmap cache with a deterministic Page_Source: set_layout / set_tool / set_range /
// go_to_page / key / set_visible, mouse down/move/up, registry_deliver, take_dirty,
// reader_prepare, ticket_abort / ticket_submit / ticket_complete_manual,
// registry_retire_done, reader_unsubscribe and reader_release. Nothing from the expected state
// is ever copied into the implementation.
//
// Three protocol choices are explicit and mirror the model: "warm" prepares a frame, aborts it
// and polls the cache (not the registry, so no notification is delivered) until every worker
// job is applied, which makes the demanded pages resident; mouse move number k goes to one of
// four fixed positions so the polygon of a valid drag is never degenerate; and "mouse_same"
// goes back to the press position, a degenerate polygon. The reader starts with the bounds
// (0, 0, 1000, 10000) set by the driver; every other bounds value comes from a "set_bounds" input.
//
// After init and every step the driver compares the operation and its output, and all
// observables: layout, tool, range, current page (also the sentinel of an empty range), zoom,
// scroll, bounds, visibility, drag and its sample count, dirty flag (a fresh reader is dirty:
// nothing is taken to hide that), the published cache demand (page window and both LODs per
// page), notification count (for a live reader), the subscription, consumer and released flags,
// the stale delivery count, the number and state of the live tickets, their leases, the
// registry's live ticket and lease counters, and the ticket and consumer-release counters. The
// model's ghost fields frz/ufrz are decoded and not compared (they only constrain the model).
//
// Memory: state uses context.allocator, which run_cli wraps in a tracking allocator, so a
// leak fails the replay.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:time"
import page "../../page"
import pc "../../pdf_cache"
import q "../../../vendor/raven/quint-odin"
import rd ".."

VARS := []string{"op", "in_a", "in_b", "out", "s"}

S_FIELDS := []string {
	"released", "subscribed", "consumer", "layout", "tool", "lo", "hi", "cur", "vis", "drag",
	"dpage", "moved", "same", "dirty", "notif", "stale", "warm", "z", "sc", "hb", "bh", "dl",
	"dh", "frz", "ufrz", "tks", "crel", "tprep", "tsub", "tret", "tabt",
}

// ---------------------------------------------------------------------------
// Deterministic Page_Source: three pages, a text layer on each, no image regions.

FIX_ID :: u64(0xC0DE)

Fix :: struct {
	words:  [3][2]page.Word_Box,
	blocks: [3][1]page.Text_Block,
}

TEXTS := [3]string{"Alpha beta", "Gamma delta", "Eps zeta"}

fix_init :: proc(f: ^Fix) {
	for pg in 0 ..< 3 {
		txt := TEXTS[pg]
		sp := 0
		for i in 0 ..< len(txt) {
			if txt[i] == ' ' {
				sp = i
			}
		}
		f.words[pg][0] = page.Word_Box{start = 0, end = uint(sp), rect = page.Norm_Rect{1000, 1000, 3000, 1500}}
		f.words[pg][1] = page.Word_Box{start = uint(sp + 1), end = uint(len(txt)), rect = page.Norm_Rect{3500, 1000, 5500, 1500}}
		f.blocks[pg][0] = page.Text_Block{id = u32(pg + 1), text = txt, words = f.words[pg][:]}
	}
}

fix_id :: proc(state: rawptr) -> u64 {
	return FIX_ID
}

fix_count :: proc(state: rawptr) -> u32 {
	return 3
}

fix_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	switch pg {
	case 0:
		return page.Page_Meta{width = 600, height = 800, kind = page.source_kind_pdf()}, true
	case 1:
		return page.Page_Meta{width = 800, height = 400, kind = page.source_kind_pdf()}, true
	case 2:
		return page.Page_Meta{width = 600, height = 600, kind = page.source_kind_pdf()}, true
	}
	return {}, false
}

fix_text :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	if pg >= 3 {
		return {}, false, .None
	}
	f := (^Fix)(state)
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = f.blocks[pg][:]}}, true, .None
}

fix_regions :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

fix_render :: proc(state: rawptr, pg, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	bm, res := page.bitmap_init(width_px, height_px, allocator)
	if res != .None {
		return {}, {}, res
	}
	for i := 0; i + 3 < len(bm.pixels); i += 4 {
		bm.pixels[i] = u8(40 + 60 * pg)
		bm.pixels[i + 1] = 120
		bm.pixels[i + 2] = 200
		bm.pixels[i + 3] = 255
	}
	return bm, {}, .None
}

fix_table := page.Page_Source_Table {
	source_id     = fix_id,
	page_count    = fix_count,
	page_meta     = fix_meta,
	text_layer    = fix_text,
	image_regions = fix_regions,
	render        = fix_render,
}

// ---------------------------------------------------------------------------
// Typed action and expected state

Action :: struct {
	op:   string,
	a, b: int,
}

Tk :: struct {
	leases, st: int,
}

Obs :: struct {
	released, subscribed, consumer: bool,
	layout, tool, lo, hi, cur:      int,
	vis, drag:                      bool,
	dpage, moved, same:             int,
	dirty:                          bool,
	notif, stale:                   int,
	warm:                           bool,
	z, sc:                          int,
	hb, ufrz:                       bool,
	bh, dl, dh, frz:                int,
	tks:                            []Tk,
	crel, tprep, tsub, tret, tabt:  int,
}

Expected :: struct {
	op:  string,
	out: int,
	s:   Obs,
}

decode_obs :: proc(v: q.Value, a: runtime.Allocator) -> (o: Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	o.released = q.expect_bool(q.field_value(rec, "released")) or_return
	o.subscribed = q.expect_bool(q.field_value(rec, "subscribed")) or_return
	o.consumer = q.expect_bool(q.field_value(rec, "consumer")) or_return
	o.layout = q.expect_int(q.field_value(rec, "layout"), int) or_return
	o.tool = q.expect_int(q.field_value(rec, "tool"), int) or_return
	o.lo = q.expect_int(q.field_value(rec, "lo"), int) or_return
	o.hi = q.expect_int(q.field_value(rec, "hi"), int) or_return
	o.cur = q.expect_int(q.field_value(rec, "cur"), int) or_return
	o.vis = q.expect_bool(q.field_value(rec, "vis")) or_return
	o.drag = q.expect_bool(q.field_value(rec, "drag")) or_return
	o.dpage = q.expect_int(q.field_value(rec, "dpage"), int) or_return
	o.moved = q.expect_int(q.field_value(rec, "moved"), int) or_return
	o.same = q.expect_int(q.field_value(rec, "same"), int) or_return
	o.z = q.expect_int(q.field_value(rec, "z"), int) or_return
	o.sc = q.expect_int(q.field_value(rec, "sc"), int) or_return
	o.hb = q.expect_bool(q.field_value(rec, "hb")) or_return
	o.bh = q.expect_int(q.field_value(rec, "bh"), int) or_return
	o.dl = q.expect_int(q.field_value(rec, "dl"), int) or_return
	o.dh = q.expect_int(q.field_value(rec, "dh"), int) or_return
	o.frz = q.expect_int(q.field_value(rec, "frz"), int) or_return
	o.ufrz = q.expect_bool(q.field_value(rec, "ufrz")) or_return
	o.dirty = q.expect_bool(q.field_value(rec, "dirty")) or_return
	o.notif = q.expect_int(q.field_value(rec, "notif"), int) or_return
	o.stale = q.expect_int(q.field_value(rec, "stale"), int) or_return
	o.warm = q.expect_bool(q.field_value(rec, "warm")) or_return
	o.crel = q.expect_int(q.field_value(rec, "crel"), int) or_return
	o.tprep = q.expect_int(q.field_value(rec, "tprep"), int) or_return
	o.tsub = q.expect_int(q.field_value(rec, "tsub"), int) or_return
	o.tret = q.expect_int(q.field_value(rec, "tret"), int) or_return
	o.tabt = q.expect_int(q.field_value(rec, "tabt"), int) or_return
	list := q.expect_list(q.field_value(rec, "tks")) or_return
	o.tks = q.alloc_slice(Tk, len(list), a) or_return
	for item, i in list {
		t := q.expect_record(item) or_return
		q.require_exact_fields(t, []string{"leases", "st"}) or_return
		o.tks[i].leases = q.expect_int(q.field_value(t, "leases"), int) or_return
		o.tks[i].st = q.expect_int(q.field_value(t, "st"), int) or_return
	}
	return o, nil
}

decode_action :: proc(row: q.Record, a: runtime.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.a = q.expect_int(q.field_value(row, "in_a"), int) or_return
	r.b = q.expect_int(q.field_value(row, "in_b"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: runtime.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.out = q.expect_int(q.field_value(row, "out"), int) or_return
	r.s = decode_obs(q.field_value(row, "s"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state (stable address: the reader and the registry keep self pointers)

Live :: struct {
	t:    ^rd.Ticket,
	done: bool, // the GPU completion was signalled
}

State :: struct {
	fix:    Fix,
	warmed: bool, // completion barrier for the current page demand
	cache:  pc.Page_Bitmap_Cache,
	reg:    rd.Registry,
	reader: rd.Reader,
	token0: rd.Token, // the original subscription token, kept for delayed deliveries
	tks:    [dynamic]Live,
	op:     string,
	out:    int,
	cache_up, reg_up, reader_up: bool,
}

PARAMS :: rd.Frame_Params {
	logical = {1000, 10000},
	pixels  = {1000, 10000},
	clip    = {0, 0, 1000, 10000},
}

MOVES := [4][2]f32{{600, 200}, {700, 150}, {550, 300}, {650, 250}}
DOWN := [2]f32{500, 100}

settle :: proc(s: ^State) -> bool {
	start := time.tick_now()
	for {
		if _, res := pc.cache_poll(&s.cache); res != .None {
			return false
		}
		if pc.job_count(pc.cache_core(&s.cache)) == 0 {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > 20 {
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	fix_init(&s.fix)
	if pc.cache_init(&s.cache, pc.Cache_Config{max_entries = 256, max_bytes = 512 * 1024 * 1024}, nil, context.allocator) != .None {
		return false
	}
	s.cache_up = true
	if rd.registry_init(&s.reg, &s.cache, {}, context.allocator) != .None {
		return false
	}
	s.reg_up = true
	src := page.Page_Source {
		state = &s.fix,
		table = &fix_table,
	}
	if rd.reader_init(&s.reader, &s.cache, &s.reg, src, context.allocator) != .None {
		return false
	}
	s.reader_up = true
	s.token0 = s.reader.token
	if rd.reader_set_bounds(&s.reader, true, rd.Rect{0, 0, 1000, 10000}) != .None {
		return false
	}
	// A fresh reader is dirty and the model's INIT says so: the flag is not taken here.
	s.op = "init"
	return true
}

b2i :: proc(b: bool) -> int {
	return 1 if b else 0
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.reader_up {
		return false
	}
	r := &s.reader
	s.out = 0
	switch a.op {
	case "observe":
		if a.a != 0 || a.b != 0 {return false}
	case "set_layout":
		if a.a < 0 || a.a > 1 || rd.reader_set_layout(r, rd.Layout(a.a)) != .None {
			return false
		}
	case "set_tool":
		if a.a < 0 || a.a > 2 || rd.reader_set_tool(r, rd.Tool(a.a)) != .None {
			return false
		}
	case "set_range":
		if a.a < 0 || a.b < 0 || rd.reader_set_range(r, u32(a.a), u32(a.b)) != .None {
			return false
		}
	case "go_to":
		if a.a < 0 {
			return false
		}
		s.out = b2i(rd.reader_go_to_page(r, u32(a.a)))
	case "key":
		key := "pagedown" if a.a == 1 else "pageup"
		res := rd.reader_key(r, key, a.b == 1)
		if res.err != .None || !res.propagate {
			return false
		}
		if res.event.kind != .None {
			if res.event.kind != .Page_Changed || !res.navigated {
				return false
			}
		}
		s.out = b2i(res.navigated)
	case "set_visible":
		if rd.reader_set_visible(r, a.a == 1) != .None {
			return false
		}
	case "mouse_down":
		res := rd.reader_mouse_down(r, DOWN)
		if res.err != .None || !res.focus {
			return false
		}
	case "mouse_move":
		res := rd.reader_mouse_move(r, MOVES[a.a % 4])
		if res.err != .None || !res.consumed {
			return false
		}
	case "mouse_same":
		// Back to the press position: the same normalized point, a degenerate polygon.
		res := rd.reader_mouse_move(r, DOWN)
		if res.err != .None || !res.consumed {
			return false
		}
	case "mouse_up":
		res := rd.reader_mouse_up(r)
		if res.err != .None || res.invalidate != res.consumed {
			return false
		}
		// 1: one SelectionExtracted event; 2: consumed degenerate polygon without an event.
		if res.event.kind == .Selection_Extracted {
			s.out = 1
		} else if res.event.kind != .None {
			return false
		} else if res.consumed {
			s.out = 2
		}
		rd.event_destroy(&res.event)
	case "set_bounds":
		has := true
		h: f32
		switch a.a {
		case 0:
			has = false
		case 1:
			h = 0
		case 2:
			h = 10000
		case 3:
			h = 1000
		case 4:
			h = 200
		case:
			return false
		}
		if rd.reader_set_bounds(r, has, rd.Rect{0, 0, 1000, h}) != .None {
			return false
		}
	case "set_zoom":
		if a.a < 0 || rd.reader_set_zoom(r, u32(a.a)) != .None {
			return false
		}
	case "wheel":
		unit := rd.Scroll_Unit.Lines if a.b == 1 else rd.Scroll_Unit.Pixels
		res := rd.reader_scroll(r, f32(a.a), unit)
		if res.err != .None || res.invalidate != res.consumed {
			return false
		}
		// 0: not consumed; 1: consumed; 2: consumed with PageChanged naming the new current page.
		if res.consumed {
			s.out = 1
		}
		if res.event.kind == .Page_Changed {
			if !res.consumed || res.event.pageno != rd.reader_snapshot(r).cur {
				return false
			}
			s.out = 2
		} else if res.event.kind != .None {
			return false
		}
		rd.event_destroy(&res.event)
	case "deliver":
		rd.registry_deliver(&s.reg, s.token0)
	case "take_dirty":
		s.out = b2i(rd.reader_take_dirty(r))
	case "warm":
		tk, err := rd.reader_prepare(r, nil, PARAMS, context.allocator)
		if err != .None {
			return false
		}
		rd.ticket_abort(tk)
		if !settle(s) {
			return false
		}
	case "prepare":
		tk, err := rd.reader_prepare(r, nil, PARAMS, context.allocator)
		if r.released {
			if err != .Released || tk != nil {
				return false
			}
		} else {
			if err != .None || tk == nil {
				return false
			}
			append(&s.tks, Live{t = tk})
		}
	case "abort":
		if a.a < 0 || a.a >= len(s.tks) || !rd.ticket_abort(s.tks[a.a].t) {
			return false
		}
		ordered_remove(&s.tks, a.a)
	case "submit":
		if a.a < 0 || a.a >= len(s.tks) || rd.ticket_submit(s.tks[a.a].t, nil) != .None {
			return false
		}
	case "complete":
		if a.a < 0 || a.a >= len(s.tks) {
			return false
		}
		rd.ticket_complete_manual(s.tks[a.a].t, a.b == 1)
		s.tks[a.a].done = true
	case "retire":
		s.out = rd.registry_retire_done(&s.reg)
		i := len(s.tks)
		for i > 0 {
			i -= 1
			if s.tks[i].done {
				ordered_remove(&s.tks, i)
			}
		}
	case "unsubscribe":
		s.out = b2i(rd.reader_unsubscribe(r))
	case "release":
		s.out = b2i(rd.reader_release(r))
	case:
		return false // unknown input, including a second "init"
	}
	// Only a successful barrier certifies the current demand. Navigation
	// failures preserve it, and new geometry requires another barrier.
	switch a.op {
	case "warm":
		s.warmed = true
	case "release", "set_visible", "set_range", "set_layout", "set_zoom", "set_bounds":
		s.warmed = false
	case "go_to", "key", "wheel":
		if s.out >= 1 {s.warmed = false}
	}
	s.op = a.op
	return true
}

// ---------------------------------------------------------------------------
// Comparison

check_demand :: proc(e: Expected, snap: rd.Snapshot, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "demand_keys", 2 * (e.s.dh - e.s.dl), len(snap.demand))
	inside := true
	for k in snap.demand {
		if int(k.page) < e.s.dl || int(k.page) >= e.s.dh {
			inside = false
		}
	}
	ok = q.check_field(diffs, "demand_window", true, inside) && ok
	for p in e.s.dl ..< e.s.dh {
		thumb, full := false, false
		for k in snap.demand {
			if int(k.page) == p {
				thumb = thumb || k.lod == .Thumbnail
				full = full || k.lod == .Page
			}
		}
		ok = q.check_field(diffs, fmt.tprintf("demand[%d].thumbnail", p), true, thumb) && ok
		ok = q.check_field(diffs, fmt.tprintf("demand[%d].page", p), true, full) && ok
	}
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	snap := rd.reader_snapshot(&s.reader)
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "out", e.out, s.out) && ok
	ok = q.check_field(diffs, "released", e.s.released, snap.released) && ok
	ok = q.check_field(diffs, "subscribed", e.s.subscribed, snap.subscribed) && ok
	ok = q.check_field(diffs, "consumer", e.s.consumer, snap.has_consumer) && ok
	ok = q.check_field(diffs, "drag", e.s.drag, snap.drag_active) && ok
	ok = q.check_field(diffs, "warm", e.s.warm, s.warmed) && ok
	if s.warmed {
		core := pc.cache_core(&s.cache)
		for key in snap.demand {
			ok = q.check_field(diffs, "resident", true, pc.inspect(core,key).lookup == .Ready) && ok
		}
	}
	if !snap.released {
		ok = q.check_field(diffs, "layout", e.s.layout, int(snap.layout)) && ok
		ok = q.check_field(diffs, "tool", e.s.tool, int(snap.tool)) && ok
		ok = q.check_field(diffs, "lo", e.s.lo, int(snap.lo)) && ok
		ok = q.check_field(diffs, "hi", e.s.hi, int(snap.hi)) && ok
		ok = q.check_field(diffs, "vis", e.s.vis, snap.visible) && ok
		ok = q.check_field(diffs, "dirty", e.s.dirty, snap.dirty) && ok
		ok = q.check_field(diffs, "notif", e.s.notif, snap.notifications) && ok
		// The current page is compared unconditionally: an empty range keeps lo as its sentinel.
		ok = q.check_field(diffs, "cur", e.s.cur, int(snap.cur)) && ok
		ok = q.check_field(diffs, "zoom", e.s.z, int(snap.zoom)) && ok
		ok = q.check_field(diffs, "scroll", e.s.sc, int(snap.scroll_y)) && ok
		ok = q.check_field(diffs, "scroll_exact", true, f32(int(snap.scroll_y)) == snap.scroll_y) && ok
		ok = q.check_field(diffs, "has_bounds", e.s.hb, snap.has_bounds) && ok
		ok = q.check_field(diffs, "bounds_height", e.s.bh, int(snap.bounds.height)) && ok
		if e.s.drag {
			ok = q.check_field(diffs, "dpage", e.s.dpage, int(snap.drag_page)) && ok
			if e.s.tool == 2 {
				ok = q.check_field(diffs, "samples", 2 + e.s.moved + e.s.same, len(snap.drag_points)) && ok
			} else if e.s.tool == 1 {
				ok = q.check_field(diffs, "samples", 2, len(snap.drag_points)) && ok
			}
		}
	}
	// The published demand: two keys (thumbnail and page) per page of the window, none outside.
	ok = check_demand(e, snap, diffs) && ok
	reg := &s.reg
	ok = q.check_field(diffs, "stale", e.s.stale, reg.stale_deliveries) && ok
	ok = q.check_field(diffs, "crel", e.s.crel, reg.consumer_releases) && ok
	ok = q.check_field(diffs, "tprep", e.s.tprep, reg.tickets_prepared) && ok
	ok = q.check_field(diffs, "tsub", e.s.tsub, reg.tickets_submitted) && ok
	ok = q.check_field(diffs, "tret", e.s.tret, reg.tickets_retired) && ok
	ok = q.check_field(diffs, "tabt", e.s.tabt, reg.tickets_aborted) && ok
	ok = q.check_field(diffs, "live_tickets", len(e.s.tks), reg.live_tickets) && ok
	ok = q.check_field(diffs, "tickets", len(e.s.tks), len(s.tks)) && ok
	total := 0
	for t in e.s.tks {
		total += t.leases
	}
	ok = q.check_field(diffs, "live_leases", total, reg.live_leases) && ok
	n := min(len(e.s.tks), len(s.tks))
	for i in 0 ..< n {
		st := 0
		if rd.ticket_state(s.tks[i].t) == .Submitted {
			st = 2 if s.tks[i].done else 1
		}
		ok = q.check_field(diffs, fmt.tprintf("ticket[%d].leases", i), e.s.tks[i].leases, rd.ticket_leases(s.tks[i].t)) && ok
		ok = q.check_field(diffs, fmt.tprintf("ticket[%d].st", i), e.s.tks[i].st, st) && ok
	}
	subs, inflight, live := rd.registry_pending(reg)
	ok = q.check_field(diffs, "subs", b2i(e.s.subscribed), subs) && ok
	submitted := 0
	for t in e.s.tks {
		if t.st != 0 {
			submitted += 1
		}
	}
	ok = q.check_field(diffs, "inflight", submitted, inflight) && ok
	ok = q.check_field(diffs, "pending_live", len(e.s.tks), live) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	for &l in s.tks {
		if rd.ticket_state(l.t) == .Prepared {
			rd.ticket_abort(l.t)
		} else {
			rd.ticket_complete_manual(l.t, true)
		}
	}
	rd.registry_retire_done(&s.reg)
	delete(s.tks)
	if s.reader_up {
		rd.reader_release(&s.reader)
	}
	if s.reg_up {
		rd.registry_destroy(&s.reg)
	}
	if s.cache_up {
		pc.cache_shutdown(&s.cache)
	}
	s^ = {}
}

// ---------------------------------------------------------------------------
// Negative control and mutation checks

// A hand-written expected state for a fresh reader. The comparison must accept it and reject
// each tampered copy, including one for an event output and one for a release observable.
negative_control :: proc() -> bool {
	s: State
	if !apply_init(&s, Action{op = "init"}) {
		cleanup(&s)
		return false
	}
	defer cleanup(&s)
	good := Expected {
		op = "init",
		s = Obs {
			subscribed = true,
			consumer = true,
			hi = 3,
				dirty = true, // a fresh reader is dirty; nothing hides it
				z = 100,
				hb = true,
				bh = 10000,
			vis = true,
		},
	}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	if !compare(&s, good, &diffs) || len(diffs) != 0 {
		return false
	}
	tampered := [?]Expected{good, good, good, good, good, good, good, good, good, good, good, good, good}
	tampered[0].out = 1 // an event that was not emitted
	tampered[1].s.crel = 1 // a consumer release that did not happen
	tampered[2].s.subscribed = false // a missing subscription
	tampered[3].s.dirty = false // the initial dirty flag
	tampered[4].s.stale = 1
	tampered[5].s.tprep = 1
	tampered[6].s.released = true
		tampered[7].s.z = 200 // zoom
		tampered[8].s.sc = 1 // scroll
		tampered[9].s.hb = false // bounds presence
		tampered[10].s.bh = 200 // bounds height
		tampered[11].s.dh = 1 // a demand window that was never published
		tampered[12].s.cur = 1 // the current page
	for t in tampered {
		clear(&diffs)
		if compare(&s, t, &diffs) || len(diffs) == 0 {
			return false
		}
	}
	return true
}

main :: proc() {
	if !negative_control() {
		fmt.eprintln("pdf_reader replay: negative control failed to detect a tampered expected field")
		os.exit(2)
	}
	driver := q.Driver(State, Expected, Action) {
		name            = "pdf_reader",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
