package main

// Real Odin replay of odin/rich/rich.qnt ITF traces.
//
// Each step decodes only the action (op and the `inp` record) and drives the
// production package on exactly those inputs: the catalogs below (media,
// metrics, layouts, colors, insertion bytes, reasons) mirror the tables at the
// top of rich.qnt. Nothing expected is ever loaded into the implementation.
//
//   * insert/edit/tail use a real document.Document paired with the store;
//   * append builds a Text_Buffer from the actual document text, calls
//     append_element, then refreshes the document from the actual buffer bytes;
//   * playback operations go through playback_mut and the transition procs.
//
// Checks per step: op and inputs; every result field (ok, returned ID, toggle,
// slot, presence, controls, computed time); and the whole store: text bytes,
// line starts through document_line_range (recomputed independently from the
// expected text), ordered spans/blocks/elements with every field, prefix, next
// ID, playback membership for every ID in 0..=100, both reasons and resume,
// controls_enabled and position_ms for every present playback. The model's
// `pre` witness is compared with the actual previous snapshot.
//
// Ownership: values decoded for a step live in the driver's per-step arena.
// The State owns the real store and document (context.allocator, tracked by
// run_cli) and a snapshot of the previous actual state; all are released in
// cleanup on every exit. Sampled coverage only: not a proof and not Rust parity.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import rich ".."
import document "../../document"
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Catalogs (mirror rich.qnt)

INS := [7]string{"", "a", "é", "￼", "\n", "日", "ab"}
MET_W := [4]int{10, -5, 5000, 320}
MET_H := [4]int{10, 20000, 0, 200}
MET_A := [4]int{5, 30000, -3, 200}
BL_ALIGN := [4]int{0, 1, 3, 2}
BL_IND := [4]int{0, 5000, 4000, -1}
BL_SB := [4]int{0, -1, 4000, 3000}
BL_SA := [4]int{0, 7, 4000, 0}
BL_LVL := [4]int{0, 9, 6, 0}
BL_BG := [4]int{-1, 3, 0, -1}
COLORS := [4]rich.Rgba{{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 0, 0.5}}
REASONS := [4]string{"", "x", "boom", "no video frames"}
MAX_ID_PROBE :: 100

media_of :: proc(mid: int) -> (m: rich.Media_Kind, ok: bool) {
	switch mid {
	case 0:
		return rich.Image{"a", "b"}, true
	case 1:
		return rich.Image{"", ""}, true
	case 2:
		return rich.Video{src = "v", duration_ms = 10}, true
	case 3:
		return rich.Video{src = "w", poster = rich.Opt(string){true, ""}, duration_ms = 5, playing = true, position_ms = 7}, true
	case 4:
		return rich.Canvas{7, "c"}, true
	case 5:
		return rich.Custom{"k", "p\x00"}, true
	}
	return nil, false
}

// ---------------------------------------------------------------------------
// Typed expectations (decoded from the trace)

Span_Exp :: struct {
	lo, hi: u64,
	incl:   bool,
	bold:   int,
	fsz:    int,
	col:    int,
	extra:  bool, // a lane outside the model is present (actual only)
}

Blk_Exp :: struct {
	line:  u64,
	align: int,
	ind:   int,
	sb:    int,
	sa:    int,
	lvl:   int,
	bg:    int,
}

El_Exp :: struct {
	id:      u64,
	pos:     u64,
	disp:    int,
	mid:     int,
	playing: bool,
	vpos:    u64,
	mw:      int,
	mh:      int,
	ma:      int,
}

PB_Exp :: struct {
	st:   int,
	rs:   int,
	ps:   u64,
	rate: u32,
	last: u64,
	ex:   bool,
	dur:  u64,
	rst:  int,
	rrs:  int,
}

PB_Entry_Exp :: struct {
	id: u64,
	pb: PB_Exp,
}

St_Exp :: struct {
	text:   []u8,
	spans:  []Span_Exp,
	blocks: []Blk_Exp,
	els:    []El_Exp,
	next:   u64,
	prefix: u64,
	pbs:    []PB_Entry_Exp,
}

