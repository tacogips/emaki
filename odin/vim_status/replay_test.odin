#+test
package vim_status

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import q "../../vendor/raven/quint-odin"

// Production replay of odin/vim_status/cache.qnt ITF traces.
//
// The replay state is the production Lease_Table/Cache_Index plus the host
// mirror the mac presenter maintains around them (sampled revision, damage,
// published revision and begin/release/failure counters).  Every Quint
// action is dispatched to the production transitions: lease_begin,
// lease_advance and lease_release for begin/advance/release/fail,
// presenter.register/cancel/retire for publish/cancel/retire, and
// cache_admit (with cache_victim inside it) for pin and uploadFail.  The
// model's pin/uploadFail actions name a target page, while production
// admission chooses by key; the adapter therefore runs production
// cache_admit on a clone whose other pages are reader-protected, forcing
// the production victim choice onto the named page, and commits the clone
// only when production admitted exactly that page (pin) or invoked the
// failing callback on it (uploadFail). A no-GPU accept/fail callback stands
// in for page_replace, which needs a renderer; texture upload itself is
// covered by the native fixtures, not this lifecycle replay. Page
// protection and duplicate-key guards are production behavior read back
// through the admitted page and the reader masks, never copied post-state.
//
// Reduced domain: the model has two pages and its generations stop at 3
// (maxGeneration), where production has sixteen pages and max(u64).  The
// adapter enforces the reduced generation bound before dispatch and
// asserts pages 2..15 stay invalid; full-range exhaustion and sixteen-page
// pressure are covered by leases_test.odin/cache_test.odin.  Only decoded
// action inputs (op, slot, page, key, generation) reach the implementation;
// every expected field is compared after the step.


Replay_Slot :: struct {
	phase, gen, revision: int,
	pins:                   []int,
}

Replay_St :: struct {
	slots:                              []Replay_Slot,
	keys:                               []int,
	readers:                            [][]int,
	created, released, revision:        int,
	damage:                             bool,
	failures, published:                int,
}

Replay_Action :: struct {
	op:                                string,
	slot, page, key, generation:      int,
}

Replay_Expected :: struct {
	action: Replay_Action,
	ok:     bool,
	st:     Replay_St,
}

REPLAY_VARS := []string{"generation", "key", "ok", "op", "page", "slot", "st"}
REPLAY_ST_FIELDS := []string{"created", "damage", "failures", "keys", "published", "readers", "released", "revision", "slots"}
REPLAY_SLOT_FIELDS := []string{"gen", "phase", "pins", "revision"}

Replay_State :: struct {
	leases:  Lease_Table,
	cache:   Cache_Index,
	presenter: Presenter,
	sampled: [4]int,
	created, released: int,
	revision, published, failures: int,
	damage:  bool,
	ready:   bool,
	action:  Replay_Action,
	ok:      bool,
}

