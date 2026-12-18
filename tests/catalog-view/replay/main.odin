#+test
#+build darwin
package main

// Real Odin replay of tests/catalog-view/model.qnt ITF traces against the public
// catalog_view / pdf_reader / pdf_cache APIs on a real cache worker (see
// replay-spec/design.md). Inputs come only from decoded op+args. Expected state
// is never copied into the implementation: apply_* only calls public procedures
// && records actual returns; compare reads snapshots, pc.inspect, registry
// counters && frame_status && checks them against the model record.
// Worker renders are gated per ordinal with entered/returned barriers; only a
// later worker entry || a positive registry_poll proves enqueue. No mock cache.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:sync"
import "core:time"
import cv "../../../odin/catalog_view"
import grid "../../../odin/page_catalog"
import page "../../../odin/page"
import pc "../../../odin/pdf_cache"
import q "../../../vendor/raven/quint-odin"
import rd "../../../odin/pdf_reader"
import gfx "../../../vendor/gekko/gpu"

VARS := []string{"seq", "op", "args", "result", "view", "peer", "cache", "frames", "counters", "worker"}

ArgsD :: struct {
	hsel, capsel, fsel, point, key, dy, unit, rangesel, panesel, modesel, srcsel, toksel: int,
	focused, hovered, vis, succ: bool,
}
PtD :: struct {
	x, y: int,
}
CellD :: struct {
	page: int, ok: bool, l, t, r, b: int,
}
KeyD :: struct {
	src, page, w: int,
}
TaskD :: struct {
	key: KeyD, gen, ord: int,
}
EntryD :: struct {
	key: KeyD, st, gen, ord: int,
}
SlotD :: struct {
	present: bool, id, prev, phase, signal, leases: int,
}
ViewD :: struct {
	gen: int, closed: bool, src, card: int, haspane: bool, pw, ph: int,
	clipfull: bool, rstart, rend, mode: int, visible: bool,
	scroll, maxscroll: int, hasfocus: bool, focus: int,
	hashover: bool, hover, frame: int, haslayout: bool,
	spans, spane: int, cells: []CellD, dirty, dirtymb: bool,
	notif, layouts, prepares, metareads: int, metastale: bool,
	capactive: bool, capsym, cappage, capl, capt, capr, capb, capframe, lastserial: int,
	samples: []PtD, wanted, published: []KeyD, docid, laydocid, laypw, layph, laycard: int,
}
ResD :: struct {
	err, out, reason, evkind, evgen, evsrc, evpage, evserial, hitpage, frameslot: int,
	consumed, reqfocus, invalidate, releasecap, hitok: bool,
	capsym: int, points: []PtD,
}
PeerD :: struct {
	rnotif: int, rdirty: bool, rdemand: []KeyD,
}
CacheD :: struct {
	entries: []EntryD, attempts, clock, nextord: int,
}
FramesD :: struct {
	slots: []SlotD, issuance: int,
}
CountersD :: struct {
	deliveries, stale, polls, processed, tprep, tsub, tret, tabt, liveleases, acquired, released: int,
}
WorkerD :: struct {
	phase: int, entered: TaskD, queue, returned: []TaskD, coopnext: bool,
}
Expected :: struct {
	seq: int, op: string, args: ArgsD, res: ResD, view: ViewD, peer: PeerD,
	cache: CacheD, frames: FramesD, counters: CountersD, worker: WorkerD,
}
Action :: struct {
	op: string, args: ArgsD,
}

