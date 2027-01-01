#+build darwin
package main

import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"

import r ".."
import q "../../../vendor/raven/quint-odin"

Action :: struct {op: string, who, arg: int}
Row :: struct {body, lease, stamp: int}
Proc :: struct {
	live, failed: bool,
	lease, buf, stored, done, ref, stamp, job, target: int,
	want, want_body, want_stamp: int,
	compared: bool,
}
Expected :: struct {
	procs: [2]Proc,
	rows: [8]Row,
	owed: [8]bool,
	lock, next_body, next_lease, next_name, next_stamp: int,
	foreign_change, bad_offer, silent_end, overwritten: bool,
}
Process :: struct {
	state: Proc,
	store: r.Store,
	ref, wanted: r.Ref,
	publication: r.Publication,
}
State :: struct {
	root: string,
	allocator: mem.Allocator,
	processes: [2]Process,
	names: [8][40]u8,
	stamps: [32]r.Digest,
	leases: [8][8]u8,
	next_body, next_lease, next_name, next_stamp: int,
	lock: int,
	key: r.Key,
	owed: [8]bool,
	foreign_change, bad_offer, silent_end, overwritten: bool,
	observer: r.Store,
}

decode_action :: proc(row: q.Record, allocator: mem.Allocator) -> (a: Action, err: q.Decode_Error) {
	a.op = q.expect_string(q.field_value(row, "op")) or_return
	a.who = q.expect_int(q.field_value(row, "who"), int) or_return
	a.arg = q.expect_int(q.field_value(row, "arg"), int) or_return
	return
}

number :: proc(row: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(row, name), int)
}

decode_expected :: proc(row: q.Record, allocator: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	st := q.expect_record(q.field_value(row, "st")) or_return
	e.lock = number(st, "lock") or_return
	e.next_body = number(st, "nextBody") or_return
	e.next_lease = number(st, "nextLease") or_return
	e.next_name = number(st, "nextName") or_return
	e.next_stamp = number(st, "nextStamp") or_return
	e.foreign_change = q.expect_bool(q.field_value(st, "foreign")) or_return
	e.bad_offer = q.expect_bool(q.field_value(st, "badOffer")) or_return
	e.overwritten = q.expect_bool(q.field_value(st, "overwritten")) or_return
	e.silent_end = q.expect_bool(q.field_value(st, "silentEnd")) or_return

	rows := q.expect_map(q.field_value(st, "recs")) or_return
	for entry in rows {
		i := q.expect_int(entry.key, int) or_return
		if i < 1 || i >= len(e.rows) do return {}, q.Decode_Fault{kind = .Overflow}
		rec := q.expect_record(entry.value) or_return
		e.rows[i].body = number(rec, "body") or_return
		e.rows[i].lease = number(rec, "lease") or_return
		e.rows[i].stamp = number(rec, "stamp") or_return
	}
	procs := q.expect_map(q.field_value(st, "procs")) or_return
	for entry in procs {
		i := q.expect_int(entry.key, int) or_return
		if i < 1 || i > len(e.procs) do return {}, q.Decode_Fault{kind = .Overflow}
		p := &e.procs[i - 1]
		rec := q.expect_record(entry.value) or_return
		p.live = q.expect_bool(q.field_value(rec, "live")) or_return
		p.failed = q.expect_bool(q.field_value(rec, "failed")) or_return
		p.lease = number(rec, "lease") or_return
		p.buf = number(rec, "buf") or_return
		p.stored = number(rec, "stored") or_return
		p.done = number(rec, "done") or_return
		p.ref = number(rec, "ref") or_return
		p.stamp = number(rec, "stamp") or_return
		p.job = number(rec, "job") or_return
		p.target = number(rec, "target") or_return
		p.want = number(rec, "want") or_return
		p.want_body = number(rec, "wantBody") or_return
		p.want_stamp = number(rec, "wantStamp") or_return
		phase := q.expect_string(q.field_value(rec, "phase")) or_return
		p.compared = phase == "compared"
	}
	owed := q.expect_set(q.field_value(st, "owed")) or_return
	for value in owed {
		i := q.expect_int(value, int) or_return
		if i < 1 || i >= len(e.owed) do return {}, q.Decode_Fault{kind = .Overflow}
		e.owed[i] = true
	}
	return
}

