#+build darwin
#+test
package rich_editor

import "base:intrinsics"
import "core:fmt"
import "core:encoding/json"
import "core:os"
import "core:strconv"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import gm "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"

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
}