In_Exp :: struct {
	f, t:     uint,
	ins:      int,
	disp:     int,
	mid:      int,
	mt:       int,
	incl:     bool,
	bold:     int,
	fsz:      int,
	col:      int,
	line:     u64,
	bl:       int,
	tid:      u64,
	d:        u64,
	r:        u32,
	x:        u64,
	has:      bool,
	rs:       int,
	tail:     int,
}

Res_Exp :: struct {
	ok:    bool,
	id:    u64,
	tog:   bool,
	slot:  u64,
	found: bool,
	ctl:   bool,
	pms:   u64,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:  string,
	inp: In_Exp,
	res: Res_Exp,
	st:  St_Exp,
	pre: St_Exp,
}

VARS := []string{"op", "inp", "res", "st", "pre"}
SPAN_FIELDS := []string{"lo", "hi", "incl", "bold", "fsz", "col"}
BLK_FIELDS := []string{"line", "align", "ind", "sb", "sa", "lvl", "bg"}
EL_FIELDS := []string{"id", "pos", "disp", "mid", "playing", "vpos", "mw", "mh", "ma"}
PB_FIELDS := []string{"st", "rs", "ps", "rate", "last", "ex", "dur", "rst", "rrs"}
ST_FIELDS := []string{"text", "spans", "blocks", "els", "next", "prefix", "pbs"}
IN_FIELDS := []string{"f", "t", "ins", "disp", "mid", "mt", "incl", "bold", "fsz", "col", "line", "bl", "tid", "d", "r", "x", "has", "rs", "tail"}
RES_FIELDS := []string{"ok", "id", "tog", "slot", "found", "ctl", "pms"}

// ---------------------------------------------------------------------------
// Typed decoding (reviewed adapters; unknown fields, bad types and narrowing
// errors fail closed)

decode_bytes :: proc(v: q.Value, a: mem.Allocator) -> (out: []u8, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(u8, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, u8) or_return
	}
	return out, nil
}

decode_span :: proc(v: q.Value) -> (r: Span_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SPAN_FIELDS) or_return
	r.lo = q.expect_int(q.field_value(rec, "lo"), u64) or_return
	r.hi = q.expect_int(q.field_value(rec, "hi"), u64) or_return
	r.incl = q.expect_bool(q.field_value(rec, "incl")) or_return
	r.bold = q.expect_int(q.field_value(rec, "bold"), int) or_return
	r.fsz = q.expect_int(q.field_value(rec, "fsz"), int) or_return
	r.col = q.expect_int(q.field_value(rec, "col"), int) or_return
	return r, nil
}

decode_blk :: proc(v: q.Value) -> (r: Blk_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, BLK_FIELDS) or_return
	r.line = q.expect_int(q.field_value(rec, "line"), u64) or_return
	r.align = q.expect_int(q.field_value(rec, "align"), int) or_return
	r.ind = q.expect_int(q.field_value(rec, "ind"), int) or_return
	r.sb = q.expect_int(q.field_value(rec, "sb"), int) or_return
	r.sa = q.expect_int(q.field_value(rec, "sa"), int) or_return
	r.lvl = q.expect_int(q.field_value(rec, "lvl"), int) or_return
	r.bg = q.expect_int(q.field_value(rec, "bg"), int) or_return
	return r, nil
}

decode_el :: proc(v: q.Value) -> (r: El_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, EL_FIELDS) or_return
	r.id = q.expect_int(q.field_value(rec, "id"), u64) or_return
	r.pos = q.expect_int(q.field_value(rec, "pos"), u64) or_return
	r.disp = q.expect_int(q.field_value(rec, "disp"), int) or_return
	r.mid = q.expect_int(q.field_value(rec, "mid"), int) or_return
	r.playing = q.expect_bool(q.field_value(rec, "playing")) or_return
	r.vpos = q.expect_int(q.field_value(rec, "vpos"), u64) or_return
	r.mw = q.expect_int(q.field_value(rec, "mw"), int) or_return
	r.mh = q.expect_int(q.field_value(rec, "mh"), int) or_return
	r.ma = q.expect_int(q.field_value(rec, "ma"), int) or_return
	return r, nil
}