decode_int_set :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	set := q.expect_set(v) or_return
	out = q.alloc_slice(int, len(set), a) or_return
	for item, i in set {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Replay_Action, err: q.Decode_Error) {
	q.require_exact_fields(row, REPLAY_VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.slot = q.expect_int(q.field_value(row, "slot"), int) or_return
	r.page = q.expect_int(q.field_value(row, "page"), int) or_return
	r.key = q.expect_int(q.field_value(row, "key"), int) or_return
	r.generation = q.expect_int(q.field_value(row, "generation"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Replay_Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	rec := q.expect_record(q.field_value(row, "st")) or_return
	q.require_exact_fields(rec, REPLAY_ST_FIELDS) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	r.st.created = q.expect_int(q.field_value(rec, "created"), int) or_return
	r.st.released = q.expect_int(q.field_value(rec, "released"), int) or_return
	r.st.revision = q.expect_int(q.field_value(rec, "revision"), int) or_return
	r.st.failures = q.expect_int(q.field_value(rec, "failures"), int) or_return
	r.st.published = q.expect_int(q.field_value(rec, "published"), int) or_return
	r.st.damage = q.expect_bool(q.field_value(rec, "damage")) or_return
	r.st.readers = q.alloc_slice([]int, 2, a) or_return
	r.st.keys = decode_int_list(q.field_value(rec, "keys"), a) or_return
	slot_list := q.expect_list(q.field_value(rec, "slots")) or_return
	r.st.slots = q.alloc_slice(Replay_Slot, len(slot_list), a) or_return
	for item, i in slot_list {
		sr := q.expect_record(item) or_return
		q.require_exact_fields(sr, REPLAY_SLOT_FIELDS) or_return
		r.st.slots[i].phase = q.expect_int(q.field_value(sr, "phase"), int) or_return
		r.st.slots[i].gen = q.expect_int(q.field_value(sr, "gen"), int) or_return
		r.st.slots[i].revision = q.expect_int(q.field_value(sr, "revision"), int) or_return
		r.st.slots[i].pins = decode_int_set(q.field_value(sr, "pins"), a) or_return
	}
	reader_list := q.expect_list(q.field_value(rec, "readers")) or_return
	if len(reader_list) != 2 {
		return r, q.Decode_Fault{.Type_Mismatch, "readers must have two pages", 0}
	}
	for item, i in reader_list {
		r.st.readers[i] = decode_int_set(item, a) or_return
	}
	return r, nil
}

// The reduced generation bound of cache.qnt (see header comment).
REPLAY_MAX_GENERATION :: 3

replay_key :: proc(k: int) -> Cache_Key {
	key: Cache_Key
	key.text[0] = u8('0' + k)
	key.length = 1
	key.color = {1, 1, 1, 1}
	return key
}

replay_key_of :: proc(c: ^Cache_Index, page: int) -> int {
	if page < 0 || page >= 2 || !c.valid[page] { return 0 }
	return int(c.keys[page].text[0] - '0')
}

replay_slot_ok :: proc(a: Replay_Action) -> bool {
	return a.slot >= 0 && a.slot < 4
}

replay_admit_accept :: proc(user: rawptr, page: int, key: ^Cache_Key) -> bool {
	_ = user; _ = page; _ = key
	return true
}

replay_admit_fail :: proc(user: rawptr, page: int, key: ^Cache_Key) -> bool {
	_ = page; _ = key
	count := (^int)(user)
	count^ += 1
	return false
}

// Run a presenter transition on the mirrored lease table: sync the table in,
// call the production presenter procedure, sync the table back out.
replay_presenter_call :: proc(st: ^Replay_State, a: Replay_Action, gen: u64, kind: string) -> bool {
	st.presenter.leases = st.leases
	ticket := Ticket{owner = &st.presenter, slot = a.slot, generation = gen}
	err := Error.None
	switch kind {
	case "publish": err = register(&st.presenter, ticket)
	case "cancel": err = cancel(&st.presenter, ticket)
	case "retire": err = retire(&st.presenter, ticket)
	}
	st.leases = st.presenter.leases
	return err == .None
}

// Force production victim selection onto one page inside a clone by
// reader-protecting every other page with the spare bit 7 (real slots use
// bits 0..3), so a clone release still shows exactly which real readers it
// cleared on the other pages.
REPLAY_FAKE_READER :: u8(0x80)
replay_protect_others :: proc(leases: ^Lease_Table, page: int) {
	for q in 0..<len(leases.readers) {
		if q != page { leases.readers[q] |= REPLAY_FAKE_READER }
	}
}

replay_apply_init :: proc(st: ^Replay_State, a: Replay_Action) -> bool {
	if a.op != "init" || st.ready { return false }
	st^ = {}
	st.presenter.ready = true
	st.ready = true
	st.action = a
	st.ok = true
	return true
}

replay_apply_step :: proc(st: ^Replay_State, a: Replay_Action) -> bool {
	if !st.ready { return false }
	st.action = a
	st.ok = false
	gen := u64(a.generation)
	switch a.op {
	case "begin":
		if !replay_slot_ok(a) { return false }
		l := &st.leases.slots[a.slot]
		// Reduced-domain bound: the model stops generations at 3 where
		// production stops at max(u64) (covered in leases_test.odin).
		if l.phase == .Free && l.generation < REPLAY_MAX_GENERATION {
			if g, ok := lease_begin(&st.leases, a.slot); ok {
				st.ok = true
				st.created += 1
				st.sampled[a.slot] = st.revision
				_ = g
			}
		}
	case "pin":
		if !replay_slot_ok(a) || a.page < 0 || a.page >= 2 || a.key <= 0 || a.key > 2 { return false }
		// Production admission on a clone with every other page protected:
		// cache_admit/cache_victim/pin decide, and only an admission onto
		// exactly the model's page commits (sharing elsewhere, a protected
		// page, or a stale generation all reject without touching state).
		key := replay_key(a.key)
		clone_cache := st.cache
		clone_leases := st.leases
		replay_protect_others(&clone_leases, a.page)
		keys := [1]Cache_Key{key}
		pages: [1]int
		if cache_admit(&clone_cache, &clone_leases, a.slot, gen, keys[:], pages[:], replay_admit_accept, nil) && pages[0] == a.page {
			st.cache.keys[a.page] = clone_cache.keys[a.page]
			st.cache.valid[a.page] = clone_cache.valid[a.page]
			st.leases.slots[a.slot] = clone_leases.slots[a.slot]
			st.leases.readers[a.page] = clone_leases.readers[a.page]
			st.ok = true
		}
	case "advance":
		if !replay_slot_ok(a) { return false }
		#partial switch st.leases.slots[a.slot].phase {
		case .Preparing:
			st.ok = lease_advance(&st.leases, a.slot, gen, .Preparing, .Ready)
		case .Ready:
			st.ok = lease_advance(&st.leases, a.slot, gen, .Ready, .Emitted)
		case:
			st.ok = false
		}
	case "publish":
		if !replay_slot_ok(a) { return false }
		if replay_presenter_call(st, a, gen, "publish") {
			st.ok = true
			if st.sampled[a.slot] > st.published { st.published = st.sampled[a.slot] }
			st.damage = st.damage && st.sampled[a.slot] != st.revision
		}
	case "release":
		if !replay_slot_ok(a) { return false }
		phase := st.leases.slots[a.slot].phase
		if phase != .Free && lease_release(&st.leases, a.slot, gen, phase) {
			st.ok = true
			st.released += 1
		}
	case "cancel", "retire":
		if !replay_slot_ok(a) { return false }
		if replay_presenter_call(st, a, gen, a.op) {
			st.ok = true
			st.released += 1
		}
	case "edit":
		st.revision += 1
		st.damage = true
		st.ok = true
	case "fail":
		if !replay_slot_ok(a) { return false }
		l := &st.leases.slots[a.slot]
		if l.phase == .Preparing && lease_release(&st.leases, a.slot, l.generation, .Preparing) {
			st.ok = true
			st.released += 1
			st.damage = true
			st.failures += 1
		}
	case "uploadFail":
		if !replay_slot_ok(a) || a.page < 0 || a.page >= 2 { return false }
		// Production admission with a failing callback on a clone with every
		// other page protected: the callback fires only when cache_victim
		// selects the model's page (unreadered Preparing lease, matching
		// generation). The production Preparing cleanup then releases the
		// clone lease, exactly as prepare_bar's defer does after a failed
		// admission, and only that page/lease commits.
		clone_cache := st.cache
		clone_leases := st.leases
		replay_protect_others(&clone_leases, a.page)
		probe := replay_key(9)
		keys := [1]Cache_Key{probe}
		pages: [1]int
		calls := 0
		admitted := cache_admit(&clone_cache, &clone_leases, a.slot, gen, keys[:], pages[:], replay_admit_fail, &calls)
		if !admitted && calls == 1 && lease_release(&clone_leases, a.slot, gen, .Preparing) {
			st.cache.keys[a.page] = clone_cache.keys[a.page]
			st.cache.valid[a.page] = false
			st.leases.slots[a.slot] = clone_leases.slots[a.slot]
			// The production release clears this slot from every page it
			// pinned, not only the failed victim; commit the reduced pages
			// with the clone-only fake protection bit stripped.
			for q in 0..<2 { st.leases.readers[q] = clone_leases.readers[q] & ~REPLAY_FAKE_READER }
			st.ok = true
			st.released += 1
			st.damage = true
			st.failures += 1
		}
	case:
		return false
	}
	return true
}

replay_pins :: proc(l: ^Lease, a: mem.Allocator) -> []int {
	out := make([dynamic]int, 0, 4, a)
	for p in 0 ..< 2 {
		if l.pages & (u16(1) << u16(p)) != 0 { append(&out, p) }
	}
	return out[:]
}

replay_readers :: proc(t: ^Lease_Table, page: int, a: mem.Allocator) -> []int {
	out := make([dynamic]int, 0, 4, a)
	for s in 0 ..< 4 {
		if t.readers[page] & (u8(1) << u8(s)) != 0 { append(&out, s) }
	}
	return out[:]
}

replay_compare :: proc(st: ^Replay_State, e: Replay_Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	a := st.action
	ok = q.check_field(diffs, "op", e.action.op, a.op) && ok
	ok = q.check_field(diffs, "slot", e.action.slot, a.slot) && ok
	ok = q.check_field(diffs, "page", e.action.page, a.page) && ok
	ok = q.check_field(diffs, "key", e.action.key, a.key) && ok
	ok = q.check_field(diffs, "generation", e.action.generation, a.generation) && ok
	ok = q.check_field(diffs, "ok", e.ok, st.ok) && ok
	ok = q.check_field(diffs, "st.created", e.st.created, st.created) && ok
	ok = q.check_field(diffs, "st.released", e.st.released, st.released) && ok
	ok = q.check_field(diffs, "st.revision", e.st.revision, st.revision) && ok
	ok = q.check_field(diffs, "st.failures", e.st.failures, st.failures) && ok
	ok = q.check_field(diffs, "st.published", e.st.published, st.published) && ok
	ok = q.check_field(diffs, "st.damage", e.st.damage, st.damage) && ok
	ok = q.check_field(diffs, "st.nslots", len(e.st.slots), 4) && ok
	ok = q.check_field(diffs, "st.nkeys", len(e.st.keys), 2) && ok
	for slot in 0 ..< min(len(e.st.slots), 4) {
		want := e.st.slots[slot]
		l := &st.leases.slots[slot]
		ok = q.check_field(diffs, "st.slots.phase", want.phase, int(l.phase)) && ok
		ok = q.check_field(diffs, "st.slots.gen", want.gen, int(l.generation)) && ok
		ok = q.check_field(diffs, "st.slots.revision", want.revision, st.sampled[slot]) && ok
		ok = q.check_set(diffs, "st.slots.pins", want.pins, replay_pins(l, context.temp_allocator)) && ok
	}
	for page in 0 ..< 2 {
		ok = q.check_field(diffs, "st.keys.page", e.st.keys[page], replay_key_of(&st.cache, page)) && ok
		ok = q.check_set(diffs, "st.readers.page", e.st.readers[page], replay_readers(&st.leases, page, context.temp_allocator)) && ok
	}
	// Reduced domain: production pages 2..15 must remain untouched.
	unused_valid := false
	for v in st.cache.valid[2:] { if v { unused_valid = true } }
	ok = q.check_field(diffs, "st.keys.unused_valid", false, unused_valid) && ok
	return ok
}

replay_driver :: proc() -> q.Driver(Replay_State, Replay_Expected, Replay_Action) {
	return q.Driver(Replay_State, Replay_Expected, Replay_Action){
		name = "vim_status_cache",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = replay_apply_init,
		apply_step = replay_apply_step,
		compare = replay_compare,
		action_name = proc(a: Replay_Action) -> string { return a.op },
	}
}

REPLAY_GOOD_PRESSURE :: #load("tests/four-slot-pressure.itf.json", string)
REPLAY_GOOD_SHARING :: #load("tests/sharing-and-stale.itf.json", string)
REPLAY_ALTERED :: #load("tests/altered-readers.itf.json", string)

replay_embedded :: proc(t: ^testing.T, src: string) -> (ok: bool, f: q.Failure, track: ^mem.Tracking_Allocator) {
	track = new(mem.Tracking_Allocator)
	mem.tracking_allocator_init(track, context.allocator)
	backing := context.allocator
	context.allocator = mem.tracking_allocator(track)
	defer context.allocator = backing
	tr: q.Trace
	err := q.parse_trace(&tr, transmute([]byte)src, context.allocator)
	testing.expectf(t, err == nil, "trace should parse: %s", q.error_string(err))
	if err != nil {
		return false, {}, track
	}
	ok = q.replay_trace(replay_driver(), &tr, "embedded.itf.json", &f)
	q.destroy_trace(&tr)
	return ok, f, track
}

replay_finish :: proc(t: ^testing.T, f: ^q.Failure, track: ^mem.Tracking_Allocator) {
	backing := track.backing
	context.allocator = mem.tracking_allocator(track)
	q.destroy_failure(f)
	testing.expectf(t, len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
	testing.expectf(t, len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
	context.allocator = backing
	mem.tracking_allocator_destroy(track)
	free(track, backing)
}

@(test)
test_replay_directed_traces :: proc(t: ^testing.T) {
	for src in ([2]string{REPLAY_GOOD_PRESSURE, REPLAY_GOOD_SHARING}) {
		ok, f, track := replay_embedded(t, string(src))
		testing.expect(t, ok)
		replay_finish(t, &f, track)
	}
}

@(test)
test_replay_altered_trace_rejected :: proc(t: ^testing.T) {
	ok, f, track := replay_embedded(t, string(REPLAY_ALTERED))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
	found := false
	for d in f.diffs {
		if d.field == "st.readers.page" {
			found = true
		}
	}
	testing.expect(t, found, "the altered readers diff is reported")
	replay_finish(t, &f, track)
}

// With the VIM_STATUS_REPLAY_DIR environment variable set (the check.py
// replay stage), replay every
// ITF trace in that directory: the Quint Rust-evaluator random traces
// (100 x 60 steps, seed 12345) plus directed witness traces.  Without the
// define, replay the embedded directed traces so the suite never passes
// vacuously.
@(test)
test_replay_random_traces :: proc(t: ^testing.T) {
	replay_dir := strings.clone(os.get_env("VIM_STATUS_REPLAY_DIR", context.temp_allocator), context.allocator)
	if replay_dir == "" {
		count := 0
		for src in ([2]string{REPLAY_GOOD_PRESSURE, REPLAY_GOOD_SHARING}) {
			ok, f, track := replay_embedded(t, string(src))
			testing.expect(t, ok)
			replay_finish(t, &f, track)
			count += 1
		}
		testing.expect_value(t, count, 2)
		return
	}
	infos, err := os.read_directory_by_path(replay_dir, -1, context.allocator)
	testing.expectf(t, err == nil, "replay directory %q should list: %v", replay_dir, err)
	names := make([dynamic]string, 0, 128, context.allocator)
	for info in infos {
		if strings.has_suffix(info.name, ".itf.json") {
			append(&names, strings.clone(info.name, context.allocator))
		}
	}
	for info in infos {
		os.file_info_delete(info, context.allocator)
	}
	delete(infos)
	count := 0
	for name in names {
		path := strings.join([]string{replay_dir, name}, "/", context.allocator)
		f: q.Failure
		ok := q.replay_file(replay_driver(), path, &f)
		if !ok {
			testing.expectf(t, false, "trace %s diverged at step %d (%s): %s", path, f.step, f.action_name, f.detail)
			for d in f.diffs {
				testing.expectf(t, false, "  field %s: expected %s actual %s", d.field, d.expected, d.actual)
			}
		}
		q.destroy_failure(&f)
		delete(path)
		if ok {count += 1}
	}
	for name in names { delete(name) }
	delete(names)
	delete(replay_dir)
	if testing.expectf(t, count >= 100, "expected at least 100 replay traces, got %d", count) {
		fmt.println("Vim replay completed", count, "traces")
	}
}
