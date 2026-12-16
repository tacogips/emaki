package main

// The event driver supplies only external observations to the decisions.
// No expected state or effect is used to advance the replay.
import "core:mem"
import "core:os"
import d ".."
import q "../../../../vendor/raven/quint-odin"

Input :: struct {op: string, arg: int}
Snapshot :: struct {
	first, second, a, b, cursor, stage, cmd, hold: int,
	token, retired, sticky, rejectRelease: bool,
	terminal, damage, layout: int,
	authority, exhausted: bool,
	imports, releases, retains, drops: int,
	published: bool,
}
Row :: struct {
	pre, post: Snapshot,
	allowCommit, abortFrame, completeFrame, writeAllowed, publish: bool,
}
Actual :: struct {
	row: Row,
	command: d.Disposition_State,
}

FIELDS := []string{"op","arg","pre","post","allowCommit","abortFrame","completeFrame","writeAllowed","publish"}
STATE := []string{"first","second","a","b","cursor","stage","cmd","hold","token","retired","sticky","rejectRelease",
                  "terminal","damage","layout","authority","exhausted","imports","releases","retains","drops","published"}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (item: Input, err: q.Decode_Error) {
	q.require_exact_fields(row, FIELDS) or_return
	item.op = q.expect_string(q.field_value(row, "op")) or_return
	item.arg = q.expect_int(q.field_value(row, "arg"), int) or_return
	return
}