decode_pb :: proc(v: q.Value) -> (r: PB_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, PB_FIELDS) or_return
	r.st = q.expect_int(q.field_value(rec, "st"), int) or_return
	r.rs = q.expect_int(q.field_value(rec, "rs"), int) or_return
	r.ps = q.expect_int(q.field_value(rec, "ps"), u64) or_return
	r.rate = q.expect_int(q.field_value(rec, "rate"), u32) or_return
	r.last = q.expect_int(q.field_value(rec, "last"), u64) or_return
	r.ex = q.expect_bool(q.field_value(rec, "ex")) or_return
	r.dur = q.expect_int(q.field_value(rec, "dur"), u64) or_return
	r.rst = q.expect_int(q.field_value(rec, "rst"), int) or_return
	r.rrs = q.expect_int(q.field_value(rec, "rrs"), int) or_return
	return r, nil
}

decode_st :: proc(v: q.Value, a: mem.Allocator) -> (r: St_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	r.text = decode_bytes(q.field_value(rec, "text"), a) or_return
	spans := q.expect_list(q.field_value(rec, "spans")) or_return
	r.spans = q.alloc_slice(Span_Exp, len(spans), a) or_return
	for item, i in spans {
		r.spans[i] = decode_span(item) or_return
	}
	blocks := q.expect_list(q.field_value(rec, "blocks")) or_return
	r.blocks = q.alloc_slice(Blk_Exp, len(blocks), a) or_return
	for item, i in blocks {
		r.blocks[i] = decode_blk(item) or_return
	}
	els := q.expect_list(q.field_value(rec, "els")) or_return
	r.els = q.alloc_slice(El_Exp, len(els), a) or_return
	for item, i in els {
		r.els[i] = decode_el(item) or_return
	}
	r.next = q.expect_int(q.field_value(rec, "next"), u64) or_return
	r.prefix = q.expect_int(q.field_value(rec, "prefix"), u64) or_return
	pbs := q.expect_map(q.field_value(rec, "pbs")) or_return
	r.pbs = q.alloc_slice(PB_Entry_Exp, len(pbs), a) or_return
	for entry, i in pbs {
		r.pbs[i].id = q.expect_int(entry.key, u64) or_return
		r.pbs[i].pb = decode_pb(entry.value) or_return
	}
	slice.sort_by(r.pbs, proc(x, y: PB_Entry_Exp) -> bool {return x.id < y.id})
	return r, nil
}

decode_in :: proc(v: q.Value) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.f = q.expect_int(q.field_value(rec, "f"), uint) or_return
	r.t = q.expect_int(q.field_value(rec, "t"), uint) or_return
	r.ins = q.expect_int(q.field_value(rec, "ins"), int) or_return
	r.disp = q.expect_int(q.field_value(rec, "disp"), int) or_return
	r.mid = q.expect_int(q.field_value(rec, "mid"), int) or_return
	r.mt = q.expect_int(q.field_value(rec, "mt"), int) or_return
	r.incl = q.expect_bool(q.field_value(rec, "incl")) or_return
	r.bold = q.expect_int(q.field_value(rec, "bold"), int) or_return
	r.fsz = q.expect_int(q.field_value(rec, "fsz"), int) or_return
	r.col = q.expect_int(q.field_value(rec, "col"), int) or_return
	r.line = q.expect_int(q.field_value(rec, "line"), u64) or_return
	r.bl = q.expect_int(q.field_value(rec, "bl"), int) or_return
	r.tid = q.expect_int(q.field_value(rec, "tid"), u64) or_return
	r.d = q.expect_int(q.field_value(rec, "d"), u64) or_return
	r.r = q.expect_int(q.field_value(rec, "r"), u32) or_return
	r.x = q.expect_int(q.field_value(rec, "x"), u64) or_return
	r.has = q.expect_bool(q.field_value(rec, "has")) or_return
	r.rs = q.expect_int(q.field_value(rec, "rs"), int) or_return
	r.tail = q.expect_int(q.field_value(rec, "tail"), int) or_return
	return r, nil
}

