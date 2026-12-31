#+build darwin
#+test
package rich_editor

import "base:intrinsics"
import "core:fmt"
import "core:encoding/json"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import gm "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import gtext "../../vendor/gekko/text"
import rp "../rich_paint"

// Two distinct Metal commands invoke the same block. Only the registered
// command may discharge the pending obligation, even when the first callback
// already reports successful execution.
@(test)
test_command_bound_completion :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	colors: [2]gt.Color
	work: [2]gt.Command
	doc: Fixture
	if !fixture_init(t, &doc, "第一章", 1, false) {return}
	defer fixture_destroy(t, &doc)
	doc.p.dirty = true
	doc.p.acked = 0
	h := Host{panel = &doc.p}
	idx, reserved := frames_reserve(&h.frames)
	if !testing.expect(t, reserved && frames_encoded(&h.frames, idx, 1, doc.p.generation)) {return}
	slot := &h.slots[idx]
	slot.gen, slot.inc, slot.seq = doc.p.generation, h.frames.slots[idx].inc, 1
	blk := NS.Block_createLocalWithParam(slot, slot_complete)
	if !testing.expect(t, blk != nil) {return}
	defer blk->release()
	defer {
		for &k, i in work {
			if gt.handle(&k) != nil {gt.discard(&k)}
			testing.expect_value(t, gt.close(&k), gt.Status.Ok)
			testing.expect_value(t, gt.release_color(&colors[i]), gt.Status.Ok)
		}
	}
	for &k, i in work {
		if !testing.expect_value(t, gt.make_color(&f, &colors[i], {4,4}, .Private), gt.Status.Ok) {return}
		if !testing.expect_value(t, gt.begin(&f, &k, &colors[i], {4,4}), gt.Status.Ok) {return}
		_, st := gt.open(&k, .Clear, {0,0,1,1})
		if !testing.expect_value(t, st, gt.Status.Ok) {return}
		testing.expect_value(t, gt.end(&k), gt.Status.Ok)
	}
	commands := [3]^gm.Command{nil, gt.handle(&work[0]), gt.handle(&work[1])}
	expected := commands[2]
	testing.expect(t, expected != nil && expected != commands[1])
	arm_completion(slot, expected)
	for &k, i in work {
		testing.expect(t, gm.on_complete(gt.handle(&k), blk))
		if !testing.expect_value(t, gt.commit(&k), gt.Status.Ok) {return}
		if !testing.expect_value(t, gt.wait(&k), gt.Status.Ok) {return}
		testing.expect_value(t, intrinsics.atomic_load_explicit(&slot.state, .Acquire), SLOT_PENDING if i == 0 else SLOT_OK)
		drain_slots(&h)
		if i == 0 {
			testing.expect(t, doc.p.dirty && doc.p.acked == 0 && frames_outstanding(&h.frames) == 1)
		} else {
			testing.expect(t, !doc.p.dirty && doc.p.acked == doc.p.generation && frames_drained(&h.frames))
		}
	}
	testing.expect(t, intrinsics.atomic_load_explicit(&slot.pending, .Acquire) == nil)
	// Keep the command alive until close. Redelivery cannot reopen a free slot.
	slot_complete(slot, expected)
	testing.expect_value(t, intrinsics.atomic_load_explicit(&slot.state, .Acquire), SLOT_FREE)
	testing.expect(t, h.frames.released == 1 && !h.failed)
	// Replay delayed deliveries while both completed buffers are still retained.
	when COMPLETION_DIR != "" {
		replay_completions(t, commands)
	}
}

COMPLETION_DIR :: #config(EMAKI_COMPLETION_DIR, "")

Completion_Replay :: struct {
	h: Host,
	commands: [3]^gm.Command,
}

completion_step :: proc(r: ^Completion_Replay, row: json.Object) -> bool {
	h := &r.h
	slot := &h.slots[0]
	id, valid := completion_integer(row["incoming"])
	if !valid || id < 0 || id > 2 {return false}
	op, named := row["op"].(string)
	if !named || op != "deliver" && id != 0 {return false}
	switch op {
	case "init":
		return h.frames.created == 0
	case "encode":
		seq := h.frames.created + 1
		i, ok := frames_reserve(&h.frames)
		if !ok || i != 0 || seq > 2 || !frames_encoded(&h.frames, i, u32(seq), seq) {return false}
		h.panel.generation, h.panel.dirty = seq, true
		slot.gen, slot.inc, slot.seq = seq, h.frames.slots[i].inc, u32(seq)
		arm_completion(slot, r.commands[seq])
	case "deliver":
		slot_complete(slot, r.commands[id])
	case "drain":
		drain_slots(h)
	case:
		return false
	}
	return true
}