cleanup :: proc(s: ^State) {
	for &p in s.processes do r.abandon(&p.store)
	r.close(&s.observer)
	if s.root != "" {
		_ = os.remove_all(s.root)
		delete(s.root, s.allocator)
	}
	s^ = {}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a != (Action{"init", 0, 0}) do return false
	raven := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if raven == "" do raven = os.get_env("RAVEN_OUTPUT_DIR", context.temp_allocator)
	if raven == "" {
		for arg in os.args[1:] {
			if strings.has_suffix(arg, ".itf.json") {
				raven, _ = os.split_path(arg)
				break
			}
		}
	}
	if raven == "" do return false
	s.allocator = context.allocator
	root, err := os.make_directory_temp(raven, "recovery-replay-XXXXXX", s.allocator)
	if err != nil do return false
	s.root = root
	s.key = {"text", r.digest("replay"), false}
	s.next_body, s.next_lease, s.next_name, s.next_stamp = 2, 3, 2, 2
	s.owed[1] = true
	seed: r.Store
	if r.open(&seed, s.root, "records") != .None do return false
	defer r.close(&seed)
	s.leases[0] = seed.lease
	ref: r.Ref
	if r.keep(&seed, s.key, {committed = "1", generation = 1}, &ref) != .None do return false
	s.names[1], s.stamps[1] = ref.name, ref.stamp
	for &p, i in s.processes {
		if r.open(&p.store, s.root, "records") != .None do return false
		s.leases[i + 1] = p.store.lease
		p.state = {live = true, lease = i + 1}
	}
	return r.open(&s.observer, s.root, "records") == .None
}

name_index :: proc(s: ^State, name: [40]u8) -> int {
	for i in 1..<s.next_name {
		if s.names[i] == name do return i
	}
	return 0
}

stamp_index :: proc(s: ^State, stamp: r.Digest) -> int {
	for i in 1..<s.next_stamp {
		if s.stamps[i] == stamp do return i
	}
	return 0
}