decode :: proc(value: q.Value) -> (s: Snapshot, err: q.Decode_Error) {
	r := q.expect_record(value) or_return
	q.require_exact_fields(r, STATE) or_return
	s.first = q.expect_int(q.field_value(r, "first"), int) or_return
	s.second = q.expect_int(q.field_value(r, "second"), int) or_return
	s.a = q.expect_int(q.field_value(r, "a"), int) or_return
	s.b = q.expect_int(q.field_value(r, "b"), int) or_return
	s.cursor = q.expect_int(q.field_value(r, "cursor"), int) or_return
	s.stage = q.expect_int(q.field_value(r, "stage"), int) or_return
	s.cmd = q.expect_int(q.field_value(r, "cmd"), int) or_return
	s.hold = q.expect_int(q.field_value(r, "hold"), int) or_return
	s.terminal = q.expect_int(q.field_value(r, "terminal"), int) or_return
	s.damage = q.expect_int(q.field_value(r, "damage"), int) or_return
	s.layout = q.expect_int(q.field_value(r, "layout"), int) or_return
	s.imports = q.expect_int(q.field_value(r, "imports"), int) or_return
	s.releases = q.expect_int(q.field_value(r, "releases"), int) or_return
	s.retains = q.expect_int(q.field_value(r, "retains"), int) or_return
	s.drops = q.expect_int(q.field_value(r, "drops"), int) or_return
	s.token = q.expect_bool(q.field_value(r, "token")) or_return
	s.retired = q.expect_bool(q.field_value(r, "retired")) or_return
	s.sticky = q.expect_bool(q.field_value(r, "sticky")) or_return
	s.rejectRelease = q.expect_bool(q.field_value(r, "rejectRelease")) or_return
	s.authority = q.expect_bool(q.field_value(r, "authority")) or_return
	s.exhausted = q.expect_bool(q.field_value(r, "exhausted")) or_return
	s.published = q.expect_bool(q.field_value(r, "published")) or_return
	return
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (out: Row, err: q.Decode_Error) {
	out.pre = decode(q.field_value(row, "pre")) or_return
	out.post = decode(q.field_value(row, "post")) or_return
	out.allowCommit = q.expect_bool(q.field_value(row, "allowCommit")) or_return
	out.abortFrame = q.expect_bool(q.field_value(row, "abortFrame")) or_return
	out.completeFrame = q.expect_bool(q.field_value(row, "completeFrame")) or_return
	out.writeAllowed = q.expect_bool(q.field_value(row, "writeAllowed")) or_return
	out.publish = q.expect_bool(q.field_value(row, "publish")) or_return
	return
}

begin :: proc(s: ^Actual, input: Input) -> bool {
	s^ = {}
	s.row.post = {first=-1, second=-1, damage=1, layout=1, authority=true}
	s.row.pre = s.row.post
	return input.op == "init" && input.arg == 0
}

entry :: proc(tag: int, current: bool) -> d.Publication_Entry {
	return {tag == 2 || tag >= 4, tag >= 4, tag == 4, current}
}

step :: proc(s: ^Actual, input: Input) -> bool {
	i := input.arg
	if i < 0 || i > 2 {return false}
	r := &s.row
	r^ = {pre=r.post, post=r.post}
	v, c := &r.post, &s.command
	defer {
		v.cmd, v.hold, v.token = int(c.phase), int(c.hold), c.token
		v.sticky, v.retired, v.rejectRelease = c.sticky_failure, c.painter_retired, c.retirement_failed
	}
	current := v.authority && v.layout == 1 && v.damage == 1
	recording := c.phase == .Recording
	submitted := c.phase == .Submitted_With_Token || c.phase == .Submitted_No_Token
	t := &v.a if i == 0 else &v.b
	switch input.op {
	case "show":
		if !v.published {v.damage += 1}
	case "replace":
		if !v.published {v.layout += 1}
	case "revoke":
		if !v.published {v.authority = false}
	case "exhaust":
		if recording && v.stage == 0 {v.exhausted = true}
	case "import":
		if !recording || v.stage != 0 || !current || v.exhausted || v.first == i || v.imports >= 2 {return true}
		if v.imports == 0 {v.a, v.first = 1, i}
		else {v.b, v.second = 1, i}
		v.imports += 1
	case "open":
		if recording && v.stage == 0 {v.stage = 1 if i == 0 else 3}
	case "draw":
		if !recording || v.stage != 1 || v.cursor >= v.imports {return true}
		if i == 2 {v.stage = 3; return true}
		if d.draw_bound(i == 1, true) {
			if v.cursor == 0 {v.a = 2} else {v.b = 2}
			v.retains += 1
		}
		v.cursor += 1
	case "close":
		if recording && v.stage == 1 {v.stage = 2 if i == 0 && v.cursor == v.imports else 3}
	case "cancel":
		if !recording || v.stage < 2 || t^ != 1 {return true}
		if i == 2 {v.stage = 3; return true}
		t^ = 3
		v.releases += 1
	case "authorize":
		if !recording || v.stage != 2 || v.a == 1 || v.b == 1 || !d.command_matches(1, uintptr(i)) {return true}
		if !current {v.stage = 3; return true}
		r.allowCommit = d.disposition_step(c, .Authorize)
	case "discard":
		if v.stage >= 2 && d.disposition_step(c, .Discard_Proof) {
			r.abortFrame = d.release_effect(c^, false) == .Abort
			if r.abortFrame {return d.disposition_step(c, .Discard_Retired)}
		}
	case "drop":
		if c.phase == .Discarded && i < 2 && (t^ == 1 || t^ == 2) {
			if t^ == 2 {v.drops += 1; t^ = 6}
			else {t^ = 3}
			v.releases += 1
		}
	case "submit":
		action := d.Disposition_Action.Submit_Transferred if i == 0 else d.Disposition_Action.Submit_Transfer_Failed
		if d.disposition_step(c, action) {r.abortFrame = d.release_effect(c^, false) == .Abort}
	case "terminal":
		if !submitted || v.terminal != 0 {return true}
		v.terminal = 1 if i == 0 else 2
		effect := d.release_effect(c^, true)
		r.completeFrame = effect == .Complete
		if i == 2 && effect == .Release_Terminal {
			v.terminal = 1
			return d.disposition_step(c, .Terminal_Retirement_Failed)
		}
		if effect == .Complete || effect == .Release_Terminal {return d.disposition_step(c, .Terminal_Retired)}
	case "poll", "gpuError":
		if i < 2 && t^ == 2 && (submitted || c.phase == .Terminal) {
			t^ = 4 if input.op == "poll" else 5
			v.drops += 1
			v.releases += 1
		}
	case "write": r.writeAllowed = c.hold == .None
	case "timeout":
	case "publish":
		if v.published {return true}
		host := v.authority && v.layout == 1
		r.publish = d.publication_allowed({v.stage == 2 && !c.sticky_failure,
			v.terminal == 1, c.painter_retired, v.imports == v.releases, host,
			1, u64(v.damage), {entry(v.a, host), entry(v.b, host)}})
		if r.publish {v.published = true}
	case: return false
	}
	return true
}

compare :: proc(s: ^Actual, e: Row, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "pre", e.pre, s.row.pre) && ok
	ok = q.check_field(diffs, "post", e.post, s.row.post) && ok
	ok = q.check_field(diffs, "entry[0].phase", e.post.a, s.row.post.a) && ok
	ok = q.check_field(diffs, "entry[1].phase", e.post.b, s.row.post.b) && ok
	ok = q.check_field(diffs, "allowCommit", e.allowCommit, s.row.allowCommit) && ok
	ok = q.check_field(diffs, "abortFrame", e.abortFrame, s.row.abortFrame) && ok
	ok = q.check_field(diffs, "completeFrame", e.completeFrame, s.row.completeFrame) && ok
	ok = q.check_field(diffs, "writeAllowed", e.writeAllowed, s.row.writeAllowed) && ok
	ok = q.check_field(diffs, "publish", e.publish, s.row.publish) && ok
	return ok
}

name :: proc(i: Input) -> string {return i.op}
cleanup :: proc(s: ^Actual) {s^ = {}}

main :: proc() {
	driver := q.Driver(Actual, Row, Input){
		name="video_ownership", decode_action=decode_action, decode_expected=decode_expected,
		apply_init=begin, apply_step=step, compare=compare, action_name=name, cleanup=cleanup,
	}
	os.exit(q.run_cli(driver))
}