completion_matches :: proc(r: ^Completion_Replay, row: json.Object) -> bool {
	h := &r.h
	slot := &h.slots[0]
	issued, a := completion_integer(row["issued"])
	released, b := completion_integer(row["released"])
	pending, c := completion_integer(row["pending"])
	ready, d := row["ready"].(bool)
	if !a || !b || !c || !d || pending < 0 || pending > 2 {return false}
	state := SLOT_OK if ready else SLOT_PENDING if pending != 0 else SLOT_FREE
	return !h.failed && h.frames.created == u64(issued) && h.frames.released == u64(released) &&
	       frames_outstanding(&h.frames) == u64(issued - released) &&
	       h.panel.acked == u64(released) && h.panel.dirty == (issued != released) &&
	       intrinsics.atomic_load_explicit(&slot.pending, .Acquire) == r.commands[pending] &&
	       intrinsics.atomic_load_explicit(&slot.state, .Acquire) == state
}

// This test is also compiled by downstream Odin tests. Keep the ITF
// reader local so importing Emaki cannot link a second copy of Raven.
completion_integer :: proc(value: json.Value) -> (i64, bool) {
	if n, ok := value.(i64); ok {return n, true}
	obj, valid := value.(json.Object)
	if !valid || len(obj) != 1 {return 0, false}
	raw, ok := obj["#bigint"].(string)
	if !ok {return 0, false}
	return strconv.parse_i64(raw, 10)
}

replay_completions :: proc(t: ^testing.T, commands: [3]^gm.Command) {
	for i in -1 ..< 100 {
		// Only the damage fields are used by frame_finished. No painter pins
		// or live callbacks outlast a trace ending mid-frame.
		panel := Panel{ready = true}
		r := Completion_Replay{h = Host{panel = &panel}, commands = commands}
		name := "reuse_run" if i < 0 else fmt.tprintf("%d", i)
		path := fmt.tprintf("%s/completion-%s.itf.json", COMPLETION_DIR, name)
		bytes, err := os.read_entire_file(path, context.allocator)
		if !testing.expect(t, err == nil, path) {return}
		defer delete(bytes)
		root, parse_err := json.parse(bytes, .JSON, true)
		if !testing.expect(t, parse_err == nil, path) {return}
		defer json.destroy_value(root)
		obj, valid := root.(json.Object)
		if !testing.expect(t, valid, path) {return}
		rows, array := obj["states"].(json.Array)
		if !testing.expect(t, array && len(rows) == (16 if i < 0 else 41), path) {return}
		for item, step in rows {
			row, record := item.(json.Object)
			if !testing.expect(t, record, path) {return}
			op, named := row["op"].(string)
			if !testing.expectf(t, named && (op == "init") == (step == 0) &&
			    completion_step(&r, row) && completion_matches(&r, row),
			    "%s step %d action %s", path, step, op) {return}
		}
	}
	fmt.println("test_command_bound_completion: replayed 101 traces")
}

// A slot owes at most one painter obligation: an open frame or a submitted token.
@(test)
a_slot_owes_one_painter_obligation :: proc(t: ^testing.T) {
	for name in ([]string{"has_frame", "has_token", "frame", "token"}) {
		testing.expectf(t, reflect.struct_field_by_name(Slot_Data, name).type == nil, "Slot_Data still keeps %s", name)
	}
	testing.expect(t, reflect.struct_field_by_name(Slot_Data, "owed").type != nil, "Slot_Data has no owed obligation")
}

// A Host over a real painter with one open ledger frame owed by slot idx.
@(private)
Owed_Rig :: struct {
	fx:  gt.Fixture,
	doc: Fixture,
	h:   Host,
}

@(private)
owed_rig_up :: proc(t: ^testing.T, r: ^Owed_Rig, allocator := context.allocator) -> bool {
	if !fixture_init(t, &r.doc, "第一章", 1, false, allocator) {return false}
	if !testing.expect_value(t, gt.init(&r.fx), gt.Status.Ok) {return false}
	r.h.panel = &r.doc.p
	r.h.allocator = context.allocator
	if !testing.expect_value(t, gtext.painter_init(&r.h.tp, gt.renderer(&r.fx)), gtext.Error.None) {return false}
	r.h.up += {.Text_Painter}
	if !testing.expect_value(t, rp.painter_init(&r.h.painter, gt.renderer(&r.fx), &r.h.tp, context.allocator), rp.Error.None) {return false}
	r.h.up += {.Painter}
	r.doc.p.dirty, r.doc.p.acked = true, 0
	return true
}