record_body :: proc(s: ^State, filename: [40]u8) -> int {
	name := filename
	if name[0] == 0 do return 0
	path := fmt.tprintf("%s/records/%s", s.root, string(name[:37]))
	bytes, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil do return 0
	_, line, rest := strings.partition(string(bytes), "\n")
	_, sep, body := strings.partition(rest, "\n")
	if line == "" || sep == "" do return -1
	number, ok := strconv.parse_int(body)
	return number if ok else -1
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if a.who < 1 || a.who > len(s.processes) do return false
	p := &s.processes[a.who - 1]
	st := &p.state
	switch a.op {
	case "edit":
		if !st.live || s.next_body > 6 do return false
		st.buf = s.next_body
		s.next_body += 1
	case "compare":
		if !st.live || s.lock != 0 || st.buf == st.stored || st.buf == st.done do return false
		job := r.Content{committed = fmt.tprintf("%d", st.buf), generation = u64(st.buf)}
		publication, err := r.publish_begin(&p.store, s.key, job, p.ref)
		if err != .None do return false
		p.publication = publication
		st.target = name_index(s, publication.target.name) if publication.replace else 0
		s.lock, st.job, st.compared = a.who, st.buf, true
	case "publish":
		if s.lock != a.who || !st.compared do return false
		old_body := record_body(s, p.publication.target.name)
		if r.publish_end(&p.store, &p.publication, &p.ref) != .None do return false
		index := name_index(s, p.ref.name)
		if index == 0 {
			index = s.next_name
			s.next_name += 1
			s.names[index] = p.ref.name
		}
		if old_body > 0 {
			s.foreign_change ||= index != st.ref || index != st.target
			s.owed[old_body] = false
		}
		if stamp_index(s, p.ref.stamp) != 0 do return false
		s.stamps[s.next_stamp] = p.ref.stamp
		st.ref, st.stamp, st.done = index, s.next_stamp, st.job
		s.next_stamp += 1
		s.owed[st.job] = true
		s.lock, st.compared, st.failed = 0, false, false
	case "refuse":
		if s.lock != a.who || !st.compared do return false
		err := r.publish_end(&p.store, &p.publication, &p.ref, false)
		if err != .None do return false
		s.lock, st.compared, st.failed = 0, false, true
	case "save", "discard":
		if !st.live || s.lock != 0 || st.buf == st.stored do return false
		old_body := record_body(s, p.ref.name)
		err := r.drop(&p.store, &p.ref)
		if err == .None && old_body > 0 do s.owed[old_body] = false
		if err != .None && err != .Absent && err != .Changed do return false
		st.done, st.ref, st.stamp = 0, 0, 0
		if a.op == "save" {
			st.stored, st.failed = st.buf, false
		} else {
			st.buf, st.live = st.stored, false
			r.close(&p.store)
		}
	case "crash":
		if !st.live do return false
		r.abandon(&p.store)
		p.publication = {}
		if s.lock == a.who do s.lock = 0
		st.live, st.compared = false, false
	case "finish":
		if !st.live || st.compared do return false
		if st.buf != st.stored && st.done != st.buf && !st.failed do return false
		if st.buf != st.stored && !st.failed && record_body(s, p.ref.name) != st.buf do s.silent_end = true
		r.close(&p.store)
		st.live = false
	case "start":
		if st.live || s.lock != 0 || s.next_lease > 6 do return false
		if r.open(&p.store, s.root, "records") != .None do return false
		p.ref, p.wanted = {}, {}
		st^ = {live = true, lease = s.next_lease}
		s.leases[s.next_lease] = p.store.lease
		s.next_lease += 1
	case "restore", "dismiss", "choose":
		if !st.live || s.lock != 0 || a.arg < 1 || a.arg >= s.next_name do return false
		found, err := r.find(&p.store, s.key.kind, s.key.document, r.RECORDS_MAX)
		if err != .None do return false
		defer r.found_destroy(&found)
		for &row in found.records {
			if row.ref.name != s.names[a.arg] do continue
			body, ok := strconv.parse_int(row.committed)
			if !ok do return false
			if a.op == "dismiss" {
				ref := row.ref
				if r.drop(&p.store, &ref) != .None do return false
				s.owed[body] = false
			} else if a.op == "choose" {
				if st.want != 0 do return false
				st.want, st.want_body, st.want_stamp = a.arg, body, stamp_index(s, row.ref.stamp)
				p.wanted = row.ref
			} else {
				if st.compared || st.ref != 0 || st.buf != st.stored do return false
				st.buf, st.ref, st.stamp = body, a.arg, stamp_index(s, row.ref.stamp)
				p.ref = row.ref
			}
			return true
		}
		return false
	case "apply":
		if !st.live || st.want == 0 do return false
		status := r.Status.Pending
		if !st.compared {
			if st.failed { status = .Failed }
			else if st.buf == st.stored { status = .Clean }
			else if st.done == st.buf { status = .Kept }
		}
		captured := u64(st.buf == st.stored || st.buf == st.done)
		if !r.may_replace(status, captured, 1) do return false
		if st.buf != st.stored {
			kept := false
			for i in 1..<s.next_name do kept ||= record_body(s, s.names[i]) == st.buf
			s.overwritten ||= !kept
		}
		st.buf, st.ref, st.stamp = st.want_body, st.want, st.want_stamp
		st.done, st.want, st.want_body, st.want_stamp = 0, 0, 0, 0
		p.ref, p.wanted = p.wanted, {}
	case:
		return false
	}
	return true
}

