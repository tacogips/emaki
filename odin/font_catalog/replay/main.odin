package main

// Independent replay of odin/font_catalog/resolve.qnt ITF traces against the
// production catalog. Only op/source/query drive the actual state; every
// model field (including the before* witnesses) is compared afterwards.
// Drops are observed from the retiring publication's own allocator batch:
// after a successful replace the live blocks are tagged with the new
// generation, and a drop is counted when a tagged batch's last free lands.
// Scratch (parser) allocations use a different allocator, and aborted
// batches are never tagged, so neither counts.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import fc ".."
import t "../../typography"
import q "../../../vendor/raven/quint-odin"

A :: runtime.Allocator

// ---------------------------------------------------------------------------
// Allocator tagging (publication batches) and first-failure injection.

Batch_Tally :: struct {
	backing:   A,
	live:      map[rawptr]int, // allocation -> batch generation (0 = untagged)
	remaining: map[int]int,
	drops:     int,
}

tally_init :: proc(tally: ^Batch_Tally) {
	tally.backing = context.allocator
	tally.live = make(map[rawptr]int, 64, context.allocator)
	tally.remaining = make(map[int]int, 64, context.allocator)
}

tally_destroy :: proc(tally: ^Batch_Tally) {
	delete(tally.live)
	delete(tally.remaining)
}

tally_allocator :: proc(tally: ^Batch_Tally) -> A {
	return A{tally_proc, tally}
}