decode_res :: proc(v: q.Value) -> (r: Res_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, RES_FIELDS) or_return
	r.ok = q.expect_bool(q.field_value(rec, "ok")) or_return
	r.id = q.expect_int(q.field_value(rec, "id"), u64) or_return
	r.tog = q.expect_bool(q.field_value(rec, "tog")) or_return
	r.slot = q.expect_int(q.field_value(rec, "slot"), u64) or_return
	r.found = q.expect_bool(q.field_value(rec, "found")) or_return
	r.ctl = q.expect_bool(q.field_value(rec, "ctl")) or_return
	r.pms = q.expect_int(q.field_value(rec, "pms"), u64) or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	r.res = decode_res(q.field_value(row, "res")) or_return
	r.st = decode_st(q.field_value(row, "st"), a) or_return
	r.pre = decode_st(q.field_value(row, "pre"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Replay state: the real owners and a snapshot of the previous actual store.

State :: struct {
	s:    rich.Rich_Store,
	d:    document.Document,
	live: bool,
	op:   string, // borrowed from the step arena; valid only inside the step
	inp:  In_Exp,
	res:  Res_Exp,
	prev: St_Exp, // owned (context.allocator)
}

release_snapshot :: proc(r: ^St_Exp) {
	delete(r.text)
	delete(r.spans)
	delete(r.blocks)
	delete(r.els)
	delete(r.pbs)
	r^ = {}
}

destroy_owners :: proc(st: ^State) {
	if st.live {
		rich.store_destroy(&st.s)
		document.document_destroy(&st.d)
		st.live = false
	}
}

release_owners :: proc(st: ^State) {
	destroy_owners(st)
}

teardown :: proc(st: ^State) {
	release_owners(st)
	release_snapshot(&st.prev)
}

// Fresh empty owners (store_init: next ID 1) and an empty document. The
// previous-state snapshot is left alone: reset must keep the pre-reset store
// for the model's `pre` witness.
fresh :: proc(st: ^State) -> bool {
	destroy_owners(st)
	rich.store_init(&st.s)
	if document.document_init(&st.d, "") != .None {
		rich.store_destroy(&st.s)
		return false
	}
	st.live = true
	return true
}

to_int_exact :: proc(v: f32) -> int {
	i := int(v)
	if f32(i) != v {
		return -2
	}
	return i
}

color_index :: proc(o: rich.Opt(rich.Rgba)) -> int {
	if !o.present {
		return -1
	}
	for c, i in COLORS {
		if c == o.value {
			return i
		}
	}
	return -2
}

opt_bool_int :: proc(o: rich.Opt(bool)) -> int {
	if !o.present {
		return -1
	}
	return 1 if o.value else 0
}

media_same :: proc(want, got: rich.Media_Kind) -> bool {
	switch w in want {
	case nil:
		return got == nil
	case rich.Image:
		g, ok := got.(rich.Image)
		return ok && g == w
	case rich.Video:
		g, ok := got.(rich.Video)
		return ok && g.src == w.src && g.poster == w.poster && g.duration_ms == w.duration_ms
	case rich.Canvas:
		g, ok := got.(rich.Canvas)
		return ok && g == w
	case rich.Custom:
		g, ok := got.(rich.Custom)
		return ok && g == w
	}
	return false
}

media_index :: proc(m: rich.Media_Kind) -> int {
	for mid in 0 ..< 6 {
		want, _ := media_of(mid)
		if media_same(want, m) {
			return mid
		}
	}
	return -1
}

reason_index :: proc(present: bool, reason: string) -> int {
	if !present {
		return -1 if reason == "" else -2
	}
	for r, i in REASONS {
		if r == reason {
			return i
		}
	}
	return -2
}

// Reads the production store and document into plain values.
snapshot :: proc(st: ^State, a: mem.Allocator) -> (r: St_Exp) {
	text := document.document_text(&st.d)
	r.text = make([]u8, len(text), a)
	copy(r.text, transmute([]u8)text)
	sps := rich.spans(&st.s)
	r.spans = make([]Span_Exp, len(sps), a)
	for x, i in sps {
		r.spans[i] = Span_Exp {
			lo    = u64(x.from),
			hi    = u64(x.to),
			incl  = x.inclusive,
			bold  = opt_bool_int(x.bold),
			fsz   = to_int_exact(x.font_size.value) if x.font_size.present else -1,
			col   = color_index(x.color),
			extra = x.italic.present || x.underline.present || x.strike.present || x.highlight.present,
		}
	}
	bls := rich.blocks(&st.s)
	r.blocks = make([]Blk_Exp, len(bls), a)
	for b, i in bls {
		r.blocks[i] = Blk_Exp {
			line  = u64(b.line),
			align = int(b.layout.align),
			ind   = to_int_exact(b.layout.indent),
			sb    = to_int_exact(b.layout.space_before),
			sa    = to_int_exact(b.layout.space_after),
			lvl   = int(b.layout.heading_level),
			bg    = color_index(b.layout.background),
		}
	}
	els := rich.elements(&st.s)
	r.els = make([]El_Exp, len(els), a)
	for e, i in els {
		x := El_Exp {
			id   = e.id,
			pos  = u64(e.pos),
			disp = int(e.display),
			mid  = media_index(e.media),
			mw   = to_int_exact(e.metrics.width),
			mh   = to_int_exact(e.metrics.height),
			ma   = to_int_exact(e.metrics.ascent),
		}
		if v, ok := e.media.(rich.Video); ok {
			x.playing = v.playing
			x.vpos = v.position_ms
		}
		r.els[i] = x
	}
	r.next = rich.next_id(&st.s)
	r.prefix = u64(rich.fixed_prefix(&st.s))
	pbs := make([dynamic]PB_Entry_Exp, 0, 4, a)
	for id in 0 ..= u64(MAX_ID_PROBE) {
		v, found := rich.playback(&st.s, id)
		if !found {
			continue
		}
		append(
			&pbs,
			PB_Entry_Exp {
				id,
				PB_Exp {
					st = int(v.state),
					rs = reason_index(v.state == .Unavailable, v.reason),
					ps = v.position_slot,
					rate = v.rate,
					last = v.last_slot,
					ex = v.last_slot_exact,
					dur = v.duration_ms,
					rst = int(v.resume_state),
					rrs = reason_index(v.resume_state == .Unavailable, v.resume_reason),
				},
			},
		)
	}
	r.pbs = pbs[:]
	return r
}

// ---------------------------------------------------------------------------
// Actions

in_range :: proc(x, lo, hi: int) -> bool {
	return x >= lo && x <= hi
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	st.op = a.op
	st.inp = a.inp
	st.res = {}
	if !fresh(st) {
		return false
	}
	// The model's pre-state at init is the empty store.
	release_snapshot(&st.prev)
	st.prev = snapshot(st, context.allocator)
	return true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.live {
		return false
	}
	release_snapshot(&st.prev)
	st.prev = snapshot(st, context.allocator)
	st.op = a.op
	st.inp = a.inp
	st.res = {}
	inp := a.inp
	switch a.op {
	case "reset":
		return fresh(st)
	case "add":
		if !in_range(inp.bold, -1, 1) || !in_range(inp.fsz, -1, 1 << 20) || !in_range(inp.col, -1, len(COLORS) - 1) {
			return false
		}
		span := rich.Rich_Span {
			from      = inp.f,
			to        = inp.t,
			inclusive = inp.incl,
		}
		if inp.bold >= 0 {
			span.bold = rich.Opt(bool){true, inp.bold == 1}
		}
		if inp.fsz >= 0 {
			span.font_size = rich.Opt(f32){true, f32(inp.fsz)}
		}
		if inp.col >= 0 {
			span.color = rich.Opt(rich.Rgba){true, COLORS[inp.col]}
		}
		added, err := rich.add_span(&st.s, span, document.document_len(&st.d))
		if err != .None {
			return false
		}
		st.res.ok = added
	case "block":
		if !in_range(inp.bl, 0, 3) {
			return false
		}
		layout := rich.Block_Layout {
			align         = rich.Block_Align(BL_ALIGN[inp.bl]),
			indent        = f32(BL_IND[inp.bl]),
			space_before  = f32(BL_SB[inp.bl]),
			space_after   = f32(BL_SA[inp.bl]),
			heading_level = u8(BL_LVL[inp.bl]),
		}
		if BL_BG[inp.bl] >= 0 {
			layout.background = rich.Opt(rich.Rgba){true, COLORS[BL_BG[inp.bl]]}
		}
		if rich.set_block(&st.s, uint(inp.line), layout) != .None {
			return false
		}
		st.res.ok = true
	case "insert", "append":
		media, mok := media_of(inp.mid)
		if !mok || !in_range(inp.mt, 0, 3) || !in_range(inp.disp, 0, 1) {
			return false
		}
		metrics := rich.clamp_metrics(f32(MET_W[inp.mt]), f32(MET_H[inp.mt]), f32(MET_A[inp.mt]))
		display := rich.Element_Display(inp.disp)
		if a.op == "insert" {
			id, err := rich.insert_element(&st.s, &st.d, inp.f, display, media, metrics)
			if err != .None {
				return false
			}
			st.res.ok = true
			st.res.id = id
			break
		}
		buf: rich.Text_Buffer
		if rich.buffer_init(&buf, document.document_text(&st.d)) != .None {
			return false
		}
		defer rich.buffer_destroy(&buf)
		id, err := rich.append_element(&st.s, &buf, display, media, metrics)
		if err != .None {
			return false
		}
		refreshed: document.Document
		if document.document_init(&refreshed, rich.buffer_text(&buf)) != .None {
			return false
		}
		document.document_swap_contents(&st.d, &refreshed)
		document.document_destroy(&refreshed)
		st.res.ok = true
		st.res.id = id
	case "edit":
		if !in_range(inp.ins, 0, 6) {
			return false
		}
		applied, err := rich.apply_edit(&st.s, &st.d, document.Edit{inp.f, inp.t, INS[inp.ins]})
		if err != .None {
			return false
		}
		st.res.ok = applied
	case "tail":
		if !in_range(inp.tail, 0, 6) {
			return false
		}
		n := document.document_len(&st.d)
		applied, err := document.document_apply_edit(&st.d, document.Edit{n, n, INS[inp.tail]})
		if err != .None {
			return false
		}
		st.res.ok = applied
	case "toggle":
		st.res.tog = rich.toggle_video_playback(&st.s, inp.tid)
	case "seek_video":
		rich.seek_video(&st.s, inp.tid, inp.x)
	case "pb_loaded", "pb_play", "pb_pause", "pb_seek", "pb_begin", "pb_presented", "pb_end", "pb_failed":
		p := rich.playback_mut(&st.s, inp.tid)
		if p == nil {
			break
		}
		switch a.op {
		case "pb_loaded":
			rich.loaded(p, inp.d, inp.r)
		case "pb_play":
			rich.play(p)
		case "pb_pause":
			rich.pause(p)
		case "pb_seek":
			st.res.slot = rich.seek(p, inp.x)
		case "pb_begin":
			if rich.begin_loading(p) != .None {
				return false
			}
		case "pb_presented":
			if rich.presented(p, inp.x) != .None {
				return false
			}
		case "pb_end":
			if rich.stream_ended(p, rich.Opt(u64){inp.has, inp.x if inp.has else 0}) != .None {
				return false
			}
		case "pb_failed":
			if !in_range(inp.rs, 0, 2) || rich.failed(p, REASONS[inp.rs]) != .None {
				return false
			}
		}
		st.res.found = true
		st.res.ctl = rich.controls_enabled(p)
		st.res.pms = rich.position_ms(p)
	case:
		return false // unknown operation
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

// Independent line index of the expected text: starts after each LF.
line_ranges :: proc(text: []u8, a: mem.Allocator) -> []document.Range {
	starts := make([dynamic]uint, 0, 4, a)
	append(&starts, 0)
	for b, i in text {
		if b == '\n' {
			append(&starts, uint(i + 1))
		}
	}
	out := make([]document.Range, len(starts), a)
	for s, i in starts {
		end := uint(len(text))
		if i + 1 < len(starts) {
			end = starts[i + 1] - 1
		}
		out[i] = document.Range{s, end}
	}
	return out
}

expected_pms :: proc(p: PB_Exp) -> u64 {
	if p.rate == 0 {
		return 0
	}
	return u64(min(u128(p.ps) * 1000 / u128(p.rate), u128(max(u64))))
}

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, tag: string, e, a: St_Exp) -> bool {
	ok := true
	ok = q.check_list(diffs, fmt.tprintf("%s.text", tag), e.text, a.text) && ok
	ok = q.check_list(diffs, fmt.tprintf("%s.spans", tag), e.spans, a.spans) && ok
	ok = q.check_list(diffs, fmt.tprintf("%s.blocks", tag), e.blocks, a.blocks) && ok
	ok = q.check_list(diffs, fmt.tprintf("%s.els", tag), e.els, a.els) && ok
	ok = q.check_field(diffs, fmt.tprintf("%s.next", tag), e.next, a.next) && ok
	ok = q.check_field(diffs, fmt.tprintf("%s.prefix", tag), e.prefix, a.prefix) && ok
	ok = q.check_list(diffs, fmt.tprintf("%s.pbs", tag), e.pbs, a.pbs) && ok
	return ok
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, st.op) && ok
	ok = q.check_field(diffs, "inp", e.inp, st.inp) && ok
	ok = q.check_field(diffs, "res", e.res, st.res) && ok

	cur := snapshot(st, context.temp_allocator)
	ok = compare_snap(diffs, "st", e.st, cur) && ok
	ok = compare_snap(diffs, "pre", e.pre, st.prev) && ok

	// Line starts through the document's line ranges, against an independent scan.
	want_lines := line_ranges(e.st.text, context.temp_allocator)
	got_lines := make([]document.Range, document.document_line_count(&st.d), context.temp_allocator)
	for i in 0 ..< len(got_lines) {
		got_lines[i] = document.document_line_range(&st.d, uint(i))
	}
	ok = q.check_list(diffs, "lines", want_lines, got_lines) && ok

	// Playback membership, controls and computed time for every probed ID.
	want_present := make([]bool, MAX_ID_PROBE + 1, context.temp_allocator)
	want_ctl := make([]bool, MAX_ID_PROBE + 1, context.temp_allocator)
	want_pms := make([]u64, MAX_ID_PROBE + 1, context.temp_allocator)
	got_present := make([]bool, MAX_ID_PROBE + 1, context.temp_allocator)
	got_ctl := make([]bool, MAX_ID_PROBE + 1, context.temp_allocator)
	got_pms := make([]u64, MAX_ID_PROBE + 1, context.temp_allocator)
	for entry in e.st.pbs {
		if entry.id <= MAX_ID_PROBE {
			want_present[entry.id] = true
			want_ctl[entry.id] = entry.pb.st >= 2 && entry.pb.st <= 5
			want_pms[entry.id] = expected_pms(entry.pb)
		}
	}
	for id in 0 ..= u64(MAX_ID_PROBE) {
		p := rich.playback_mut(&st.s, id)
		if p == nil {
			continue
		}
		got_present[id] = true
		got_ctl[id] = rich.controls_enabled(p)
		got_pms[id] = rich.position_ms(p)
	}
	ok = q.check_list(diffs, "pb.present", want_present, got_present) && ok
	ok = q.check_list(diffs, "pb.controls", want_ctl, got_ctl) && ok
	ok = q.check_list(diffs, "pb.position_ms", want_pms, got_pms) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	teardown(st)
	st.op = ""
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "emaki_rich",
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
