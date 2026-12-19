package main

// Real Odin replay of odin/pdf_bridge/bridge.qnt ITF traces.
//
// Every trace drives the production decision core (odin/pdf_bridge/decision)
// and the real element_host registry behind it, with a controlled provider
// and counted fake upload/release. Inputs come only from op/inp; status,
// effects, drawn key, mounts (rows plus FIFO), cache charge, failed key and
// the cumulative ownership counters are observed from the production calls
// and compared with the trace. The last committed revision and cumulative
// counters are retained here across destruction, since destroy zeroes the
// decision owner. Nested faults are fired hook-free from the controlled
// allocator during a newer-revision staging sync: the nested production call
// returns Busy under the guard and the outer sync fails with Out_Of_Memory
// without committing.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import dec "../decision"
import eh "../../element_host"
import page "../../page"
import q "../../../vendor/raven/quint-odin"

PAY1 :: "s.pdf#pages=1-2"
PAY2 :: "s.pdf#pages=2-3"
ELEM_ID :: u64(7)

Key_Exp :: struct {
	rev, pay, idx, width: int,
}

State_Exp :: struct {
	live:     bool,
	shown:    bool,
	rev:      int,
	pay:      int,
	idx:      int,
	mounts:   []int,
	cached:   Key_Exp,
	bytes:    int,
	failed:   Key_Exp,
	reason:   string,
	attempts: int,
	hits:     int,
	acquired: int,
	dropped:  int,
	uploaded: int,
	freed:    int,
}

In_Exp :: struct {
	rev, pay, idx, width: int,
	fault:                string,
}

Out_Exp :: struct {
	post:    State_Exp,
	status:  string,
	effects: []string,
	drawn:   Key_Exp,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:  string,
	inp: In_Exp,
	out: Out_Exp,
}

VARS := []string{"op", "inp", "out"}
KEY_FIELDS := []string{"rev", "pay", "idx", "width"}
STATE_FIELDS := []string{"live", "shown", "rev", "pay", "idx", "mounts", "cached", "bytes", "failed", "reason", "attempts", "hits", "acquired", "dropped", "uploaded", "freed"}
IN_FIELDS := []string{"rev", "pay", "idx", "width", "fault"}
OUT_FIELDS := []string{"post", "status", "effects", "drawn"}

decode_key :: proc(v: q.Value) -> (k: Key_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, KEY_FIELDS) or_return
	k.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	k.pay = q.expect_int(q.field_value(rec, "pay"), int) or_return
	k.idx = q.expect_int(q.field_value(rec, "idx"), int) or_return
	k.width = q.expect_int(q.field_value(rec, "width"), int) or_return
	return k, nil
}

decode_state :: proc(v: q.Value, a: mem.Allocator) -> (r: State_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, STATE_FIELDS) or_return
	r.live = q.expect_bool(q.field_value(rec, "live")) or_return
	r.shown = q.expect_bool(q.field_value(rec, "shown")) or_return
	r.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	r.pay = q.expect_int(q.field_value(rec, "pay"), int) or_return
	r.idx = q.expect_int(q.field_value(rec, "idx"), int) or_return
	mlist := q.expect_set(q.field_value(rec, "mounts")) or_return
	r.mounts = q.alloc_slice(int, len(mlist), a) or_return
	for item, i in mlist {
		r.mounts[i] = q.expect_int(item, int) or_return
	}
	r.cached = decode_key(q.field_value(rec, "cached")) or_return
	r.bytes = q.expect_int(q.field_value(rec, "bytes"), int) or_return
	r.failed = decode_key(q.field_value(rec, "failed")) or_return
	r.reason = q.expect_string(q.field_value(rec, "reason")) or_return
	r.attempts = q.expect_int(q.field_value(rec, "attempts"), int) or_return
	r.hits = q.expect_int(q.field_value(rec, "hits"), int) or_return
	r.acquired = q.expect_int(q.field_value(rec, "acquired"), int) or_return
	r.dropped = q.expect_int(q.field_value(rec, "dropped"), int) or_return
	r.uploaded = q.expect_int(q.field_value(rec, "uploaded"), int) or_return
	r.freed = q.expect_int(q.field_value(rec, "freed"), int) or_return
	return r, nil
}

decode_in :: proc(v: q.Value) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	r.pay = q.expect_int(q.field_value(rec, "pay"), int) or_return
	r.idx = q.expect_int(q.field_value(rec, "idx"), int) or_return
	r.width = q.expect_int(q.field_value(rec, "width"), int) or_return
	r.fault = q.expect_string(q.field_value(rec, "fault")) or_return
	return r, nil
}