@(private)
owed_rig_down :: proc(t: ^testing.T, r: ^Owed_Rig) {
	if .Painter in r.h.up {
		testing.expect(t, rp.ledger_idle(&r.h.painter.ledger), "a pin outlived its slot")
		testing.expect_value(t, rp.painter_destroy(&r.h.painter), rp.Error.None)
	}
	if .Text_Painter in r.h.up {gtext.painter_destroy(&r.h.tp)}
	testing.expect_value(t, gt.destroy(&r.fx), gt.Status.Ok)
	fixture_destroy(t, &r.doc)
}

@(private = "file")
owed_encode :: proc(t: ^testing.T, r: ^Owed_Rig) -> (idx: int, ok: bool) {
	frame, err := rp.ledger_begin(&r.h.painter.ledger)
	if !testing.expect_value(t, err, rp.Error.None) {return}
	idx, ok = frames_reserve(&r.h.frames)
	gen := r.doc.p.generation
	if !testing.expect(t, ok && frames_encoded(&r.h.frames, idx, 1, gen)) {return idx, false}
	hs := &r.h.slots[idx]
	hs.gen, hs.inc, hs.seq, hs.owed = gen, r.h.frames.slots[idx].inc, 1, frame
	intrinsics.atomic_store_explicit(&hs.state, SLOT_PENDING, .Release)
	return idx, true
}

@(private = "file")
owed_complete :: proc(r: ^Owed_Rig, idx: int) {
	intrinsics.atomic_store_explicit(&r.h.slots[idx].state, SLOT_OK, .Release)
}

@(private = "file")
expect_settled :: proc(t: ^testing.T, r: ^Owed_Rig, retired, aborted: u64, loc := #caller_location) {
	testing.expect_value(t, r.h.painter.stats.retired, retired, loc = loc)
	testing.expect_value(t, r.h.painter.stats.aborted, aborted, loc = loc)
	testing.expect(t, frames_drained(&r.h.frames), "the slot is still occupied", loc = loc)
	testing.expect(t, !r.h.leaked && r.h.frame_debt == {} && r.h.token_debt == {}, "a settlement was refused", loc = loc)
}

@(test)
an_early_completion_transfers_and_settles_once :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Owed_Rig
	if !owed_rig_up(t, &r) {return}
	defer owed_rig_down(t, &r)
	idx, ok := owed_encode(t, &r)
	if !ok {return}
	owed_complete(&r, idx)
	drain_slots(&r.h)
	reconcile(&r.h, 1)
	drain_slots(&r.h)
	expect_settled(t, &r, 1, 0)
	testing.expect(t, !r.h.failed && !r.doc.p.dirty)
}

// A refused submit keeps the frame open and pinned while it may still execute; the
// completion retries the one transfer and settles it.
@(test)
a_refused_submit_keeps_the_pins_until_completion :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Owed_Rig
	if !owed_rig_up(t, &r) {return}
	defer owed_rig_down(t, &r)
	idx, ok := owed_encode(t, &r)
	if !ok {return}
	r.h.painter.traversing = true // the painter refuses submit and abort
	reconcile(&r.h, 1)
	r.h.painter.traversing = false
	_, open := r.h.slots[idx].owed.(rp.Frame_Handle)
	testing.expect(t, open && !rp.ledger_idle(&r.h.painter.ledger), "the pins were released early")
	testing.expect(t, r.h.frame_debt == {} && !r.h.leaked, "an abort was tried on a frame that may execute")
	testing.expect(t, r.h.failed)
	drain_slots(&r.h) // no completion yet: nothing settles
	testing.expect(t, !rp.ledger_idle(&r.h.painter.ledger))
	owed_complete(&r, idx)
	drain_slots(&r.h)
	drain_slots(&r.h)
	expect_settled(t, &r, 1, 0)
}

@(test)
an_abandoned_frame_is_aborted_once :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Owed_Rig
	if !owed_rig_up(t, &r) {return}
	defer owed_rig_down(t, &r)
	if _, ok := owed_encode(t, &r); !ok {return}
	reconcile(&r.h, 0)
	reconcile(&r.h, 1)
	drain_slots(&r.h)
	expect_settled(t, &r, 0, 1)
	testing.expect(t, r.doc.p.dirty && r.doc.p.acked == 0)
}

@(test)
close_settles_a_completed_frame_once :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Owed_Rig
	if !owed_rig_up(t, &r) {return}
	defer owed_rig_down(t, &r)
	idx, ok := owed_encode(t, &r)
	if !ok {return}
	owed_complete(&r, idx)
	host_close(nil, &r.h, {}, .Native_Closed)
	// Close destroys the painter only when nothing is pinned.
	testing.expect(t, .Painter not_in r.h.up && !r.h.leaked && !r.h.failed)
	testing.expect(t, frames_drained(&r.h.frames))
}
