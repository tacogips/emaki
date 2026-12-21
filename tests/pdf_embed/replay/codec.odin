#+build darwin
package main

// Decoders for the rows of odin/pdf_embed/embed.qnt. A row holds the variables `act`, `st`,
// `out`, `obs` and `fresh`. The action is the only part the driver applies. Everything else is
// expected state that is compared with what the public API reports and never copied back.
// Every record must have exactly the fields below, so a model change fails loudly here.

import "core:mem"
import q "../../../quint-odin"

SLOTS :: 2

ROW_FIELDS := []string{"act", "st", "out", "obs", "fresh"}
ACT_FIELDS := []string{"op", "slot", "rev", "ka", "kb", "n", "flag"}
ST_FIELDS := []string {
	"rev", "hostVisible", "released", "destroyed", "deny", "nextUid", "live", "total", "held", "slots", "frames",
}
TOK_FIELDS := []string{"uid", "igen"}
OUT_FIELDS := []string{"err", "fb", "consumed", "emitted", "capOut", "chose", "selId", "selSource", "selPage", "pending"}
OBS_FIELDS := []string{"valid", "page", "tool", "visible", "laid", "cap", "points", "hl", "canUp"}

Action :: struct {
	op:                  string,
	slot, rev, ka, kb, n: int,
	flag:                bool,
}

Tok_E :: struct {
	uid, igen: int,
}

// What the caller can observe of one slot through its held token.
Obs_E :: struct {
	valid:   bool,
	page:    int, // local to the range
	tool:    int,
	visible: bool,
	laid:    bool,
	cap:     bool,
	points:  int,
	hl:      int,
	can_up:  bool,
}

// The result of the last operation.
Out_E :: struct {
	err, fb, chose:                                    string,
	consumed:                                          bool,
	emitted, cap_out, sel_id, sel_source, sel_page, pending: int,
}

Expected :: struct {
	live, total, frames: int,
	held:                [SLOTS]Tok_E,
	out:                 Out_E,
	obs:                 [SLOTS]Obs_E,
	fresh:               []bool,
}

malformed :: proc(what: string) -> q.Decode_Error {
	return q.Decode_Fault{.Type_Mismatch, what, 0}
}

get_int :: proc(r: q.Record, name: string) -> (x: int, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return 0, q.in_field(e, name)
	}
	x, e = q.expect_int(v, int)
	if e != nil {
		return 0, q.in_field(e, name)
	}
	return x, nil
}

get_bool :: proc(r: q.Record, name: string) -> (x: bool, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return false, q.in_field(e, name)
	}
	x, e = q.expect_bool(v)
	if e != nil {
		return false, q.in_field(e, name)
	}
	return x, nil
}

get_str :: proc(r: q.Record, name: string) -> (x: string, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return "", q.in_field(e, name)
	}
	x, e = q.expect_string(v)
	if e != nil {
		return "", q.in_field(e, name)
	}
	return x, nil
}

get_record :: proc(r: q.Record, name: string, fields: []string) -> (rec: q.Record, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return nil, q.in_field(e, name)
	}
	rec, e = q.expect_record(v)
	if e != nil {
		return nil, q.in_field(e, name)
	}
	if e = q.require_exact_fields(rec, fields); e != nil {
		return nil, q.in_field(e, name)
	}
	return rec, nil
}

get_list :: proc(r: q.Record, name: string) -> (list: q.List, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return nil, q.in_field(e, name)
	}
	list, e = q.expect_list(v)
	if e != nil {
		return nil, q.in_field(e, name)
	}
	return list, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (act: Action, err: q.Decode_Error) {
	if err = q.require_exact_fields(row, ROW_FIELDS); err != nil {
		return
	}
	rec := get_record(row, "act", ACT_FIELDS) or_return
	act.op = get_str(rec, "op") or_return
	act.slot = get_int(rec, "slot") or_return
	act.rev = get_int(rec, "rev") or_return
	act.ka = get_int(rec, "ka") or_return
	act.kb = get_int(rec, "kb") or_return
	act.n = get_int(rec, "n") or_return
	act.flag = get_bool(rec, "flag") or_return
	return
}

decode_out :: proc(row: q.Record) -> (o: Out_E, err: q.Decode_Error) {
	rec := get_record(row, "out", OUT_FIELDS) or_return
	o.err = get_str(rec, "err") or_return
	o.fb = get_str(rec, "fb") or_return
	o.chose = get_str(rec, "chose") or_return
	o.consumed = get_bool(rec, "consumed") or_return
	o.emitted = get_int(rec, "emitted") or_return
	o.cap_out = get_int(rec, "capOut") or_return
	o.sel_id = get_int(rec, "selId") or_return
	o.sel_source = get_int(rec, "selSource") or_return
	o.sel_page = get_int(rec, "selPage") or_return
	o.pending = get_int(rec, "pending") or_return
	return
}

decode_obs :: proc(row: q.Record) -> (obs: [SLOTS]Obs_E, err: q.Decode_Error) {
	list := get_list(row, "obs") or_return
	if len(list) != SLOTS {
		return obs, q.in_field(malformed("expected one entry per slot"), "obs")
	}
	for item, i in list {
		v, e := q.expect_record(item)
		if e != nil {
			return obs, q.in_field(q.in_index(e, i), "obs")
		}
		if e = q.require_exact_fields(v, OBS_FIELDS); e != nil {
			return obs, q.in_field(q.in_index(e, i), "obs")
		}
		o: Obs_E
		o.valid = get_bool(v, "valid") or_return
		o.page = get_int(v, "page") or_return
		o.tool = get_int(v, "tool") or_return
		o.visible = get_bool(v, "visible") or_return
		o.laid = get_bool(v, "laid") or_return
		o.cap = get_bool(v, "cap") or_return
		o.points = get_int(v, "points") or_return
		o.hl = get_int(v, "hl") or_return
		o.can_up = get_bool(v, "canUp") or_return
		obs[i] = o
	}
	return
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (ex: Expected, err: q.Decode_Error) {
	if err = q.require_exact_fields(row, ROW_FIELDS); err != nil {
		return
	}
	st := get_record(row, "st", ST_FIELDS) or_return
	ex.live = get_int(st, "live") or_return
	ex.total = get_int(st, "total") or_return
	held := get_list(st, "held") or_return
	if len(held) != SLOTS {
		return ex, q.in_field(malformed("expected one token per slot"), "st/held")
	}
	for item, i in held {
		v, e := q.expect_record(item)
		if e != nil {
			return ex, q.in_field(q.in_index(e, i), "st/held")
		}
		if e = q.require_exact_fields(v, TOK_FIELDS); e != nil {
			return ex, q.in_field(q.in_index(e, i), "st/held")
		}
		ex.held[i].uid = get_int(v, "uid") or_return
		ex.held[i].igen = get_int(v, "igen") or_return
	}
	slots := get_list(st, "slots") or_return
	if len(slots) != SLOTS {
		return ex, q.in_field(malformed("expected two slots"), "st/slots")
	}
	frames := get_list(st, "frames") or_return
	ex.frames = len(frames)
	ex.out = decode_out(row) or_return
	ex.obs = decode_obs(row) or_return
	flags := get_list(row, "fresh") or_return
	ex.fresh = q.alloc_slice(bool, len(flags), a) or_return
	for item, i in flags {
		b, e := q.expect_bool(item)
		if e != nil {
			return ex, q.in_field(q.in_index(e, i), "fresh")
		}
		ex.fresh[i] = b
	}
	return
}
