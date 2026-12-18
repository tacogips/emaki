#+build darwin
package main

// Real Odin replay of odin/video_host/host.qnt ITF traces against the
// production decisions.State machine (odin/video_host/decisions). Only the
// decoded action fields (op, serial, mismatch, good) reach the transition;
// every observable field of pre/post plus accepted/published is compared
// after initialization and after every step, including refusals.

import "core:mem"
import "core:os"
import d "../decisions"
import q "../../../vendor/raven/quint-odin"

Action :: struct {
	op:       string,
	serial:   int,
	mismatch: int,
	good:     bool,
}

Expected :: struct {
	pre, post:         d.State,
	accepted:          bool,
	published:         bool,
}

Actual :: struct {
	state:     d.State,
	pre:       d.State,
	accepted:  bool,
	published: bool,
}

FIELDS := []string{"pre", "post", "op", "serial", "mismatch", "good", "accepted", "published"}
STATE_FIELDS := []string{
	"phase", "serial", "seq", "submitted", "layout", "damage", "surface",
	"savedLayout", "savedDamage", "savedSurface", "closing", "veto", "pinned",
	"token", "releases", "creates", "outcome",
}

decode_state :: proc(value: q.Value) -> (s: d.State, err: q.Decode_Error) {
	record := q.expect_record(value) or_return
	q.require_exact_fields(record, STATE_FIELDS) or_return
	s.phase = q.expect_int(q.field_value(record, "phase"), int) or_return
	s.serial = q.expect_int(q.field_value(record, "serial"), int) or_return
	s.seq = q.expect_int(q.field_value(record, "seq"), int) or_return
	s.submitted = q.expect_int(q.field_value(record, "submitted"), int) or_return
	s.layout = q.expect_int(q.field_value(record, "layout"), int) or_return
	s.damage = q.expect_int(q.field_value(record, "damage"), int) or_return
	s.surface = q.expect_int(q.field_value(record, "surface"), int) or_return
	s.saved_layout = q.expect_int(q.field_value(record, "savedLayout"), int) or_return
	s.saved_damage = q.expect_int(q.field_value(record, "savedDamage"), int) or_return
	s.saved_surface = q.expect_int(q.field_value(record, "savedSurface"), int) or_return
	s.closing = q.expect_bool(q.field_value(record, "closing")) or_return
	s.veto = q.expect_bool(q.field_value(record, "veto")) or_return
	s.pinned = q.expect_bool(q.field_value(record, "pinned")) or_return
	s.token = q.expect_bool(q.field_value(record, "token")) or_return
	s.releases = q.expect_int(q.field_value(record, "releases"), int) or_return
	s.creates = q.expect_int(q.field_value(record, "creates"), int) or_return
	s.outcome = q.expect_int(q.field_value(record, "outcome"), int) or_return
	return
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, FIELDS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.serial = q.expect_int(q.field_value(row, "serial"), int) or_return
	r.mismatch = q.expect_int(q.field_value(row, "mismatch"), int) or_return
	r.good = q.expect_bool(q.field_value(row, "good")) or_return
	return
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, FIELDS) or_return
	e.pre = decode_state(q.field_value(row, "pre")) or_return
	e.post = decode_state(q.field_value(row, "post")) or_return
	e.accepted = q.expect_bool(q.field_value(row, "accepted")) or_return
	e.published = q.expect_bool(q.field_value(row, "published")) or_return
	return
}

begin :: proc(s: ^Actual, a: Action) -> bool {
	if a.op != "init" || a.serial != 0 || a.mismatch != 0 || !a.good {
		return false
	}
	s^ = {state = d.initial_state(), pre = d.initial_state(), accepted = true, published = false}
	return true
}

step :: proc(s: ^Actual, a: Action) -> bool {
	op, ok := d.op_from_string(a.op)
	if !ok {
		return false
	}
	s.pre = s.state
	s.accepted, s.published = d.apply_event(&s.state, op, a.serial, a.mismatch, a.good)
	return true
}

compare :: proc(s: ^Actual, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "accepted", e.accepted, s.accepted)
	ok = q.check_field(diffs, "published", e.published, s.published) && ok
	ok = q.check_field(diffs, "pre", e.pre, s.pre) && ok
	ok = q.check_field(diffs, "post", e.post, s.state) && ok
	return ok
}

name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^Actual) {
	s^ = {}
}

main :: proc() {
	driver := q.Driver(Actual, Expected, Action){
		name           = "video_host",
		decode_action  = decode_action,
		decode_expected = decode_expected,
		apply_init     = begin,
		apply_step     = step,
		compare        = compare,
		action_name    = name,
		cleanup        = cleanup,
	}
	os.exit(q.run_cli(driver))
}