decode_out :: proc(v: q.Value, a: mem.Allocator) -> (r: Out_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, OUT_FIELDS) or_return
	r.post = decode_state(q.field_value(rec, "post"), a) or_return
	r.status = q.expect_string(q.field_value(rec, "status")) or_return
	elist := q.expect_list(q.field_value(rec, "effects")) or_return
	r.effects = q.alloc_slice(string, len(elist), a) or_return
	for item, i in elist {
		r.effects[i] = q.expect_string(item) or_return
	}
	r.drawn = decode_key(q.field_value(rec, "drawn")) or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	_ = a
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	r.out = decode_out(q.field_value(row, "out"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Controlled provider, upload and allocator

// Alias: the St.dec field would shadow the decision package in its type.
Dec_State :: dec.State

St :: struct {
	dec:      Dec_State,
	prov:     RProv,
	up:       RUp,
	ctl:      Alloc_Ctl,
	ready:    bool,
	op:       string,
	inp:      In_Exp,
	status:   string,
	drawn:    Key_Exp,
	effects:  [dynamic]string,
	obs_rev:  int,
	obs_shown: bool,
	obs_pay:  int,
	obs_idx:  int,
	obs_attempts: int,
	obs_hits: int,
	nested_status: string,
}

RProv :: struct {
	rec:      ^St,
	fault:    string,
	acquires: int,
	drops:    int,
	renders:  int,
}

RUp :: struct {
	rec:     ^St,
	alloc:   runtime.Allocator,
	fail:    bool,
	uploads: int,
	frees:   int,
	next:    int,
	cancel:  ^page.Cancel_Token,
}

Alloc_Ctl :: struct {
	backing:  runtime.Allocator,
	fail_next: bool,
	probe_armed: bool,
	probe_count: int,
	st:       ^St,
}

Doc :: struct {
	alloc: runtime.Allocator,
	prov:  ^RProv,
}

table: page.Page_Source_Table

effect :: proc(st: ^St, name: string) {
	append(&st.effects, name)
}

key_for :: proc(pay: int) -> eh.Key {
	switch pay {
	case 1:
		return eh.Key{id = ELEM_ID, kind = "pdf-book", payload = PAY1}
	case 2:
		return eh.Key{id = ELEM_ID, kind = "pdf-book", payload = PAY2}
	}
	return eh.Key{id = ELEM_ID, kind = "pdf-book", payload = ""}
}

pay_of :: proc(payload: string) -> int {
	if payload == PAY1 {
		return 1
	}
	if payload == PAY2 {
		return 2
	}
	return 0
}

status_name :: proc(e: dec.Error) -> string {
	#partial switch e {
	case .None: return "ok"
	case .Stale: return "stale"
	case .Busy: return "busy"
	case .Closed: return "closed"
	case .Cancelled: return "cancel"
	case .Limit: return "limit"
	case .Hidden: return "hidden"
	case .Out_Of_Memory: return "oom"
	case .Unavailable: return "unavailable"
	case .Backend: return "render"
	case .GPU: return "gpu"
	case .Invalid_Spec: return "invalid_spec"
	case .Invalid_Source: return "invalid_source"
	case .Out_Of_Range: return "out_of_range"
	case .Invalid: return "invalid"
	case .Overflow: return "overflow"
	case .Callback: return "callback"
	case .Missing: return "missing"
	case .Duplicate_Id: return "duplicate"
	}
	return "callback"
}

src_id :: proc(state: rawptr) -> u64 {
	return 5
}

src_count :: proc(state: rawptr) -> u32 {
	return 3
}

src_meta :: proc(state: rawptr, p: u32) -> (page.Page_Meta, bool) {
	return page.Page_Meta{width = 200, height = 300, kind = page.source_kind_pdf()}, true
}

src_text :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

src_regions :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

src_render :: proc(
	state: rawptr,
	p, w, h: u32,
	cancel: ^page.Cancel_Token,
	allocator: runtime.Allocator,
) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	prov := (^Doc)(state).prov
	effect(prov.rec, "render")
	prov.renders += 1
	if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	if prov.fault == "cancel" {
		if cancel != nil {
			page.cancel_token_cancel(cancel^)
		}
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	if prov.fault == "render" {
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	for i in 0 ..< len(bm.pixels) {
		bm.pixels[i] = 90
	}
	return bm, {}, .None
}

prov_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	prov := (^RProv)(user)
	st, merr := new(Doc, allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	st.alloc = allocator
	st.prov = prov
	effect(prov.rec, "acquire")
	prov.acquires += 1
	lease := eh.Lease{handle = st, source = page.Page_Source{state = st, table = &table}}
	if prov.fault == "acquire" {
		return lease, .Unavailable
	}
	return lease, .None
}

prov_drop :: proc(user: rawptr, handle: rawptr) {
	prov := (^RProv)(user)
	d := (^Doc)(handle)
	effect(prov.rec, "drop")
	prov.drops += 1
	free(d, d.alloc)
}

r_upload :: proc(user: rawptr, width, height: int, pixels: []u8) -> (rawptr, bool) {
	up := (^RUp)(user)
	effect(up.rec, "upload")
	if up.fail {
		return nil, false
	}
	tok := new(int, up.alloc)
	up.next += 1
	tok^ = up.next
	up.uploads += 1
	if up.cancel != nil {
		page.cancel_token_cancel(up.cancel^)
	}
	return rawptr(tok), true
}

r_release :: proc(user: rawptr, tex: rawptr) {
	up := (^RUp)(user)
	effect(up.rec, "free")
	up.frees += 1
	free((^int)(tex), up.alloc)
}

nested_probe_call :: proc(st: ^St) -> string {
	switch st.op {
	case "paint":
		d := dec.Demand{key = key_for(st.inp.pay), page = u64(st.inp.idx), width = st.inp.width, height = 1}
		return status_name(dec.paint(&st.dec, u64(st.inp.rev), d, nil).status)
	case "page":
		return status_name(dec.set_page(&st.dec, u64(st.inp.rev), key_for(st.inp.pay), u64(st.inp.idx)))
	case "report":
		keys := [1]eh.Key{key_for(st.inp.pay)}
		slice: []eh.Key = keys[:]
		if st.inp.pay == 0 {
			slice = nil
		}
		return status_name(dec.sync(&st.dec, u64(st.inp.rev), slice))
	}
	return status_name(dec.retry(&st.dec, u64(st.obs_rev), key_for(1)))
}

ctl_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	c := (^Alloc_Ctl)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size > 0 && c.probe_armed {
			c.probe_count += 1
			c.probe_armed = false
			c.st.nested_status = nested_probe_call(c.st)
			return nil, .Out_Of_Memory
		}
		if size > 0 && c.fail_next {
			c.fail_next = false
			return nil, .Out_Of_Memory
		}
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

steps: int

capture_obs :: proc(st: ^St, post: ^State_Exp) {
	post.live = dec.is_live(&st.dec)
	post.acquired = st.prov.acquires
	post.dropped = st.prov.drops
	post.uploaded = st.up.uploads
	post.freed = st.up.frees
	post.mounts = nil
	post.cached = {}
	post.bytes = 0
	post.failed = {}
	post.reason = ""
	if post.live {
		stats := dec.stats(&st.dec)
		st.obs_attempts = int(stats.attempts)
		st.obs_hits = int(stats.hits)
		rev, _ := dec.committed(&st.dec)
		post.rev = int(rev)
		st.obs_rev = post.rev
		st.obs_shown = dec.is_visible(&st.dec)
		post.shown = st.obs_shown
		if dec.row_count(&st.dec) > 0 {
			rv := dec.row_view(&st.dec, 0)
			post.pay = pay_of(rv.key.payload)
			post.idx = int(rv.page)
			st.obs_pay = post.pay
			st.obs_idx = post.idx
			if rv.has_tex {
				post.cached = Key_Exp{rev = int(rv.tex_rev), pay = post.pay, idx = int(rv.tex_page), width = rv.tex_width}
				post.bytes = int(rv.charge)
			}
			if rv.failed {
				post.failed = Key_Exp{rev = int(rv.failed_rev), pay = post.pay, idx = int(rv.failed_page), width = rv.failed_width}
				post.reason = status_name(rv.failed_err)
			}
		} else {
			post.pay = 0
			post.idx = 0
			st.obs_pay = 0
			st.obs_idx = 0
		}
		mounts, _ := make([dynamic]int, 0, 4, context.temp_allocator)
		if snap, serr := eh.inspect(&st.dec.reg, st.dec.host); serr == .None {
			for i in 0 ..< snap.rows_len {
				k, serial := eh.snapshot_row(snap, i)
				if serial != 0 {
					append(&mounts, pay_of(k.payload))
				}
			}
			for i in 0 ..< snap.fifo_len {
				k, serial := eh.snapshot_fifo(snap, i)
				if serial != 0 {
					append(&mounts, pay_of(k.payload))
				}
			}
		}
		post.mounts = mounts[:]
	} else {
		post.rev = st.obs_rev
		post.shown = false
		post.pay = 0
		post.idx = 0
		st.obs_shown = false
		st.obs_pay = 0
		st.obs_idx = 0
	}
	post.attempts = st.obs_attempts
	post.hits = st.obs_hits
}

apply_init :: proc(st: ^St, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	table = page.Page_Source_Table {
		source_id     = src_id,
		page_count    = src_count,
		page_meta     = src_meta,
		text_layer    = src_text,
		image_regions = src_regions,
		render        = src_render,
	}
	st.prov.rec = st
	st.up.rec = st
	st.up.alloc = context.allocator
	st.ctl.backing = context.allocator
	st.ctl.st = st
	provider := eh.Provider{user = &st.prov, acquire = prov_acquire, drop = prov_drop}
	limits := dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 8}
	if e := dec.init(&st.dec, provider, &st.up, r_upload, r_release, runtime.Allocator{ctl_proc, &st.ctl}, limits); e != .None {
		return false
	}
	st.ready = true
	keys := [1]eh.Key{key_for(1)}
	if e := dec.sync(&st.dec, 1, keys[:]); e != .None {
		return false
	}
	st.op = "init"
	st.inp = {}
	st.status = "init"
	st.drawn = {}
	clear(&st.effects)
	return true
}

apply_step :: proc(st: ^St, a: Action) -> bool {
	if !st.ready {
		return false
	}
	steps += 1
	clear(&st.effects)
	st.op = a.op
	st.inp = a.inp
	st.drawn = {}
	st.status = ""
	st.prov.fault = a.inp.fault
	st.up.fail = a.inp.fault == "upload"
	if a.inp.fault == "nested" && dec.is_live(&st.dec) {
		st.ctl.probe_armed = true
		st.ctl.probe_count = 0
		st.nested_status = ""
		vehicle := [1]eh.Key{key_for(1)}
		outer := dec.sync(&st.dec, u64(st.obs_rev) + 1, vehicle[:])
		st.ctl.probe_armed = false
		st.ctl.fail_next = false
		if st.ctl.probe_count != 1 || outer != .Out_Of_Memory {
			return false
		}
		st.status = st.nested_status
		return true
	}
	st.ctl.probe_armed = false
	switch a.op {
	case "close":
		st.status = status_name(dec.destroy(&st.dec))
	case "toggle":
		if dec.is_live(&st.dec) {
			st.status = status_name(dec.set_visible(&st.dec, u64(st.obs_rev), !dec.is_visible(&st.dec)))
		} else {
			st.status = status_name(dec.set_visible(&st.dec, u64(st.obs_rev), true))
		}
	case "report":
		pre_pay := st.obs_pay
		if a.inp.fault == "alloc" && (a.inp.pay != 0 || pre_pay != 0) {
			st.ctl.fail_next = true
		}
		keys := [1]eh.Key{key_for(a.inp.pay)}
		slice: []eh.Key = keys[:]
		if a.inp.pay == 0 {
			slice = nil
		}
		st.status = status_name(dec.sync(&st.dec, u64(a.inp.rev), slice))
		st.ctl.fail_next = false
	case "page":
		st.status = status_name(dec.set_page(&st.dec, u64(a.inp.rev), key_for(a.inp.pay), u64(a.inp.idx)))
	case "retry":
		st.status = status_name(dec.retry(&st.dec, u64(a.inp.rev), key_for(a.inp.pay)))
	case "paint":
		tok, tres := page.cancel_token_create(context.allocator)
		if tres != .None {
			return false
		}
		if a.inp.fault == "pre" {
			page.cancel_token_cancel(tok)
		}
		d := dec.Demand{key = key_for(a.inp.pay), page = u64(a.inp.idx), width = a.inp.width, height = 1}
		if a.inp.fault == "cancelUpload" {
			st.up.cancel = &tok
		}
		oc := dec.paint(&st.dec, u64(a.inp.rev), d, &tok)
		st.up.cancel = nil
		if a.inp.fault == "cancelDraw" && oc.authorized {
			page.cancel_token_cancel(tok)
		}
		selected := dec.authorize_draw(&st.dec, u64(a.inp.rev), d, oc, &tok)
		page.cancel_token_release(&tok)
		st.status = status_name(oc.status)
		if oc.authorized && !selected && dec.row_count(&st.dec) > 0 {
			st.status = status_name(dec.row_view(&st.dec, 0).last_err)
		}
		if selected {
			rv := dec.row_view(&st.dec, 0)
			effect(st, "emit")
			st.drawn = Key_Exp{rev = int(rv.tex_rev), pay = pay_of(rv.key.payload), idx = int(rv.tex_page), width = rv.tex_width}
		}
	case:
		return false
	}
	return true
}

compare_key :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, e, a: Key_Exp) -> bool {
	ok := q.check_field(diffs, fmt.tprintf("%s.rev", pfx), e.rev, a.rev)
	ok = q.check_field(diffs, fmt.tprintf("%s.pay", pfx), e.pay, a.pay) && ok
	ok = q.check_field(diffs, fmt.tprintf("%s.idx", pfx), e.idx, a.idx) && ok
	ok = q.check_field(diffs, fmt.tprintf("%s.width", pfx), e.width, a.width) && ok
	return ok
}