fi :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(rec, name), int)
}
fb :: proc(rec: q.Record, name: string) -> (bool, q.Decode_Error) {
	return q.expect_bool(q.field_value(rec, name))
}
decode_args :: proc(v: q.Value, a: runtime.Allocator) -> (r: ArgsD, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, []string{"hsel", "capsel", "fsel", "point", "key", "focused", "dy", "unit", "hovered", "rangesel", "panesel", "modesel", "vis", "srcsel", "toksel", "succ"}) or_return
	r.hsel = fi(rec, "hsel") or_return
	r.capsel = fi(rec, "capsel") or_return
	r.fsel = fi(rec, "fsel") or_return
	r.point = fi(rec, "point") or_return
	r.key = fi(rec, "key") or_return
	r.focused = fb(rec, "focused") or_return
	r.dy = fi(rec, "dy") or_return
	r.unit = fi(rec, "unit") or_return
	r.hovered = fb(rec, "hovered") or_return
	r.rangesel = fi(rec, "rangesel") or_return
	r.panesel = fi(rec, "panesel") or_return
	r.modesel = fi(rec, "modesel") or_return
	r.vis = fb(rec, "vis") or_return
	r.srcsel = fi(rec, "srcsel") or_return
	r.toksel = fi(rec, "toksel") or_return
	r.succ = fb(rec, "succ") or_return
	return r, nil
}
decode_pt :: proc(v: q.Value) -> (out: PtD, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, []string{"x", "y"}) or_return
	x := fi(rec, "x") or_return
	y := fi(rec, "y") or_return
	return PtD{x, y}, nil
}
decode_pts :: proc(v: q.Value, a: runtime.Allocator) -> (out: []PtD, err: q.Decode_Error) {
	raw := q.expect_list(v) or_return
	out = q.alloc_slice(PtD, len(raw), a) or_return
	for item, i in raw {
		out[i] = decode_pt(item) or_return
	}
	return out, nil
}
decode_key :: proc(v: q.Value) -> (out: KeyD, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, []string{"src", "page", "w"}) or_return
	s := fi(rec, "src") or_return
	p := fi(rec, "page") or_return
	w := fi(rec, "w") or_return
	return KeyD{s, p, w}, nil
}
decode_keys :: proc(v: q.Value, a: runtime.Allocator) -> (out: []KeyD, err: q.Decode_Error) {
	raw := q.expect_list(v) or_return
	out = q.alloc_slice(KeyD, len(raw), a) or_return
	for item, i in raw {
		out[i] = decode_key(item) or_return
	}
	return out, nil
}
decode_task :: proc(v: q.Value) -> (out: TaskD, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, []string{"key", "gen", "ord"}) or_return
	k := decode_key(q.field_value(rec, "key")) or_return
	g := fi(rec, "gen") or_return
	o := fi(rec, "ord") or_return
	return TaskD{k, g, o}, nil
}
decode_tasks :: proc(v: q.Value, a: runtime.Allocator) -> (out: []TaskD, err: q.Decode_Error) {
	raw := q.expect_list(v) or_return
	out = q.alloc_slice(TaskD, len(raw), a) or_return
	for item, i in raw {
		out[i] = decode_task(item) or_return
	}
	return out, nil
}
decode_res :: proc(v: q.Value, a: runtime.Allocator) -> (r: ResD, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, []string{"err", "out", "consumed", "reqfocus", "invalidate", "capsym", "releasecap", "reason", "evkind", "evgen", "evsrc", "evpage", "evserial", "points", "hitok", "hitpage", "frameslot"}) or_return
	r.err = fi(rec, "err") or_return
	r.out = fi(rec, "out") or_return
	r.consumed = fb(rec, "consumed") or_return
	r.reqfocus = fb(rec, "reqfocus") or_return
	r.invalidate = fb(rec, "invalidate") or_return
	r.capsym = fi(rec, "capsym") or_return
	r.releasecap = fb(rec, "releasecap") or_return
	r.reason = fi(rec, "reason") or_return
	r.evkind = fi(rec, "evkind") or_return
	r.evgen = fi(rec, "evgen") or_return
	r.evsrc = fi(rec, "evsrc") or_return
	r.evpage = fi(rec, "evpage") or_return
	r.evserial = fi(rec, "evserial") or_return
	r.points = decode_pts(q.field_value(rec, "points"), a) or_return
	r.hitok = fb(rec, "hitok") or_return
	r.hitpage = fi(rec, "hitpage") or_return
	r.frameslot = fi(rec, "frameslot") or_return
	return r, nil
}
decode_view :: proc(v: q.Value, a: runtime.Allocator) -> (r: ViewD, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	fields := []string{"gen", "closed", "src", "card", "haspane", "pw", "ph", "clipfull", "rstart", "rend", "mode", "visible", "scroll", "maxscroll", "hasfocus", "focus", "hashover", "hover", "frame", "haslayout", "spans", "spane", "cells", "dirty", "dirtymb", "notif", "layouts", "prepares", "metareads", "metastale", "capactive", "capsym", "cappage", "capl", "capt", "capr", "capb", "capframe", "lastserial", "samples", "wanted", "published", "docid", "laydocid", "laypw", "layph", "laycard"}
	q.require_exact_fields(rec, fields) or_return
	r.gen = fi(rec, "gen") or_return
	r.closed = fb(rec, "closed") or_return
	r.src = fi(rec, "src") or_return
	r.card = fi(rec, "card") or_return
	r.haspane = fb(rec, "haspane") or_return
	r.pw = fi(rec, "pw") or_return
	r.ph = fi(rec, "ph") or_return
	r.clipfull = fb(rec, "clipfull") or_return
	r.rstart = fi(rec, "rstart") or_return
	r.rend = fi(rec, "rend") or_return
	r.mode = fi(rec, "mode") or_return
	r.visible = fb(rec, "visible") or_return
	r.scroll = fi(rec, "scroll") or_return
	r.maxscroll = fi(rec, "maxscroll") or_return
	r.hasfocus = fb(rec, "hasfocus") or_return
	r.focus = fi(rec, "focus") or_return
	r.hashover = fb(rec, "hashover") or_return
	r.hover = fi(rec, "hover") or_return
	r.frame = fi(rec, "frame") or_return
	r.haslayout = fb(rec, "haslayout") or_return
	r.spans = fi(rec, "spans") or_return
	r.spane = fi(rec, "spane") or_return
	rawcells := q.expect_list(q.field_value(rec, "cells")) or_return
	r.cells = q.alloc_slice(CellD, len(rawcells), a) or_return
	for item, i in rawcells {
		cr := q.expect_record(item) or_return
		q.require_exact_fields(cr, []string{"page", "ok", "l", "t", "r", "b"}) or_return
		r.cells[i].page = fi(cr, "page") or_return
		r.cells[i].ok = fb(cr, "ok") or_return
		r.cells[i].l = fi(cr, "l") or_return
		r.cells[i].t = fi(cr, "t") or_return
		r.cells[i].r = fi(cr, "r") or_return
		r.cells[i].b = fi(cr, "b") or_return
	}
	r.dirty = fb(rec, "dirty") or_return
	r.dirtymb = fb(rec, "dirtymb") or_return
	r.notif = fi(rec, "notif") or_return
	r.layouts = fi(rec, "layouts") or_return
	r.prepares = fi(rec, "prepares") or_return
	r.metareads = fi(rec, "metareads") or_return
	r.metastale = fb(rec, "metastale") or_return
	r.capactive = fb(rec, "capactive") or_return
	r.capsym = fi(rec, "capsym") or_return
	r.cappage = fi(rec, "cappage") or_return
	r.capl = fi(rec, "capl") or_return
	r.capt = fi(rec, "capt") or_return
	r.capr = fi(rec, "capr") or_return
	r.capb = fi(rec, "capb") or_return
	r.capframe = fi(rec, "capframe") or_return
	r.lastserial = fi(rec, "lastserial") or_return
	r.samples = decode_pts(q.field_value(rec, "samples"), a) or_return
	r.wanted = decode_keys(q.field_value(rec, "wanted"), a) or_return
	r.published = decode_keys(q.field_value(rec, "published"), a) or_return
	r.docid = fi(rec, "docid") or_return
	r.laydocid = fi(rec, "laydocid") or_return
	r.laypw = fi(rec, "laypw") or_return
	r.layph = fi(rec, "layph") or_return
	r.laycard = fi(rec, "laycard") or_return
	return r, nil
}
decode_expected :: proc(row: q.Record, a: runtime.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.seq = fi(row, "seq") or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.args = decode_args(q.field_value(row, "args"), a) or_return
	r.res = decode_res(q.field_value(row, "result"), a) or_return
	r.view = decode_view(q.field_value(row, "view"), a) or_return
	{
		rec := q.expect_record(q.field_value(row, "peer")) or_return
		q.require_exact_fields(rec, []string{"rnotif", "rdirty", "rdemand"}) or_return
		r.peer.rnotif = fi(rec, "rnotif") or_return
		r.peer.rdirty = fb(rec, "rdirty") or_return
		r.peer.rdemand = decode_keys(q.field_value(rec, "rdemand"), a) or_return
	}
	{
		rec := q.expect_record(q.field_value(row, "cache")) or_return
		q.require_exact_fields(rec, []string{"entries", "attempts", "clock", "nextord"}) or_return
		raw := q.expect_list(q.field_value(rec, "entries")) or_return
		r.cache.entries = q.alloc_slice(EntryD, len(raw), a) or_return
		for item, i in raw {
			er := q.expect_record(item) or_return
			q.require_exact_fields(er, []string{"key", "st", "gen", "ord"}) or_return
			r.cache.entries[i].key = decode_key(q.field_value(er, "key")) or_return
			r.cache.entries[i].st = fi(er, "st") or_return
			r.cache.entries[i].gen = fi(er, "gen") or_return
			r.cache.entries[i].ord = fi(er, "ord") or_return
		}
		r.cache.attempts = fi(rec, "attempts") or_return
		r.cache.clock = fi(rec, "clock") or_return
		r.cache.nextord = fi(rec, "nextord") or_return
	}
	{
		rec := q.expect_record(q.field_value(row, "frames")) or_return
		q.require_exact_fields(rec, []string{"slots", "issuance"}) or_return
		raw := q.expect_list(q.field_value(rec, "slots")) or_return
		if len(raw) != 2 {
			return {}, q.Decode_Fault{.Type_Mismatch, "slots arity", 0}
		}
		r.frames.slots = q.alloc_slice(SlotD, len(raw), a) or_return
		for item, i in raw {
			sr := q.expect_record(item) or_return
			q.require_exact_fields(sr, []string{"present", "id", "prev", "phase", "signal", "leases"}) or_return
			r.frames.slots[i].present = fb(sr, "present") or_return
			r.frames.slots[i].id = fi(sr, "id") or_return
			r.frames.slots[i].prev = fi(sr, "prev") or_return
			r.frames.slots[i].phase = fi(sr, "phase") or_return
			r.frames.slots[i].signal = fi(sr, "signal") or_return
			r.frames.slots[i].leases = fi(sr, "leases") or_return
		}
		r.frames.issuance = fi(rec, "issuance") or_return
	}
	{
		rec := q.expect_record(q.field_value(row, "counters")) or_return
		q.require_exact_fields(rec, []string{"deliveries", "stale", "polls", "processed", "tprep", "tsub", "tret", "tabt", "liveleases", "acquired", "released"}) or_return
		r.counters.deliveries = fi(rec, "deliveries") or_return
		r.counters.stale = fi(rec, "stale") or_return
		r.counters.polls = fi(rec, "polls") or_return
		r.counters.processed = fi(rec, "processed") or_return
		r.counters.tprep = fi(rec, "tprep") or_return
		r.counters.tsub = fi(rec, "tsub") or_return
		r.counters.tret = fi(rec, "tret") or_return
		r.counters.tabt = fi(rec, "tabt") or_return
		r.counters.liveleases = fi(rec, "liveleases") or_return
		r.counters.acquired = fi(rec, "acquired") or_return
		r.counters.released = fi(rec, "released") or_return
	}
	{
		rec := q.expect_record(q.field_value(row, "worker")) or_return
		q.require_exact_fields(rec, []string{"phase", "entered", "queue", "returned", "coopnext"}) or_return
		r.worker.phase = fi(rec, "phase") or_return
		r.worker.entered = decode_task(q.field_value(rec, "entered")) or_return
		r.worker.queue = decode_tasks(q.field_value(rec, "queue"), a) or_return
		r.worker.returned = decode_tasks(q.field_value(rec, "returned"), a) or_return
		r.worker.coopnext = fb(rec, "coopnext") or_return
	}
	return r, nil
}
decode_action :: proc(row: q.Record, a: runtime.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.args = decode_args(q.field_value(row, "args"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Gated deterministic Page_Source (two stable identities sharing one log)

Shared :: struct {
	mu:         sync.Mutex,
	entered:    int, // atomic: render entries started
	returned:   int, // atomic: render entries finished (success || coop cancel)
	released:   int, // atomic: gates opened, FIFO by ordinal
	coop_armed: bool, // atomic
	open_all:   bool, // atomic
	drops:      int, // owner thread only (drop sink counter)
	log:        [dynamic]LogEnt,
}
LogEnt :: struct {
	ord: int, src: u64, page, w, h: u32, coop, cancelled: bool,
}
Fix :: struct {
	shared: ^Shared, id: u64,
}
fix_id :: proc(state: rawptr) -> u64 {
	return (^Fix)(state).id
}
fix_count :: proc(state: rawptr) -> u32 {
	return 12
}
fix_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	if pg >= 12 {
		return {}, false
	}
	return page.Page_Meta{width = 600, height = 800, kind = page.source_kind_pdf()}, true
}
fix_text :: proc(state: rawptr, pg: u32, a: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}
fix_regions :: proc(state: rawptr, pg: u32, a: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}
fix_render :: proc(state: rawptr, pg, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	f := (^Fix)(state)
	sh := f.shared
	intrinsics.atomic_add(&sh.entered, 1)
	ord := intrinsics.atomic_load(&sh.entered)
	coop := intrinsics.atomic_load(&sh.coop_armed)
	if coop {
		intrinsics.atomic_store(&sh.coop_armed, false)
	}
	sync.mutex_lock(&sh.mu)
	append(&sh.log, LogEnt{ord = ord, src = f.id, page = pg, w = w, h = h, coop = coop})
	ent := &sh.log[len(sh.log) - 1]
	sync.mutex_unlock(&sh.mu)
	for {
		if intrinsics.atomic_load(&sh.open_all) || intrinsics.atomic_load(&sh.released) >= ord {
			break
		}
		if coop && cancel != nil && page.cancel_token_is_cancelled(cancel^) {
			sync.mutex_lock(&sh.mu)
			ent.cancelled = true
			sync.mutex_unlock(&sh.mu)
			intrinsics.atomic_add(&sh.returned, 1)
			return {}, page.Render_Error{kind = .Cancelled}, .None
		}
		time.sleep(200 * time.Microsecond)
	}
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		intrinsics.atomic_add(&sh.returned, 1)
		return {}, {}, res
	}
	for i := 0; i + 3 < len(bm.pixels); i += 4 {
		bm.pixels[i] = u8(f.id)
		bm.pixels[i + 1] = u8(pg)
		bm.pixels[i + 2] = u8(ord)
		bm.pixels[i + 3] = 255
	}
	intrinsics.atomic_add(&sh.returned, 1)
	return bm, {}, .None
}
fix_table := page.Page_Source_Table {
	source_id = fix_id, page_count = fix_count, page_meta = fix_meta,
	text_layer = fix_text, image_regions = fix_regions, render = fix_render,
}
drop_sink :: proc(state: rawptr, ev: pc.Drop) {
	_ = ev
	(^Shared)(state).drops += 1
}

// ---------------------------------------------------------------------------
// Driver state: actuals only (expected values never land here except binds)

ActRes :: struct {
	op: string, err, out, reason, evkind, evsrc, evpage, frameslot: int,
	consumed, reqfocus, invalidate, releasecap, hitok: bool,
	capsym_raw, evgen_raw, evserial_raw, hitpage: int,
	points: []PtD,
	// identity tags: 0 = nil pointer, 1 = this fixture's owner, 2 = other
	cap_owner_tag, ev_owner_tag, capgen_raw: int,
}
State :: struct {
	shared: Shared,
	fixA, fixB: Fix,
	cache: pc.Page_Bitmap_Cache,
	reg: rd.Registry,
	reader: rd.Reader,
	owner: cv.Owner,
	handles: [dynamic]cv.Handle,
	captures_all: [dynamic]cv.Capture_Id,
	captures_gen: [dynamic]cv.Capture_Id, // issued in the current generation
	token_cat: [2]rd.Token,
	token_reader: rd.Token,
	closed: bool,
	cur_slot: [2]rd.Frame_Id,
	prev_slot: [2]rd.Frame_Id,
	act: ActRes,
	// binds: model symbolic -> actual raw, filled by compare
	gen_bind: [4]u64,
	token_bind: [4]u64,
	serial_bind: [512]u64, // (gen*100+sym) -> actual serial; gen 1..2, sym<100 -> idx gen*100+sym
	frame_bind: [64]u64, // issuance sym -> actual id
	gencache_bind: [512]u64, // dispatch sym gen -> actual generation
	probed_gen: [512]bool,
	slot_leases: [2]int,
	act_poll_before: int,
	sync_polls: int, // empty registry polls spent only on synchronization
	dispatched: int,
	prev_gen: [26]u64,
	prev_pend: [26]bool,
	cache_up, reg_up, reader_up: bool,
	act_acquired, act_released: int, // cumulative ticket lease totals (actual)
	discarded_released: int, // released renders discarded by a last-source release
	hard_failed: bool, // a compare or dispatch already failed this trace
}
srcA :: proc(s: ^State) -> page.Page_Source {
	return page.Page_Source{state = &s.fixA, table = &fix_table}
}
srcB :: proc(s: ^State) -> page.Page_Source {
	return page.Page_Source{state = &s.fixB, table = &fix_table}
}
srcById :: proc(s: ^State, id: int) -> page.Page_Source {
	return srcB(s) if id == 2 else srcA(s)
}
b2i :: proc(b: bool) -> int {
	return 1 if b else 0
}
cvErr :: proc(e: cv.Error) -> int {
	return int(e)
}
UNIVERSE_N :: 26
uni_key :: proc(i: int) -> pc.Cache_Key {
	if i < 24 {
		src := u64(1 + i / 12)
		return pc.Cache_Key{source_id = src, page = u32(i % 12), lod = .Thumbnail, width_px = 120}
	}
	return pc.Cache_Key{source_id = u64(1 + (i - 24)), page = 7, lod = .Page, width_px = 600}
}
scan_dispatches :: proc(s: ^State) {
	core := pc.cache_core(&s.cache)
	for i in 0 ..< UNIVERSE_N {
		obs := pc.inspect(core, uni_key(i))
		pend := obs.lookup == .Pending
		g := obs.generation if pend else u64(0)
		if pend && (!s.prev_pend[i] || g != s.prev_gen[i]) {
			s.dispatched += 1
		}
		s.prev_pend[i] = pend
		s.prev_gen[i] = g
	}
}
wait_counts :: proc(s: ^State, need_entered, need_returned: int) -> bool {
	start := time.tick_now()
	for {
		e := intrinsics.atomic_load(&s.shared.entered)
		r := intrinsics.atomic_load(&s.shared.returned)
		if e >= need_entered && r >= need_returned {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > 10 {
			return false
		}
		time.sleep(time.Millisecond)
	}
}
// Poll until a completion is processed (bounded, 10 s). A render that has
// returned (shared.returned) may not yet be posted to the cache completion
// queue, so a single poll can race posting. Empty polls are inert in
// production (nothing processed, no notifications) but increment reg.polls;
// count them in s.sync_polls so the counters.polls compare stays exact.
poll_until_processed :: proc(s: ^State) -> bool {
	for _ in 0 ..< 10000 {
		n, res := rd.registry_poll(&s.reg)
		if res != .None {
			return false
		}
		if n > 0 {
			return true
		}
		s.sync_polls += 1
		time.sleep(time.Millisecond)
	}
	return false
}
sync_worker :: proc(s: ^State) -> bool {
	scan_dispatches(s)
	if s.dispatched == 0 {
		return true
	}
	rel := intrinsics.atomic_load(&s.shared.released)
	target := min(s.dispatched, rel + 1)
	return wait_counts(s, target, 0)
}
release_gate :: proc(s: ^State) -> bool {
	e := intrinsics.atomic_load(&s.shared.entered)
	r := intrinsics.atomic_load(&s.shared.returned)
	rel := intrinsics.atomic_load(&s.shared.released)
	if e <= rel || e <= r {
		return false // nothing held
	}
	intrinsics.atomic_add(&s.shared.released, 1)
	return true
}
owner_tag :: proc(s: ^State, o: ^cv.Owner) -> int {
	if o == nil {
		return 0
	}
	return 1 if o == &s.owner else 2
}
// Released-but-unpolled completions that a poll can still consume. Renders
// discarded by a last-source release (cache_release_consumer drops the done
// slots of the released source without processing them) are subtracted via
// discarded_released, tracked at close/replace time below.
expected_unpolled :: proc(s: ^State) -> int {
	return intrinsics.atomic_load(&s.shared.released) - s.discarded_released - s.reg.processed_total
}
// Count released B renders returned but not yet processed: exactly the done
// slots a last-B-source release would discard. Ordinals are entry order and
// processing is oldest-first, so unprocessed returns are the logged entries
// with ordinal in (processed_total, returned] whose gate was released.
count_discardable_b :: proc(s: ^State) -> int {
	rel := intrinsics.atomic_load(&s.shared.released)
	ret := intrinsics.atomic_load(&s.shared.returned)
	n := 0
	for ord in (s.reg.processed_total + 1) ..< (ret + 1) {
		if ord >= 1 && ord <= len(s.shared.log) && ord <= rel {
			if s.shared.log[ord - 1].src == 2 {
				n += 1
			}
		}
	}
	return n
}
apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	s.shared.log = make([dynamic]LogEnt, 0, 32, context.allocator)
	s.fixA = Fix{shared = &s.shared, id = 1}
	s.fixB = Fix{shared = &s.shared, id = 2}
	if pc.cache_init(&s.cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, nil, context.allocator) != .None {
		return false
	}
	s.cache_up = true
	if rd.registry_init(&s.reg, &s.cache, rd.Drop_Sink{state = &s.shared, drop = drop_sink}, context.allocator) != .None {
		return false
	}
	s.reg_up = true
	if rd.reader_init(&s.reader, &s.cache, &s.reg, srcA(s), context.allocator) != .None {
		return false
	}
	s.reader_up = true
	s.token_reader = s.reader.token
	if rd.reader_set_layout(&s.reader, .Single) != .None ||
	   rd.reader_set_prefetch(&s.reader, false) != .None ||
	   rd.reader_set_bounds(&s.reader, true, rd.Rect{0, 0, 600, 800}) != .None ||
	   rd.reader_set_range(&s.reader, 7, 8) != .None ||
	   !rd.reader_go_to_page(&s.reader, 7) {
		return false
	}
	limits := cv.Limits{max_cells = 12, max_highlights = 4096, max_rects = 16384, max_points = 3, max_live_frames = 2}
	h, err := cv.init(&s.owner, &s.reg, srcA(s), limits, context.allocator)
	if err != .None {
		return false
	}
	append(&s.handles, h)
	s.act = ActRes{op = "init", frameslot = -1}
	if snap, serr := cv.snapshot(h); serr == .None {
		s.token_cat[0] = snap.token
	} else {
		return false
	}
	return sync_worker(s)
}
resolve_handle :: proc(s: ^State, hsel: int) -> cv.Handle {
	if hsel == 2 || len(s.handles) == 0 {
		return {}
	}
	if hsel == 1 {
		return s.handles[0]
	}
	return s.handles[len(s.handles) - 1]
}
resolve_capture :: proc(s: ^State, capsel: int) -> cv.Capture_Id {
	switch capsel {
	case 1:
		if len(s.captures_gen) == 0 {
			return {}
		}
		return s.captures_gen[len(s.captures_gen) - 1]
	case 2:
		if len(s.captures_all) == 0 {
			return {}
		}
		return s.captures_all[0]
	case 3:
		return cv.Capture_Id{owner = &s.owner, generation = 0, serial = 0}
	case:
		return {}
	}
}
resolve_frame :: proc(s: ^State, fsel: int) -> rd.Frame_Id {
	switch fsel {
	case 0:
		return s.cur_slot[0]
	case 1:
		return s.cur_slot[1]
	case 2:
		return s.prev_slot[0]
	case 3:
		return s.prev_slot[1]
	case:
		return {}
	}
}
slot_index :: proc(fsel: int) -> int {
	return 0 if (fsel == 0 || fsel == 2) else 1 if (fsel == 1 || fsel == 3) else -1
}
nanf :: proc() -> f64 {
	return transmute(f64)u64(0x7FF8000000000000)
}
point_of :: proc(sel: int) -> grid.Point {
	xys := [9]f64{-1, 0, 30, 60, 120, 124, 128, 188, 248}
	yys := [9]f64{-1, 0, 40, 80, 160, 168, 180, 200, 240}
	if sel == 81 {
		return grid.Point{nanf(), 80}
	}
	if sel == 82 {
		return grid.Point{60, nanf()}
	}
	if sel < 0 || sel > 80 {
		return grid.Point{nanf(), nanf()}
	}
	return grid.Point{xys[sel / 9], yys[sel % 9]}
}
dy_of :: proc(sel: int) -> f64 {
	switch sel {
	case 0: return 0
	case 1: return 1
	case 2: return -1
	case 3: return 40
	case 4: return -40
	case 5: return 1000
	case 6: return -1000
	case: return nanf()
	}
}
range_of :: proc(sel: int) -> grid.Page_Range {
	switch sel {
	case 1: return grid.Page_Range{7, 12}
	case 2: return grid.Page_Range{7, 8}
	case 3: return grid.Page_Range{9, 7}
	case 4: return grid.Page_Range{7, 10}
	case: return grid.Page_Range{0, 12}
	}
}
pane_of :: proc(sel: int) -> (cv.Bounds, rd.Frame_Params) {
	w, h := f64(248), f64(200)
	clipfull := true
	switch sel {
	case 1: w = 120
	case 2: h = 112
	case 3: h = 0
	case 4: clipfull = false
	case 5: w, h = 120, 112
	}
	pane := cv.Bounds{0, 0, w, h}
	clip := gfx.Rect{0, 0, 248, 200} if clipfull else gfx.Rect{0, 0, 0, 0}
	return pane, rd.Frame_Params{logical = {248, 200}, pixels = {248, 200}, clip = clip}
}

record_result :: proc(s: ^State, op: string, res: cv.Result) {
	pts: []PtD
	if len(res.event.points) > 0 {
		pts = make([]PtD, len(res.event.points), context.allocator)
		for p, i in res.event.points {
			pts[i] = PtD{int(p.x), int(p.y)}
		}
	}
	s.act = ActRes{
		op = op, frameslot = -1, err = cvErr(res.err), consumed = res.consumed, reqfocus = res.request_focus,
		invalidate = res.invalidate, releasecap = res.release_capture, reason = int(res.reason),
		capsym_raw = int(res.capture.serial), evkind = int(res.event.kind),
		evgen_raw = int(res.event.generation), evsrc = int(res.event.source_id),
		evpage = int(res.event.page), evserial_raw = int(res.event.serial), points = pts,
		cap_owner_tag = owner_tag(s, res.capture.owner), ev_owner_tag = owner_tag(s, res.event.owner),
		capgen_raw = int(res.capture.generation),
	}
	if res.capture.serial != 0 {
		append(&s.captures_all, res.capture)
		append(&s.captures_gen, res.capture)
	}
}
record_err :: proc(s: ^State, op: string, e: cv.Error) {
	s.act = ActRes{op = op, frameslot = -1, err = cvErr(e)}
}
free_slot :: proc(s: ^State, i: int) {
	s.prev_slot[i] = s.cur_slot[i]
	s.cur_slot[i] = {}
	s.slot_leases[i] = 0
}
lowest_free_slot :: proc(s: ^State) -> int {
	for i in 0 ..< 2 {
		if _, live := rd.frame_status(s.cur_slot[i]); !live {
			return i
		}
	}
	return -1
}
apply_step :: proc(s: ^State, a: Action) -> bool {
	if len(s.handles) == 0 {
		return false
	}
	h := resolve_handle(s, a.args.hsel)
	op := a.op
	if len(s.act.points) > 0 {
		delete(s.act.points)
	}
	s.act_poll_before = s.reg.processed_total
	s.act = ActRes{op = op, frameslot = -1}
	switch op {
	case "card":
		record_err(s, op, cv.set_card_size(h, 120))
	case "range":
		record_err(s, op, cv.set_range(h, range_of(a.args.rangesel)))
	case "viewport":
		pane, target := pane_of(a.args.panesel)
		record_err(s, op, cv.set_viewport(h, pane, target))
	case "mode":
		// Invalid selectors dispatch the real invalid enum so production
		// validation (Stale before Bad_Input) is what gets compared.
		m := transmute(grid.Mode)u8(255) if a.args.modesel < 0 || a.args.modesel > 1 else grid.Mode.Browse if a.args.modesel == 0 else .Select
		record_err(s, op, cv.set_mode(h, m))
	case "visible":
		record_err(s, op, cv.set_visible(h, a.args.vis))
	case "key":
		kk := cv.Key.Other
		switch a.args.key {
		case 0: kk = .Left
		case 1: kk = .Right
		case 2: kk = .Up
		case 3: kk = .Down
		case 4: kk = .Enter
		case 5: kk = .Escape
		case 6: kk = .Other
		case: kk = transmute(cv.Key)u8(255)
		}
		record_result(s, op, cv.key(h, kk, a.args.focused))
	case "wheel":
		unit := rd.Scroll_Unit.Pixels
		if a.args.unit == 1 {
			unit = .Lines
		} else if a.args.unit != 0 {
			unit = transmute(rd.Scroll_Unit)u8(255)
		}
		record_result(s, op, cv.wheel(h, point_of(a.args.point), dy_of(a.args.dy), unit, a.args.hovered))
	case "down":
		record_result(s, op, cv.pointer_down(h, point_of(a.args.point)))
	case "move":
		record_result(s, op, cv.pointer_move(h, resolve_capture(s, a.args.capsel), point_of(a.args.point)))
	case "up":
		record_result(s, op, cv.pointer_up(h, resolve_capture(s, a.args.capsel), point_of(a.args.point)))
	case "leave":
		record_result(s, op, cv.pointer_leave(h))
	case "cancel":
		record_result(s, op, cv.cancel(h))
	case "takdirty":
		d, e := cv.take_dirty(h)
		s.act.err = cvErr(e)
		s.act.out = b2i(d)
	case "hit":
		hit, ok, e := cv.hit(h, point_of(a.args.point))
		s.act.err = cvErr(e)
		s.act.hitok = ok
		s.act.hitpage = int(hit.page) if ok else 0
	case "prepare":
		before := s.reg.live_leases
		id, e := cv.prepare(h, nil)
		s.act.err = cvErr(e)
		slot := lowest_free_slot(s)
		// The frame budget check inside prepare uses the same live set; the
		// allocated slot is the lowest free one before this call. Recompute
		// from the returned id when present.
		if e == .None {
			assigned := slot
			for i in 0 ..< 2 {
				if s.cur_slot[i].id == 0 {
					assigned = i
					break
				}
			}
			if assigned < 0 || assigned > 1 {
				return false
			}
			s.cur_slot[assigned] = id
			s.slot_leases[assigned] = s.reg.live_leases - before
			s.act_acquired += s.reg.live_leases - before
			s.act.out = s.reg.live_leases - before
			s.act.frameslot = assigned
		} else {
			s.act.frameslot = -1
		}
	case "rprepare":
		before := s.reg.live_leases
		tk, e := rd.reader_prepare(&s.reader, nil, rd.Frame_Params{logical = {600, 800}, pixels = {600, 800}, clip = {0, 0, 600, 800}}, context.allocator)
		if e != .None {
			return false
		}
		s.act.out = s.reg.live_leases - before
		s.act_acquired += s.reg.live_leases - before
		s.act_released += s.reg.live_leases - before
		rd.ticket_abort(tk)
	case "abortf":
		s.act.frameslot = slot_index(a.args.fsel)
		i := slot_index(a.args.fsel)
		ok := rd.frame_abort(resolve_frame(s, a.args.fsel))
		s.act.out = b2i(ok)
		if ok && i >= 0 && i < 2 {
			s.act_released += s.slot_leases[i]
			free_slot(s, i)
		}
	case "submitf":
		s.act.frameslot = slot_index(a.args.fsel)
		e := rd.frame_submit(resolve_frame(s, a.args.fsel), nil)
		s.act.err = int(e)
		s.act.out = b2i(e == .None)
	case "signalf":
		s.act.frameslot = slot_index(a.args.fsel)
		ok := rd.frame_complete_manual(resolve_frame(s, a.args.fsel), a.args.succ)
		s.act.out = b2i(ok)
	case "retiref":
		before_ids := s.cur_slot
		n := rd.registry_retire_done(&s.reg)
		s.act.out = n
		// Submitted+signalled slots that vanished are freed here. The model
		// frees exactly those; mirror from liveness (actuals only).
		for i in 0 ..< 2 {
			if before_ids[i].id != 0 {
				if _, live := rd.frame_status(before_ids[i]); !live {
					s.act_released += s.slot_leases[i]
					free_slot(s, i)
				}
			}
		}
	case "close":
		// A last-B-source close discards B's unpolled done slots: account
		// for them before dispatch so wpoll/wdrain never wait on them.
		discard_n := 0
		if !s.closed {
			if csnap, cerr := cv.snapshot(h); cerr == .None && csnap.source_id == 2 {
				discard_n = count_discardable_b(s)
			}
		}
		ok := cv.close(h)
		s.act.out = b2i(ok)
		if ok {
			s.closed = true
			s.discarded_released += discard_n
		}
	case "replace":
		snap, serr := cv.snapshot(h)
		if serr != .None {
			// Stale handle: dispatch to the real API, which returns Stale
			// before any source validation.
			nh, e := cv.replace(h, srcById(s, a.args.srcsel))
			s.act.err = cvErr(e)
			s.act.out = int(nh.generation) if e == .None else 0
		} else if a.args.srcsel < 1 || a.args.srcsel > 2 || len(s.handles) >= 2 {
			// Excluded second/invalid replacement: reject before
			// dispatch. Never dispatch it and never model it as expected
			// state. A hidden first replacement is valid.
			s.hard_failed = true
			return false
		} else {
			discard_n := count_discardable_b(s) if snap.source_id == 2 else 0
			nh, e := cv.replace(h, srcById(s, a.args.srcsel))
			s.act.err = cvErr(e)
			if e == .None {
				s.discarded_released += discard_n
				append(&s.handles, nh)
				clear(&s.captures_gen)
				if s2, se2 := cv.snapshot(nh); se2 == .None {
					s.token_cat[1] = s2.token
				}
				s.act.out = int(nh.generation)
			}
		}
	case "deliver":
		tok: rd.Token
		switch a.args.toksel {
		case 0: tok = s.token_cat[1] if len(s.handles) > 1 else s.token_cat[0]
		case 1: tok = s.token_cat[0]
		case 2: tok = s.token_reader
		case: tok = {}
		}
		s.act.out = b2i(rd.registry_deliver(&s.reg, tok))
	case "wpoll":
		// A released-but-unpolled render exists by the driver's own counters
		// (the model's returned queue holds exactly those): wait for its
		// posting instead of racing it with one poll. Unreleased returns
		// (e.g. coop-cancelled after close) are purged from the model queue
		// and must not be waited on here.
		if expected_unpolled(s) > 0 {
			if !poll_until_processed(s) {
				s.hard_failed = true
				return false
			}
		} else {
			if _, res := rd.registry_poll(&s.reg); res != .None {
				s.hard_failed = true
				return false
			}
		}
		s.act.out = 0 // processed delta below
	case "wrelease":
		was := release_gate(s)
		s.act.out = b2i(was)
		if was {
			rel := intrinsics.atomic_load(&s.shared.released)
			if !wait_counts(s, intrinsics.atomic_load(&s.shared.entered), rel) {
				return false
			}
		}
	case "wdrain":
		before := s.reg.processed_total
		// Consume exactly the oldest returned slot: poll before releasing the
		// held gate when an unpolled return exists (a production poll otherwise
		// consumes every enqueued slot in one batch).
		polled := false
		if expected_unpolled(s) > 0 {
			if !poll_until_processed(s) {
				s.hard_failed = true
				return false
			}
			polled = true
		}
		was := release_gate(s)
		if was {
			rel := intrinsics.atomic_load(&s.shared.released)
			if !wait_counts(s, intrinsics.atomic_load(&s.shared.entered), rel) {
				s.hard_failed = true
				return false
			}
		}
		if !polled && was {
			if !poll_until_processed(s) {
				s.hard_failed = true
				return false
			}
		} else if !polled {
			// Nothing held and nothing returned: one zero poll, as modelled.
			if _, res := rd.registry_poll(&s.reg); res != .None {
				s.hard_failed = true
				return false
			}
		}
		s.act.out = s.reg.processed_total - before
	case "coop":
		intrinsics.atomic_store(&s.shared.coop_armed, true)
		s.act.out = 0
	case:
		return false
	}
	// wpoll out: processed delta of the single poll above.
	if op == "wpoll" {
		s.act.out = s.reg.processed_total - s.act_poll_before
	}
	return sync_worker(s)
}

// ---------------------------------------------------------------------------
// Comparison (actual vs model, in design order: result, view, peer, cache,
// frames/counters, worker)

bind_into :: proc(diffs: ^[dynamic]q.Field_Diff, field: string, binds: []u64, sym, raw: int) -> bool {
	rawu := u64(raw)
	if rawu == 0 || sym < 0 || sym >= len(binds) {
		return q.check_field(diffs, field, 1, 0)
	}
	if binds[sym] == 0 {
		// First bind: injective across symbolic ids and strictly increasing
		// in symbolic order (tokens, serials, frame ids, cache generations).
		ok := true
		for i in 0 ..< len(binds) {
			if i != sym && binds[i] != 0 {
				ok = q.check_field(diffs, field, true, binds[i] != rawu) && ok
				if i < sym {
					ok = q.check_field(diffs, field, true, binds[i] < rawu) && ok
				} else {
					ok = q.check_field(diffs, field, true, binds[i] > rawu) && ok
				}
			}
		}
		binds[sym] = rawu
		return ok
	}
	return q.check_field(diffs, field, binds[sym], rawu)
}
bind_gen :: proc(s: ^State, diffs: ^[dynamic]q.Field_Diff, field: string, sym, raw: int) -> bool {
	if sym == 2 && s.gen_bind[1] == 0 {
		return q.check_field(diffs, field, 1, 0)
	}
	if sym >= 1 && sym <= 3 && s.gen_bind[sym] == 0 && raw != 0 {
		// first bind: record it (strict increase checked below)
		ok := bind_into(diffs, field, s.gen_bind[:], sym, raw)
		if sym == 2 {
			ok = q.check_field(diffs, field, true, s.gen_bind[2] > s.gen_bind[1]) && ok
		}
		return ok
	}
	return bind_into(diffs, field, s.gen_bind[:], sym, raw)
}
bind_serial :: proc(s: ^State, diffs: ^[dynamic]q.Field_Diff, field: string, gen, sym, raw: int) -> bool {
	if sym == 0 {
		return q.check_field(diffs, field, 0, raw)
	}
	idx := gen * 100 + sym
	ok := true
	if idx < 0 || idx >= len(s.serial_bind) {
		return q.check_field(diffs, field, 1, 0)
	}
	if s.serial_bind[idx] == 0 && raw != 0 {
		// First bind in this generation: injective and strictly increasing
		// in symbolic serial order within the generation block.
		rawu := u64(raw)
		for j in 1 ..< 100 {
			jdx := gen * 100 + j
			if j != sym && jdx >= 0 && jdx < len(s.serial_bind) && s.serial_bind[jdx] != 0 {
				ok = q.check_field(diffs, field, true, s.serial_bind[jdx] != rawu) && ok
				if j < sym {
					ok = q.check_field(diffs, field, true, s.serial_bind[jdx] < rawu) && ok
				} else {
					ok = q.check_field(diffs, field, true, s.serial_bind[jdx] > rawu) && ok
				}
			}
		}
		s.serial_bind[idx] = rawu
	} else {
		ok = q.check_field(diffs, field, s.serial_bind[idx], u64(raw)) && ok
	}
	return ok
}
key_app :: proc(k: KeyD) -> pc.Cache_Key {
	lod := pc.Lod.Thumbnail if k.w == 120 else pc.Lod.Page
	return pc.Cache_Key{source_id = u64(k.src), page = u32(k.page), lod = lod, width_px = u32(k.w)}
}
key_eq_app :: proc(a: pc.Cache_Key, k: KeyD) -> bool {
	return a.source_id == u64(k.src) && a.page == u32(k.page) && a.width_px == u32(k.w)
}
in_entries :: proc(e: Expected, k: pc.Cache_Key) -> bool {
	for en in e.cache.entries {
		if key_eq_app(k, en.key) {
			return true
		}
	}
	return false
}
present_count :: proc(e: Expected) -> int {
	n := 0
	for sl in e.frames.slots {
		if sl.present {
			n += 1
		}
	}
	return n
}
outer_ok_exp :: proc(v: ViewD) -> bool {
	return v.haspane && v.pw > 0 && v.ph > 0 && v.clipfull
}
input_live_exp :: proc(v: ViewD) -> bool {
	return v.visible && v.haslayout && outer_ok_exp(v)
}
compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	// --- result first ---
	ok = q.check_field(diffs, "op", e.op, s.act.op) && ok
	ok = q.check_field(diffs, "result.err", e.res.err, s.act.err) && ok
	ok = q.check_field(diffs, "result.out", e.res.out, s.act.out) && ok
	ok = q.check_field(diffs, "result.consumed", e.res.consumed, s.act.consumed) && ok
	ok = q.check_field(diffs, "result.reqfocus", e.res.reqfocus, s.act.reqfocus) && ok
	ok = q.check_field(diffs, "result.invalidate", e.res.invalidate, s.act.invalidate) && ok
	ok = q.check_field(diffs, "result.releasecap", e.res.releasecap, s.act.releasecap) && ok
	ok = q.check_field(diffs, "result.reason", e.res.reason, s.act.reason) && ok
	if e.res.capsym == 0 {
		ok = q.check_field(diffs, "result.capsym", 0, s.act.capsym_raw) && ok
		ok = q.check_field(diffs, "result.capture.owner", 0, s.act.cap_owner_tag) && ok
		ok = q.check_field(diffs, "result.capture.generation", 0, s.act.capgen_raw) && ok
	} else {
		ok = bind_serial(s, diffs, "result.capsym", e.view.gen, e.res.capsym, s.act.capsym_raw) && ok
		ok = q.check_field(diffs, "result.capture.owner", 1, s.act.cap_owner_tag) && ok
		ok = bind_gen(s, diffs, "result.capture.generation", e.view.gen, s.act.capgen_raw) && ok
	}
	ok = q.check_field(diffs, "result.evkind", e.res.evkind, s.act.evkind) && ok
	if e.res.evkind != 0 {
		ok = bind_gen(s, diffs, "result.evgen", e.res.evgen, s.act.evgen_raw) && ok
		ok = q.check_field(diffs, "result.event.owner", 1, s.act.ev_owner_tag) && ok
		ok = q.check_field(diffs, "result.evsrc", e.res.evsrc, s.act.evsrc) && ok
		ok = q.check_field(diffs, "result.evpage", e.res.evpage, s.act.evpage) && ok
		ok = bind_serial(s, diffs, "result.evserial", e.res.evgen, e.res.evserial, s.act.evserial_raw) && ok
	} else {
		// Zero-kind results carry a fully zero event (owner nil included).
		ok = q.check_field(diffs, "result.evgen_zero", 0, s.act.evgen_raw) && ok
		ok = q.check_field(diffs, "result.evsrc_zero", 0, s.act.evsrc) && ok
		ok = q.check_field(diffs, "result.evpage_zero", 0, s.act.evpage) && ok
		ok = q.check_field(diffs, "result.evserial_zero", 0, s.act.evserial_raw) && ok
		ok = q.check_field(diffs, "result.event.owner_zero", 0, s.act.ev_owner_tag) && ok
	}
	ok = q.check_field(diffs, "result.points.len", len(e.res.points), len(s.act.points)) && ok
	for p, i in e.res.points {
		if i < len(s.act.points) {
			ok = q.check_field(diffs, fmt.tprintf("result.points[%d].x", i), p.x, s.act.points[i].x) && ok
			ok = q.check_field(diffs, fmt.tprintf("result.points[%d].y", i), p.y, s.act.points[i].y) && ok
		}
	}
	ok = q.check_field(diffs, "result.hitok", e.res.hitok, s.act.hitok) && ok
	ok = q.check_field(diffs, "result.hitpage", e.res.hitpage, s.act.hitpage) && ok
	ok = q.check_field(diffs, "result.frameslot", e.res.frameslot, s.act.frameslot) && ok

	// --- view ---
	h := resolve_handle(s, 0)
	if e.view.closed {
		_, serr := cv.snapshot(h)
		ok = q.check_field(diffs, "view.closed_err", int(cv.Error.Stale), cvErr(serr)) && ok
		ok = q.check_field(diffs, "view.closed", true, s.closed) && ok
	} else {
		snap, serr := cv.snapshot(h)
		ok = q.check_field(diffs, "view.err", 0, cvErr(serr)) && ok
		if serr == .None {
			ok = bind_gen(s, diffs, "view.generation", e.view.gen, int(snap.generation)) && ok
			ok = q.check_field(diffs, "view.source_id", e.view.src, int(snap.source_id)) && ok
			ok = q.check_field(diffs, "view.doc.start", e.view.rstart, int(snap.doc.pages.start)) && ok
			ok = q.check_field(diffs, "view.doc.end", e.view.rend, int(snap.doc.pages.end)) && ok
			ok = q.check_field(diffs, "view.mode", e.view.mode, int(snap.mode)) && ok
			ok = q.check_field(diffs, "view.visible", e.view.visible, snap.visible) && ok
			ok = q.check_field(diffs, "view.has_layout", e.view.haslayout, snap.has_layout) && ok
			ok = q.check_field(diffs, "view.frame", e.view.frame, int(snap.frame)) && ok
			ok = q.check_field(diffs, "view.pane.w", e.view.pw, int(snap.pane.width)) && ok
			ok = q.check_field(diffs, "view.pane.h", e.view.ph, int(snap.pane.height)) && ok
			ok = q.check_field(diffs, "view.pane.x", 0, int(snap.pane.x)) && ok
			ok = q.check_field(diffs, "view.pane.y", 0, int(snap.pane.y)) && ok
			ok = q.check_field(diffs, "view.scroll", e.view.scroll, int(snap.scroll)) && ok
			ok = q.check_field(diffs, "view.max_scroll", e.view.maxscroll, int(snap.max_scroll)) && ok
			ok = q.check_field(diffs, "view.scroll_exact", true, f64(int(snap.scroll)) == snap.scroll && f64(int(snap.max_scroll)) == snap.max_scroll) && ok
			ok = q.check_field(diffs, "view.has_focus", e.view.hasfocus, snap.has_focus) && ok
			ok = q.check_field(diffs, "view.focus", e.view.focus if e.view.hasfocus else 0, int(snap.focus) if snap.has_focus else 0) && ok
			ok = q.check_field(diffs, "view.has_hover", e.view.hashover, snap.has_hover) && ok
			ok = q.check_field(diffs, "view.hover", e.view.hover if e.view.hashover else 0, int(snap.hover) if snap.has_hover else 0) && ok
			ok = q.check_field(diffs, "view.dirty", e.view.dirty || e.view.dirtymb, snap.dirty) && ok
			ok = q.check_field(diffs, "view.notifications", e.view.notif, snap.notifications) && ok
			ok = q.check_field(diffs, "view.span.start", e.view.spans, int(snap.span.start)) && ok
			ok = q.check_field(diffs, "view.span.end", e.view.spane, int(snap.span.end)) && ok
			ok = q.check_field(diffs, "view.cells.len", len(e.view.cells), len(snap.cells)) && ok
			for c, i in e.view.cells {
				if i < len(snap.cells) {
					ac := snap.cells[i]
					ok = q.check_field(diffs, fmt.tprintf("view.cells[%d].page", i), c.page, int(ac.page)) && ok
					ok = q.check_field(diffs, fmt.tprintf("view.cells[%d].ok", i), c.ok, ac.ok) && ok
					ok = q.check_field(diffs, fmt.tprintf("view.cells[%d].aspect750", i), 750, int(ac.aspect * 1000 + 0.5)) && ok
					ok = q.check_field(diffs, fmt.tprintf("view.cells[%d].l", i), c.l, int(ac.rect.left)) && ok
					ok = q.check_field(diffs, fmt.tprintf("view.cells[%d].t", i), c.t, int(ac.rect.top)) && ok
					ok = q.check_field(diffs, fmt.tprintf("view.cells[%d].r", i), c.r, int(ac.rect.right)) && ok
					ok = q.check_field(diffs, fmt.tprintf("view.cells[%d].b", i), c.b, int(ac.rect.bottom)) && ok
				}
			}
			exp_wanted := e.view.wanted if (e.view.visible && e.view.rstart < e.view.rend && outer_ok_exp(e.view)) else []KeyD{}
			ok = q.check_field(diffs, "view.wanted.len", len(exp_wanted), len(snap.wanted)) && ok
			for k, i in exp_wanted {
				if i < len(snap.wanted) {
					ok = q.check_field(diffs, fmt.tprintf("view.wanted[%d]", i), k, KeyD{int(snap.wanted[i].source_id), int(snap.wanted[i].page), int(snap.wanted[i].width_px)}) && ok
				}
			}
			ok = q.check_field(diffs, "view.published.len", len(e.view.published), len(snap.published_demand)) && ok
			for k, i in e.view.published {
				if i < len(snap.published_demand) {
					ok = q.check_field(diffs, fmt.tprintf("view.published[%d]", i), k, KeyD{int(snap.published_demand[i].source_id), int(snap.published_demand[i].page), int(snap.published_demand[i].width_px)}) && ok
				}
			}
			ok = q.check_field(diffs, "view.demand_active", len(e.view.published) > 0, snap.demand_active) && ok
			ok = q.check_field(diffs, "view.live_frames", present_count(e), snap.live_frames) && ok
			ok = q.check_field(diffs, "view.meta_reads", e.view.metareads, snap.meta_reads) && ok
			ok = q.check_field(diffs, "view.layouts", e.view.layouts, snap.layouts) && ok
			ok = q.check_field(diffs, "view.prepares", e.view.prepares, snap.prepares) && ok
			if e.view.capactive {
				ok = q.check_field(diffs, "view.capture.present", true, snap.capture.serial != 0) && ok
				ok = q.check_field(diffs, "view.capture.owner", 1, owner_tag(s, snap.capture.owner)) && ok
				ok = bind_gen(s, diffs, "view.capture.generation", e.view.gen, int(snap.capture.generation)) && ok
				ok = bind_serial(s, diffs, "view.capture.serial", e.view.gen, e.view.capsym, int(snap.capture.serial)) && ok
			} else {
				ok = q.check_field(diffs, "view.capture.present", 0, int(snap.capture.serial)) && ok
				ok = q.check_field(diffs, "view.capture.owner", 0, owner_tag(s, snap.capture.owner)) && ok
				ok = q.check_field(diffs, "view.capture.generation", 0, int(snap.capture.generation)) && ok
			}
			ok = q.check_field(diffs, "view.samples.len", len(e.view.samples), len(snap.samples)) && ok
			for p, i in e.view.samples {
				if i < len(snap.samples) {
					ok = q.check_field(diffs, fmt.tprintf("view.samples[%d].x", i), p.x, int(snap.samples[i].x)) && ok
					ok = q.check_field(diffs, fmt.tprintf("view.samples[%d].y", i), p.y, int(snap.samples[i].y)) && ok
				}
			}
			// token bind (stable per generation, nonzero)
			tok_raw := int(snap.token.id)
			ok = q.check_field(diffs, "view.token.nonzero", true, tok_raw != 0) && ok
			if tok_raw != 0 {
				ok = bind_into(diffs, "view.token", s.token_bind[:], e.view.gen, tok_raw) && ok
			}
			// effective clip
			ew, eh := 0, 0
			if e.view.haspane {
				if e.view.clipfull {
					ew, eh = e.view.pw, e.view.ph
				}
			}
			ok = q.check_field(diffs, "view.clip.w", ew, int(snap.effective_clip.width)) && ok
			ok = q.check_field(diffs, "view.clip.h", eh, int(snap.effective_clip.height)) && ok
			// can_scroll both ways
			up_actual, _ := cv.can_scroll(h, rd.Scroll_Dir.Up)
			dn_actual, _ := cv.can_scroll(h, rd.Scroll_Dir.Down)
			live := input_live_exp(e.view)
			exp_up := live && e.view.maxscroll > 0 && e.view.scroll > 0
			exp_dn := live && e.view.maxscroll > 0 && e.view.scroll < e.view.maxscroll
			ok = q.check_field(diffs, "view.can_scroll_up", exp_up, up_actual) && ok
			ok = q.check_field(diffs, "view.can_scroll_down", exp_dn, dn_actual) && ok
		}
	}

	// --- peer reader ---
	rs := rd.reader_snapshot(&s.reader)
	ok = q.check_field(diffs, "peer.subscribed", true, rs.subscribed) && ok
	ok = q.check_field(diffs, "peer.released", false, rs.released) && ok
	ok = q.check_field(diffs, "peer.has_consumer", true, rs.has_consumer) && ok
	ok = q.check_field(diffs, "peer.notifications", e.peer.rnotif, rs.notifications) && ok
	ok = q.check_field(diffs, "peer.dirty", e.peer.rdirty, rs.dirty) && ok
	ok = q.check_field(diffs, "peer.lo", 7, int(rs.lo)) && ok
	ok = q.check_field(diffs, "peer.hi", 8, int(rs.hi)) && ok
	ok = q.check_field(diffs, "peer.cur", 7, int(rs.cur)) && ok
	ok = q.check_field(diffs, "peer.demand.len", len(e.peer.rdemand), len(rs.demand)) && ok
	for k, i in e.peer.rdemand {
		if i < len(rs.demand) {
			ok = q.check_field(diffs, fmt.tprintf("peer.demand[%d]", i), k, KeyD{int(rs.demand[i].source_id), int(rs.demand[i].page), int(rs.demand[i].width_px)}) && ok
		}
	}

	// --- cache ---
	core := pc.cache_core(&s.cache)
	ready_n := 0
	pend_n := 0
	live_bytes: u64 = 0
	for en in e.cache.entries {
		ak := key_app(en.key)
		obs := pc.inspect(core, ak)
		ok = q.check_field(diffs, "cache.painted", false, obs.painted) && ok
		if en.st == 1 {
			pend_n += 1
			ok = q.check_field(diffs, "cache.pending", true, obs.lookup == .Pending) && ok
			ok = q.check_field(diffs, "cache.pending.age", obs.generation, obs.age) && ok
			ok = q.check_field(diffs, "cache.pending.demanded", true, pc.demanded(core, ak)) && ok
			if int(obs.generation) != 0 {
				ok = bind_into(diffs, "cache.gen", s.gencache_bind[:], en.gen, int(obs.generation)) && ok
			}
			if !pc.demanded(core, ak) {
				// still in a consumer demand || pending job: pending implies demanded above
			}
		} else if en.st == 2 {
			ready_n += 1
			hgt := u32(160) if en.key.w == 120 else u32(800)
			live_bytes += u64(en.key.w) * u64(hgt) * 4
			ok = q.check_field(diffs, "cache.ready", true, obs.lookup == .Ready) && ok
			ok = q.check_field(diffs, "cache.ready.bytes", u64(en.key.w) * u64(hgt) * 4, obs.bytes) && ok
			ok = q.check_field(diffs, "cache.ready.age_ge_gen", true, obs.age >= obs.generation && obs.generation != 0) && ok
			if en.gen >= 0 && en.gen < 512 && s.gencache_bind[en.gen] != 0 {
				ok = q.check_field(diffs, "cache.ready.gen", s.gencache_bind[en.gen], obs.generation) && ok
			}
			if en.gen >= 0 && en.gen < 512 && !s.probed_gen[en.gen] && obs.lookup == .Ready {
				s.probed_gen[en.gen] = true
				look, lease, gres := pc.cache_get(&s.cache, ak)
				ok = q.check_field(diffs, "cache.probe.ready", true, gres == .None && look == .Ready) && ok
				if look == .Ready {
					w2, h2 := pc.image_size(lease)
					ok = q.check_field(diffs, "cache.probe.w", en.key.w, int(w2)) && ok
					ok = q.check_field(diffs, "cache.probe.h", int(hgt), int(h2)) && ok
					ok = q.check_field(diffs, "cache.probe.gen", s.gencache_bind[en.gen], pc.image_generation(lease)) && ok
					ok = q.check_field(diffs, "cache.probe.bytes", u64(en.key.w) * u64(hgt) * 4, pc.image_bytes(lease)) && ok
					px := pc.image_pixels(lease)
					ok = q.check_field(diffs, "cache.probe.pixels", en.key.w * int(hgt) * 4, len(px)) && ok
					// Every pixel, not just pixel 0.
					pix_ok := len(px) == en.key.w * int(hgt) * 4
					for pi := 0; pi + 3 < len(px); pi += 4 {
						if int(px[pi]) != en.key.src || int(px[pi + 1]) != en.key.page || int(px[pi + 2]) != int(u8(en.ord)) || int(px[pi + 3]) != 255 {
							pix_ok = false
							break
						}
					}
					ok = q.check_field(diffs, "cache.probe.all_pixels", true, pix_ok) && ok
					// cache_get ticked exactly once for this key: its age advanced.
					post := pc.inspect(core, ak)
					ok = q.check_field(diffs, "cache.probe.age_advanced", true, post.age > obs.age) && ok
					ok = q.check_field(diffs, "cache.probe.painted", false, post.painted) && ok
					l := lease
					pc.image_release(&l)
				}
			}
		} else {
			ok = q.check_field(diffs, "cache.missing", true, obs.lookup == .Missing) && ok
		}
	}
	for i in 0 ..< UNIVERSE_N {
		ak := uni_key(i)
		if !in_entries(e, ak) {
			obs := pc.inspect(core, ak)
			ok = q.check_field(diffs, "cache.absent", true, obs.lookup == .Missing) && ok
		}
	}
	// demanded over the whole universe: exactly published catalog demand
	// union reader demand, on Ready, Missing and absent keys alike.
	for i in 0 ..< UNIVERSE_N {
		ak := uni_key(i)
		exp_dem := false
		for k in e.view.published {
			if key_eq_app(ak, k) {
				exp_dem = true
			}
		}
		for k in e.peer.rdemand {
			if key_eq_app(ak, k) {
				exp_dem = true
			}
		}
		ok = q.check_field(diffs, fmt.tprintf("cache.demanded[%d]", i), exp_dem, pc.demanded(core, ak)) && ok
	}
	// retired_count: unpainted removals in this fixture happen only on
	// last-source release (close/replace), and cache_release_consumer ends
	// with sync_retired draining the core retired queue, so the boundary
	// value is exactly 0. The Ready disappearance itself is compared
	// entry-by-entry against the model above and via payloads below.
	ok = q.check_field(diffs, "cache.retired", 0, pc.retired_count(core)) && ok
	// Painted removals are the only drop-sink events; nothing is ever painted.
	ok = q.check_field(diffs, "cache.drops", 0, s.shared.drops) && ok
	ok = q.check_field(diffs, "cache.attempts", e.cache.attempts, s.cache.upload_attempts) && ok
	ok = q.check_field(diffs, "cache.uploads", 0, pc.cache_uploads(&s.cache)) && ok
	ok = q.check_field(diffs, "cache.payloads", ready_n, pc.cache_payloads(&s.cache)) && ok
	ok = q.check_field(diffs, "cache.live_entries", ready_n, pc.live_entries(core)) && ok
	ok = q.check_field(diffs, "cache.live_bytes", live_bytes, pc.live_bytes(core)) && ok
	ok = q.check_field(diffs, "cache.jobs", pend_n, pc.job_count(core)) && ok
	ok = q.check_field(diffs, "cache.deferred", 0, pc.deferred_count(core)) && ok
	ok = q.check_field(diffs, "cache.pending_drops", 0, pc.pending_drop_count(core)) && ok
	exp_consumers := 1 + (0 if e.view.closed else 1)
	ok = q.check_field(diffs, "cache.consumers", exp_consumers, pc.consumer_count(core)) && ok
	// generation monotonicity over bound dispatch gens
	{
		prev: u64 = 0
		for g in 1 ..< 512 {
			if s.gencache_bind[g] != 0 {
				ok = q.check_field(diffs, "cache.gen.increasing", true, s.gencache_bind[g] > prev) && ok
				prev = s.gencache_bind[g]
			}
		}
	}

	// --- frames & counters ---
	ok = q.check_field(diffs, "counters.deliveries", e.counters.deliveries, s.reg.deliveries) && ok
	ok = q.check_field(diffs, "counters.stale", e.counters.stale, s.reg.stale_deliveries) && ok
	ok = q.check_field(diffs, "counters.processed", e.counters.processed, s.reg.processed_total) && ok
	// Synchronization-only empty polls are subtracted, keeping this exact.
	ok = q.check_field(diffs, "counters.polls", e.counters.polls, s.reg.polls - s.sync_polls) && ok
	ok = q.check_field(diffs, "counters.tprep", e.counters.tprep, s.reg.tickets_prepared) && ok
	ok = q.check_field(diffs, "counters.tsub", e.counters.tsub, s.reg.tickets_submitted) && ok
	ok = q.check_field(diffs, "counters.tret", e.counters.tret, s.reg.tickets_retired) && ok
	ok = q.check_field(diffs, "counters.tabt", e.counters.tabt, s.reg.tickets_aborted) && ok
	ok = q.check_field(diffs, "counters.liveleases", e.counters.liveleases, s.reg.live_leases) && ok
	ok = q.check_field(diffs, "counters.acquired", e.counters.acquired, s.act_acquired) && ok
	ok = q.check_field(diffs, "counters.released", e.counters.released, s.act_released) && ok
	ok = q.check_field(diffs, "counters.livetickets", present_count(e), s.reg.live_tickets) && ok
	// Registry liveness: catalog token current iff live in this generation,
	// reader token always, source A always (reader), source B iff the live
	// catalog view is generation 2 on B, consumers always registry-owned,
	// and consumer releases are replace + close successes so far.
	cat_tok := s.token_cat[1] if len(s.handles) > 1 else s.token_cat[0]
	ok = q.check_field(diffs, "registry.cat_subscribed", !e.view.closed, rd.registry_subscribed(&s.reg, cat_tok)) && ok
	ok = q.check_field(diffs, "registry.first_subscribed", e.view.gen == 1 && !e.view.closed, rd.registry_subscribed(&s.reg, s.token_cat[0])) && ok
	ok = q.check_field(diffs, "registry.reader_subscribed", true, rd.registry_subscribed(&s.reg, s.token_reader)) && ok
	ok = q.check_field(diffs, "registry.source1_live", true, rd.registry_source_live(&s.reg, 1)) && ok
	ok = q.check_field(diffs, "registry.source2_live", e.view.gen == 2 && e.view.src == 2 && !e.view.closed, rd.registry_source_live(&s.reg, 2)) && ok
	ok = q.check_field(diffs, "registry.owns_consumers", true, rd.registry_owns_consumers(&s.reg)) && ok
	exp_releases := (1 if e.view.gen == 2 else 0) + (1 if e.view.closed else 0)
	ok = q.check_field(diffs, "registry.consumer_releases", exp_releases, s.reg.consumer_releases) && ok
	ok = q.check_field(diffs, "registry_frames", present_count(e), rd.registry_frames(&s.reg)) && ok
	subs, inflight, live_t := rd.registry_pending(&s.reg)
	ok = q.check_field(diffs, "registry.subs", 1 + (0 if e.view.closed else 1), subs) && ok
	subm := 0
	for sl in e.frames.slots {
		if sl.present && sl.phase == 2 {
			subm += 1
		}
	}
	ok = q.check_field(diffs, "registry.inflight", subm, inflight) && ok
	ok = q.check_field(diffs, "registry.live", present_count(e), live_t) && ok
	for sl, i in e.frames.slots {
		if sl.present {
			st, islive := rd.frame_status(s.cur_slot[i])
			ok = q.check_field(diffs, fmt.tprintf("frames[%d].live", i), true, islive) && ok
			exp_state := rd.Ticket_State.Prepared if sl.phase == 1 else rd.Ticket_State.Submitted
			ok = q.check_field(diffs, fmt.tprintf("frames[%d].state", i), int(exp_state), int(st)) && ok
			ok = q.check_field(diffs, fmt.tprintf("frames[%d].leases", i), sl.leases, s.slot_leases[i]) && ok
			ok = q.check_field(diffs, fmt.tprintf("frames[%d].reg", i), true, s.cur_slot[i].reg == &s.reg) && ok
			ok = bind_into(diffs, fmt.tprintf("frames[%d].id", i), s.frame_bind[:], sl.id, int(s.cur_slot[i].id)) && ok
		} else {
			ok = q.check_field(diffs, fmt.tprintf("frames[%d].absent", i), 0, int(s.cur_slot[i].id)) && ok
			ok = q.check_field(diffs, fmt.tprintf("frames[%d].reg_zero", i), true, s.cur_slot[i].reg == nil) && ok
		}
		if sl.prev > 0 {
			ok = bind_into(diffs, fmt.tprintf("frames[%d].prev", i), s.frame_bind[:], sl.prev, int(s.prev_slot[i].id)) && ok
			ok = q.check_field(diffs, fmt.tprintf("frames[%d].prev_reg", i), true, s.prev_slot[i].reg == &s.reg) && ok
			_, plive := rd.frame_status(s.prev_slot[i])
			ok = q.check_field(diffs, fmt.tprintf("frames[%d].prev_dead", i), false, plive) && ok
		}
	}
	// independent lease sum cross-check
	lease_sum := 0
	for sl in e.frames.slots {
		if sl.present {
			lease_sum += sl.leases
		}
	}
	ok = q.check_field(diffs, "frames.lease_sum", lease_sum, s.reg.live_leases) && ok

	// --- worker log ---
	if e.worker.phase == 1 {
		ord := e.worker.entered.ord
		ok = q.check_field(diffs, "worker.entered.ord_range", true, ord >= 1 && ord <= len(s.shared.log)) && ok
		if ord >= 1 && ord <= len(s.shared.log) {
			ent := s.shared.log[ord - 1]
			ok = q.check_field(diffs, "worker.entered.src", e.worker.entered.key.src, int(ent.src)) && ok
			ok = q.check_field(diffs, "worker.entered.page", e.worker.entered.key.page, int(ent.page)) && ok
			ok = q.check_field(diffs, "worker.entered.w", e.worker.entered.key.w, int(ent.w)) && ok
			ok = q.check_field(diffs, "worker.entered.h", 160 if e.worker.entered.key.w == 120 else 800, int(ent.h)) && ok
			ok = q.check_field(diffs, "worker.entered.not_cancelled", false, ent.cancelled) && ok
		}
	}
	// Every logged render: dimensions follow its width class, and a
	// cancellation observation is only possible on a coop-armed entry.
	for ent in s.shared.log {
		ok = q.check_field(diffs, "worker.log.h", 160 if ent.w == 120 else 800, int(ent.h)) && ok
		ok = q.check_field(diffs, "worker.log.cancelled_implies_coop", true, !ent.cancelled || ent.coop) && ok
	}
	// Last-source close of a coop-armed held B render: the release waits for
	// the callback, which can only exit via the cancellation token.
	if e.view.closed && e.view.src == 2 && e.worker.phase == 0 {
		for ent in s.shared.log {
			if ent.coop && ent.src == 2 {
				ok = q.check_field(diffs, "worker.coop_cancelled", true, ent.cancelled) && ok
			}
		}
	}
	entered_atomic := intrinsics.atomic_load(&s.shared.entered)
	returned_atomic := intrinsics.atomic_load(&s.shared.returned)
	ok = q.check_field(diffs, "worker.queue_consistent", s.dispatched, entered_atomic + len(e.worker.queue)) && ok
	ok = q.check_field(diffs, "worker.returned_le_entered", true, returned_atomic <= entered_atomic) && ok
	ok = q.check_field(diffs, "worker.returned_ge_processed", true, returned_atomic >= s.reg.processed_total) && ok
	if e.worker.phase == 0 && len(e.worker.queue) == 0 && len(e.worker.returned) == 0 {
		// No held, queued or returned render remains: every entered render
		// has returned (released, drained, or discarded after returning).
		ok = q.check_field(diffs, "worker.returned_eq_entered", entered_atomic, returned_atomic) && ok
	}
	if !ok {
		s.hard_failed = true
	}
	return ok
}
action_name :: proc(a: Action) -> string {
	return a.op
}
cleanup_check :: proc(cond: bool, what: string, violations: ^int) {
	if !cond {
		fmt.eprintln("catalog replay cleanup violation:", what)
		violations^ += 1
	}
}
cleanup :: proc(s: ^State) {
	// Orderly drain (design.md cleanup): open gates, settle every frame,
	// poll/flush, close the view once, release the reader once, then assert
	// every zero post-condition before destroying the registry and shutting
	// down the cache. Violations on an otherwise-clean trace exit nonzero;
	// on an already-failed trace they are reported but preserve exit 1.
	failed := s.hard_failed
	violations := 0
	intrinsics.atomic_store(&s.shared.open_all, true)
	intrinsics.atomic_store(&s.shared.released, 1000000)
	if s.reg_up || s.cache_up || s.reader_up {
		// Every entered render returns once gates are open (10 s bound).
		target := intrinsics.atomic_load(&s.shared.entered)
		if target > 0 {
			cleanup_check(wait_counts(s, target, target), "worker renders did not return", &violations)
		}
		// Settle frames: signal submitted, retire, abort prepared, repeat
		// until no live host frame remains (bounded).
		if s.reg_up {
			for _ in 0 ..< 8 {
				live_any := false
				for i in 0 ..< 2 {
					if s.cur_slot[i].id != 0 {
						if st, live := rd.frame_status(s.cur_slot[i]); live {
							live_any = true
							if st == .Submitted {
								cleanup_check(rd.frame_complete_manual(s.cur_slot[i], true), "frame_complete_manual during cleanup", &violations)
							}
						}
					}
				}
				if s.reg_up {
					rd.registry_retire_done(&s.reg)
				}
				for i in 0 ..< 2 {
					if s.cur_slot[i].id != 0 {
						if st, live := rd.frame_status(s.cur_slot[i]); live && st == .Prepared {
							cleanup_check(rd.frame_abort(s.cur_slot[i]), "frame_abort during cleanup", &violations)
						}
					}
				}
				rd.registry_retire_done(&s.reg)
				for i in 0 ..< 2 {
					if s.cur_slot[i].id != 0 {
						if _, live := rd.frame_status(s.cur_slot[i]); live {
							live_any = true
						}
					}
				}
				if !live_any {
					break
				}
			}
			for i in 0 ..< 2 {
				if s.cur_slot[i].id != 0 {
					_, live := rd.frame_status(s.cur_slot[i])
					cleanup_check(!live, "host frame still live after cleanup retire/abort", &violations)
				}
			}
			// Drain worker completions and flush drops while registrations
			// still allow it (last-source discards are respected by poll).
			for _ in 0 ..< 10000 {
				n, res := rd.registry_poll(&s.reg)
				cleanup_check(res == .None, "registry_poll during cleanup", &violations)
				if n == 0 {
					break
				}
			}
			rd.registry_flush(&s.reg)
		}
		if len(s.handles) > 0 && !s.closed {
			cleanup_check(cv.close(s.handles[len(s.handles) - 1]), "view close during cleanup", &violations)
			s.closed = true
		}
		if s.reader_up {
			rd.reader_release(&s.reader)
			s.reader_up = false
		}
		if s.reg_up {
			for _ in 0 ..< 10000 {
				n, res := rd.registry_poll(&s.reg)
				cleanup_check(res == .None, "registry_poll after release during cleanup", &violations)
				if n == 0 {
					break
				}
			}
			rd.registry_flush(&s.reg)
			// Zero post-conditions before destroy/shutdown.
			subs, inflight, live_t := rd.registry_pending(&s.reg)
			cleanup_check(subs == 0, "live subscriptions after cleanup", &violations)
			cleanup_check(inflight == 0, "inflight tickets after cleanup", &violations)
			cleanup_check(live_t == 0 && s.reg.live_tickets == 0, "live tickets after cleanup", &violations)
			cleanup_check(rd.registry_frames(&s.reg) == 0, "registry frames after cleanup", &violations)
			cleanup_check(s.reg.live_leases == 0, "live leases after cleanup", &violations)
			cleanup_check(!rd.registry_subscribed(&s.reg, s.token_reader), "reader still subscribed after cleanup", &violations)
			cleanup_check(!rd.registry_source_live(&s.reg, 1), "source 1 still live after cleanup", &violations)
			cleanup_check(!rd.registry_source_live(&s.reg, 2), "source 2 still live after cleanup", &violations)
			if s.cache_up {
				core := pc.cache_core(&s.cache)
				cleanup_check(pc.consumer_count(core) == 0, "cache consumers after cleanup", &violations)
				cleanup_check(pc.job_count(core) == 0, "cache jobs after cleanup", &violations)
				cleanup_check(pc.deferred_count(core) == 0, "cache deferrals after cleanup", &violations)
				cleanup_check(pc.pending_drop_count(core) == 0, "pending drops after cleanup", &violations)
				cleanup_check(pc.live_bytes(core) == 0, "resident bytes after cleanup", &violations)
				cleanup_check(pc.live_entries(core) == 0, "live entries after cleanup", &violations)
				cleanup_check(pc.cache_payloads(&s.cache) == 0, "cache payloads after cleanup", &violations)
				cleanup_check(pc.cache_uploads(&s.cache) == 0, "cache uploads after cleanup", &violations)
			}
			rd.registry_destroy(&s.reg)
			cleanup_check(s.reg.self == nil, "registry_destroy did not complete", &violations)
			s.reg_up = false
		}
		if s.cache_up {
			pc.cache_shutdown(&s.cache)
			s.cache_up = false
		}
	}
	if len(s.act.points) > 0 {
		delete(s.act.points)
	}
	delete(s.handles)
	delete(s.captures_all)
	delete(s.captures_gen)
	delete(s.shared.log)
	if violations > 0 && !failed {
		fmt.eprintln("catalog replay cleanup failed with", violations, "violation(s)")
		os.exit(3)
	}
	s^ = {}
}
negative_control :: proc() -> bool {
	s: State
	if !apply_init(&s, Action{op = "init"}) {
		cleanup(&s)
		return false
	}
	defer cleanup(&s)
	good := Expected{
		op = "init",
		res = ResD{frameslot = -1},
		view = ViewD{gen = 1, src = 1, card = 160, rstart = 0, rend = 12, visible = true, hasfocus = true, dirty = true, docid = 1, laydocid = -1},
		peer = PeerD{rdirty = true},
		frames = FramesD{slots = []SlotD{{}, {}}, issuance = 0},
		worker = WorkerD{entered = TaskD{key = KeyD{0, 0, 0}}},
	}
	// slots slice must be heap-free here: compare only reads it.
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	if !compare(&s, good, &diffs) || len(diffs) != 0 {
		return false
	}
	mk_tampered :: proc(base: Expected, which: int) -> Expected {
		t := base
		switch which {
		case 0: t.view.scroll = 1
		case 1: t.view.dirty = false
		case 2: t.counters.deliveries = 1
		case 3: t.cache.attempts = 1
		case 4: t.peer.rdirty = false
		case 5: t.view.gen = 2
		case 6: t.view.focus = 1
		case 7: t.res.out = 1
		case 8: t.worker.phase = 1
		}
		return t
	}
	for w in 0 ..< 9 {
		clear(&diffs)
		t := mk_tampered(good, w)
		if compare(&s, t, &diffs) || len(diffs) == 0 {
			return false
		}
	}
	return true
}
main :: proc() {
	if !negative_control() {
		fmt.eprintln("catalog replay: negative control failed to detect a tampered expected field")
		os.exit(2)
	}
	driver := q.Driver(State, Expected, Action){
		name = "catalog_view",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
	os.exit(q.run_cli(driver))
}