// Read the wire independently, even while a publication owns the directory lock.
read_rows :: proc(s: ^State, rows: ^[8]Row) -> bool {
	dir := fmt.tprintf("%s/records", s.root)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return false
	for entry in entries {
		if !strings.has_prefix(entry.name, "rec-") do continue
		name: [40]u8
		copy(name[:], entry.name)
		i := name_index(s, name)
		if i == 0 do return false
		bytes, read_err := os.read_entire_file_from_path(fmt.tprintf("%s/%s", dir, entry.name), context.temp_allocator)
		if read_err != nil do return false
		line, sep, rest := strings.partition(string(bytes), "\n")
		header, other, body := strings.partition(rest, "\n")
		if sep == "" || other == "" || len(line) != 75 || !strings.has_prefix(line, "RECOVERY 1 ") do return false
		stamp := r.digest(rest)
		expected_hex, alloc_err := hex.encode(stamp[:], context.temp_allocator)
		if alloc_err != nil || string(expected_hex) != line[11:] do return false
		Wire :: struct {lease: string, generation: u64}
		meta: Wire
		if json.unmarshal_string(header, &meta, allocator = context.temp_allocator) != nil do return false
		body_number, ok := strconv.parse_int(body)
		if !ok || meta.generation != u64(body_number) do return false
		lease_number := -1
		for lease in 0..<s.next_lease {
			actual, hex_err := hex.encode(s.leases[lease][:], context.temp_allocator)
			if hex_err != nil do return false
			if string(actual) == meta.lease {
				lease_number = lease
				break
			}
		}
		stamp_number := stamp_index(s, stamp)
		if lease_number < 0 || stamp_number == 0 do return false
		rows[i] = {body_number, lease_number, stamp_number}
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	rows: [8]Row
	ok := q.check_field(diffs, "read persisted records", true, read_rows(s, &rows))
	ok = q.check_field(diffs, "st.recs", e.rows, rows) && ok
	procs := [2]Proc{s.processes[0].state, s.processes[1].state}
	ok = q.check_field(diffs, "st.procs", e.procs, procs) && ok
	for &p, i in s.processes {
		ok = q.check_field(diffs, fmt.tprintf("ref[%d]", i), e.procs[i].ref, name_index(s, p.ref.name)) && ok
		ok = q.check_field(diffs, fmt.tprintf("stamp[%d]", i), e.procs[i].stamp, stamp_index(s, p.ref.stamp)) && ok
	}
	ok = q.check_field(diffs, "st.owed", e.owed, s.owed) && ok
	ok = q.check_field(diffs, "st.lock", e.lock, s.lock) && ok
	ok = q.check_field(diffs, "st.nextBody", e.next_body, s.next_body) && ok
	ok = q.check_field(diffs, "st.nextLease", e.next_lease, s.next_lease) && ok
	ok = q.check_field(diffs, "st.nextName", e.next_name, s.next_name) && ok
	ok = q.check_field(diffs, "st.nextStamp", e.next_stamp, s.next_stamp) && ok
	ok = q.check_field(diffs, "st.foreign", e.foreign_change, s.foreign_change) && ok
	ok = q.check_field(diffs, "st.badOffer", e.bad_offer, s.bad_offer) && ok
	ok = q.check_field(diffs, "st.silentEnd", e.silent_end, s.silent_end) && ok
	ok = q.check_field(diffs, "st.overwritten", e.overwritten, s.overwritten) && ok

	if s.lock == 0 {
		found, err := r.find(&s.observer, s.key.kind, s.key.document, r.RECORDS_MAX)
		defer r.found_destroy(&found)
		ok = q.check_field(diffs, "find result", r.Error.None, err) && ok
		want, actual: [8]bool
		for row, i in e.rows {
			if row.body == 0 do continue
			held := false
			for p in e.procs do held ||= p.live && p.lease == row.lease
			want[i] = !held
		}
		for rec in found.records do actual[name_index(s, rec.ref.name)] = true
		ok = q.check_field(diffs, "visible offers", want, actual) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {return a.op}

main :: proc() {
	os.exit(q.run_cli(q.Driver(State, Expected, Action){
		name = "recovery",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}))
}