tally_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	tally := (^Batch_Tally)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		out, err := tally.backing.procedure(tally.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && size > 0 {
			tally.live[raw_data(out)] = 0
		}
		return out, err
	case .Free:
		if old_memory != nil {
			if batch := tally.live[old_memory]; batch != 0 {
				tally.remaining[batch] -= 1
				if tally.remaining[batch] == 0 {
					tally.drops += 1
				}
			}
			delete_key(&tally.live, old_memory)
		}
		return tally.backing.procedure(tally.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		out, err := tally.backing.procedure(tally.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			batch := tally.live[old_memory]
			delete_key(&tally.live, old_memory)
			tally.live[raw_data(out)] = batch
		}
		return out, err
	case .Free_All, .Query_Features, .Query_Info:
		return tally.backing.procedure(tally.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

// Tag every live untagged block as the publication of `generation`.
tag_publication :: proc(tally: ^Batch_Tally, generation: int) {
	keys: [256]rawptr
	count := 0
	for ptr, batch in tally.live {
		if batch == 0 && count < len(keys) {
			keys[count] = ptr
			count += 1
		}
	}
	for i in 0 ..< count {
		tally.live[keys[i]] = generation
	}
	if count > 0 {
		tally.remaining[generation] = count
	}
}

Fail_First :: struct {
	backing: A,
	fired:   bool,
}

fail_first_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	state := (^Fail_First)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if !state.fired {
			state.fired = true
			return nil, .Out_Of_Memory
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Actual state in the model's terms.

State :: struct {
	cat:         fc.Catalog,
	tally:       Batch_Tally,
	fail_first:  Fail_First,
	ticket:      fc.Selection,
	has_ticket:  bool,
	saved:       int,
	saved_query: int,
	result:      int,
	status:      string, // literal: ok, oom, invalid, stale, bad
	op:          string,
	source:      int,
	query:       int,
	pre_active:  int,
	pre_epoch:   int,
	pre_drops:   int,
	pre_ticket:  int,
	pre_saved:   int,
	pre_query:   int,
}

QUERIES := [4]string{"system-ui, Menlo", "Missing, Menlo", "monospace, Georgia", "serif, Menlo"}

observe_active :: proc(s: ^State) -> int {
	if !fc.snapshot(&s.cat).ready {
		return 0
	}
	_, menlo, _ := fc.lookup(&s.cat, "Menlo")
	_, georgia, _ := fc.lookup(&s.cat, "Georgia")
	if menlo && georgia {
		return 3
	}
	if menlo {
		return 1
	}
	if georgia {
		return 2
	}
	return -99
}

choice_of :: proc(name: string) -> int {
	switch name {
	case "":
		return 0
	case "Menlo":
		return 1
	case "Georgia":
		return 2
	}
	return -99
}

status_of :: proc(err: fc.Error) -> string {
	switch err {
	case .None:
		return "ok"
	case .Out_Of_Memory:
		return "oom"
	case .Invalid_Data:
		return "invalid"
	case .Stale:
		return "stale"
	case .Invalid_Utf8, .Overflow, .Native:
		// The model rejects any outcome outside ok/oom/invalid/stale.
		return "bad"
	}
	return "bad"
}

ticket_code :: proc(s: ^State) -> int {
	return int(s.ticket.generation) if s.has_ticket else 0
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.source != 0 || a.query != 0 {
		return false
	}
	s^ = {}
	tally_init(&s.tally)
	s.saved = -1
	s.saved_query = 0
	s.result = -1
	s.status = "ok"
	s.op = "init"
	s.source = 0
	s.query = 0
	s.pre_active = 0
	s.pre_epoch = 0
	s.pre_drops = 0
	s.pre_ticket = 0
	s.pre_saved = -1
	s.pre_query = 0
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if a.op == "init" || a.source < 1 || a.source > 3 || a.query < 0 || a.query > 3 {
		return false
	}
	switch a.op {
	case "replace", "destroy", "select", "read", "fail":
	case:
		return false
	}
	// Actual pre-state witnesses, recorded before dispatch.
	s.pre_active = observe_active(s)
	s.pre_epoch = int(fc.snapshot(&s.cat).generation)
	s.pre_drops = s.tally.drops
	s.pre_ticket = ticket_code(s)
	s.pre_saved = s.saved
	s.pre_query = s.saved_query
	s.op = a.op
	s.source = a.source
	s.query = a.query
	s.result = -1
	s.status = "ok"
	switch a.op {
	case "replace", "fail":
		names_buf: [3]string
		n := 0
		if a.source == 1 || a.source == 3 {
			names_buf[n] = "Menlo"
			n += 1
		}
		if a.source == 2 || a.source == 3 {
			names_buf[n] = "Georgia"
			n += 1
		}
		alloc := tally_allocator(&s.tally)
		if a.op == "fail" {
			// Kept in State (not a stack local): replace stores the
			// allocator it was handed, so its data must outlive the call.
			s.fail_first = Fail_First{backing = alloc}
			alloc = A{fail_first_proc, &s.fail_first}
			err := fc.replace(&s.cat, names_buf[:n], alloc)
			s.status = status_of(err)
		} else {
			err := fc.replace(&s.cat, names_buf[:n], alloc)
			s.status = status_of(err)
			if err == .None {
				tag_publication(&s.tally, int(fc.snapshot(&s.cat).generation))
			}
		}
	case "destroy":
		fc.destroy(&s.cat)
	case "select":
		spec := t.Text_Style_Spec{size = 16, weight = 400, line_height = 20}
		spec.family = t.Font_Slot{kind = .Named, name = QUERIES[a.query]}
		sel, err := fc.resolve(&s.cat, spec, {}, context.allocator)
		s.status = status_of(err)
		if err == .None {
			name, rerr := fc.read(&s.cat, sel)
			if rerr != .None {
				s.status = status_of(rerr)
			} else {
				s.ticket = sel
				s.has_ticket = true
				s.saved = choice_of(name)
				s.saved_query = a.query
				s.result = s.saved
				s.status = "ok"
			}
		}
	case "read":
		sel := s.ticket if s.has_ticket else fc.Selection{}
		name, err := fc.read(&s.cat, sel)
		s.status = status_of(err)
		if err == .None {
			s.result = choice_of(name)
			s.status = "ok"
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Decoding and comparison.

Action :: struct {
	op:     string,
	source: int,
	query:  int,
}

Expected :: struct {
	op:           string,
	source:       int,
	query:        int,
	active:       int,
	epoch:        int,
	drops:        int,
	ticket:       int,
	saved:        int,
	saved_query:  int,
	result:       int,
	status:       string,
	before_active: int,
	before_epoch:  int,
	before_drops:  int,
	before_ticket: int,
	before_saved:  int,
	before_query:  int,
}

VARS := []string {
	"op", "source", "query", "active", "epoch", "drops", "ticket", "saved",
	"savedQuery", "result", "status", "beforeActive", "beforeEpoch", "beforeDrops",
	"beforeTicket", "beforeSaved", "beforeQuery",
}

decode_action :: proc(row: q.Record, a: runtime.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	op := q.expect_string(q.field_value(row, "op")) or_return
	names :: [?]string{"init", "replace", "destroy", "select", "read", "fail"}
	for literal in names {
		if op == literal {
			r.op = literal
			break
		}
	}
	r.source = q.expect_int(q.field_value(row, "source"), int) or_return
	r.query = q.expect_int(q.field_value(row, "query"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: runtime.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
		return q.expect_int(q.field_value(rec, name), int)
	}
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.source = int_field(row, "source") or_return
	r.query = int_field(row, "query") or_return
	r.active = int_field(row, "active") or_return
	r.epoch = int_field(row, "epoch") or_return
	r.drops = int_field(row, "drops") or_return
	r.ticket = int_field(row, "ticket") or_return
	r.saved = int_field(row, "saved") or_return
	r.saved_query = int_field(row, "savedQuery") or_return
	r.result = int_field(row, "result") or_return
	r.status = q.expect_string(q.field_value(row, "status")) or_return
	r.before_active = int_field(row, "beforeActive") or_return
	r.before_epoch = int_field(row, "beforeEpoch") or_return
	r.before_drops = int_field(row, "beforeDrops") or_return
	r.before_ticket = int_field(row, "beforeTicket") or_return
	r.before_saved = int_field(row, "beforeSaved") or_return
	r.before_query = int_field(row, "beforeQuery") or_return
	return r, nil
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "source", e.source, s.source) && ok
	ok = q.check_field(diffs, "query", e.query, s.query) && ok
	ok = q.check_field(diffs, "active", e.active, observe_active(s)) && ok
	ok = q.check_field(diffs, "epoch", e.epoch, int(fc.snapshot(&s.cat).generation)) && ok
	ok = q.check_field(diffs, "drops", e.drops, s.tally.drops) && ok
	ok = q.check_field(diffs, "ticket", e.ticket, ticket_code(s)) && ok
	ok = q.check_field(diffs, "saved", e.saved, s.saved) && ok
	ok = q.check_field(diffs, "savedQuery", e.saved_query, s.saved_query) && ok
	ok = q.check_field(diffs, "result", e.result, s.result) && ok
	ok = q.check_field(diffs, "status", e.status, s.status) && ok
	ok = q.check_field(diffs, "beforeActive", e.before_active, s.pre_active) && ok
	ok = q.check_field(diffs, "beforeEpoch", e.before_epoch, s.pre_epoch) && ok
	ok = q.check_field(diffs, "beforeDrops", e.before_drops, s.pre_drops) && ok
	ok = q.check_field(diffs, "beforeTicket", e.before_ticket, s.pre_ticket) && ok
	ok = q.check_field(diffs, "beforeSaved", e.before_saved, s.pre_saved) && ok
	ok = q.check_field(diffs, "beforeQuery", e.before_query, s.pre_query) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	fc.destroy(&s.cat)
	tally_destroy(&s.tally)
	s^ = {}
}

main :: proc() {
	// Own CLI loop (not q.run_cli): the verify gate requires the exact
	// summary line "Replayed N traces", while run_cli appends its own
	// suffix. Tracking-allocator leak/bad-free checks mirror run_cli.
	if len(os.args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", os.args[0])
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)

	driver := q.Driver(State, Expected, Action) {
		name            = "resolve",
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
		os.exit(3)
	}
	if code == 0 {
		fmt.printfln("Replayed %d traces", passed)
	}
	os.exit(code)
}