compare :: proc(st: ^St, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	post: State_Exp
	capture_obs(st, &post)
	ok := q.check_field(diffs, "op", e.op, st.op)
	ok = q.check_field(diffs, "inp.rev", e.inp.rev, st.inp.rev) && ok
	ok = q.check_field(diffs, "inp.pay", e.inp.pay, st.inp.pay) && ok
	ok = q.check_field(diffs, "inp.idx", e.inp.idx, st.inp.idx) && ok
	ok = q.check_field(diffs, "inp.width", e.inp.width, st.inp.width) && ok
	ok = q.check_field(diffs, "inp.fault", e.inp.fault, st.inp.fault) && ok
	ok = q.check_field(diffs, "out.status", e.out.status, st.status) && ok
	ok = q.check_list(diffs, "out.effects", e.out.effects, st.effects[:]) && ok
	ok = compare_key(diffs, "out.drawn", e.out.drawn, st.drawn) && ok
	p := e.out.post
	ok = q.check_field(diffs, "out.post.live", p.live, post.live) && ok
	ok = q.check_field(diffs, "out.post.shown", p.shown, post.shown) && ok
	ok = q.check_field(diffs, "out.post.rev", p.rev, post.rev) && ok
	ok = q.check_field(diffs, "out.post.pay", p.pay, post.pay) && ok
	ok = q.check_field(diffs, "out.post.idx", p.idx, post.idx) && ok
	ok = q.check_set(diffs, "out.post.mounts", p.mounts, post.mounts) && ok
	ok = compare_key(diffs, "out.post.cached", p.cached, post.cached) && ok
	ok = q.check_field(diffs, "out.post.bytes", p.bytes, post.bytes) && ok
	ok = compare_key(diffs, "out.post.failed", p.failed, post.failed) && ok
	ok = q.check_field(diffs, "out.post.reason", p.reason, post.reason) && ok
	ok = q.check_field(diffs, "out.post.attempts", p.attempts, post.attempts) && ok
	ok = q.check_field(diffs, "out.post.hits", p.hits, post.hits) && ok
	ok = q.check_field(diffs, "out.post.acquired", p.acquired, post.acquired) && ok
	ok = q.check_field(diffs, "out.post.dropped", p.dropped, post.dropped) && ok
	ok = q.check_field(diffs, "out.post.uploaded", p.uploaded, post.uploaded) && ok
	ok = q.check_field(diffs, "out.post.freed", p.freed, post.freed) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^St) {
	if st.ready && dec.is_live(&st.dec) {
		_ = dec.destroy(&st.dec)
	}
	delete(st.effects)
	st^ = {}
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", os.args[0])
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	driver := q.Driver(St, Expected, Action) {
		name            = "pdf_bridge",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	passed := 0
	code := 0
	for path in os.args[1:] {
		f: q.Failure
		if q.replay_file(driver, path, &f) {
			passed += 1
			continue
		}
		q.print_failure(f, os.args[0])
		q.destroy_failure(&f)
		code = 1
		break
	}
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		for _, entry in track.allocation_map {
			fmt.eprintfln("  leak %d bytes at %v", entry.size, entry.location)
		}
		os.exit(3)
	}
	if code == 0 {
		fmt.printfln("Replayed %d traces", passed)
	}
	os.exit(code)
}
