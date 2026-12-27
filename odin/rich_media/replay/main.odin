package main

// Replay of odin/rich_media/loader.qnt on the real Loader, opened without a thread with one
// ready bitmap of room. Inputs are only the decoded op, source and reason. Every transition
// runs through the public steps and the Picture_Source. After every step the bitmap and
// entry counts are compared, and after ask and take the returned state, reason and bitmap.
// Nothing expected ever enters the loader. The tracking allocator of run_cli fails a lost
// bitmap.

import "core:mem"
import "core:os"
import rm ".."
import page "../../page"
import ri "../../rich_images"
import q "../../../vendor/raven/quint-odin"

VARS := []string {
	"op", "in_src", "in_reason", "entries", "next_id", "stopping", "joined", "created",
	"taken", "freed", "dropped", "handed", "step_out", "out_state", "out_reason", "out_tag",
}

SOURCES := [2]string{"a.png", "b.png"}

Action :: struct {
	op:     string,
	src:    int,
	reason: ri.Reason,
}

Expected :: struct {
	queued, loading, ready: int,
	created, taken, freed:  int,
	joined:                 bool,
	step, state, reason:    string,
	tag:                    int,
}

State :: struct {
	loader:  rm.Loader,
	job:     rm.Job,
	holding: bool,
	step:    string,
	state:   string,
	reason:  string,
	tag:     int,
	joined:  bool,
}

reason_of :: proc(name: string) -> (ri.Reason, bool) {
	switch name {
	case "":
		return .None, true
	case "Not_Found":
		return .Not_Found, true
	case "Too_Large":
		return .Too_Large, true
	case "Not_An_Image":
		return .Not_An_Image, true
	}
	return .None, false
}

reason_name :: proc(r: ri.Reason) -> string {
	#partial switch r {
	case .Not_Found:
		return "Not_Found"
	case .Too_Large:
		return "Too_Large"
	case .Not_An_Image:
		return "Not_An_Image"
	case .None:
		return ""
	}
	return "other"
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.src = q.expect_int(q.field_value(row, "in_src"), int) or_return
	why := q.expect_string(q.field_value(row, "in_reason")) or_return
	reason, ok := reason_of(why)
	if !ok || r.src < 0 || r.src > 1 {
		return {}, q.Decode_Fault{.Type_Mismatch, "invalid loader input", 0}
	}
	r.reason = reason
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	entries := q.expect_list(q.field_value(row, "entries")) or_return
	for item in entries {
		rec := q.expect_record(item) or_return
		kind := q.expect_string(q.field_value(rec, "kind")) or_return
		switch kind {
		case "queued":
			r.queued += 1
		case "loading":
			r.loading += 1
		case "ready":
			r.ready += 1
		}
	}
	r.created = q.expect_int(q.field_value(row, "created"), int) or_return
	r.taken = q.expect_int(q.field_value(row, "taken"), int) or_return
	r.freed = q.expect_int(q.field_value(row, "freed"), int) or_return
	r.joined = q.expect_bool(q.field_value(row, "joined")) or_return
	r.step = q.expect_string(q.field_value(row, "step_out")) or_return
	r.state = q.expect_string(q.field_value(row, "out_state")) or_return
	r.reason = q.expect_string(q.field_value(row, "out_reason")) or_return
	r.tag = q.expect_int(q.field_value(row, "out_tag"), int) or_return
	return r, nil
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	return a.op == "init" && rm.open_manual(&s.loader, context.allocator, rm.MAX_PICTURE)
}

// A bitmap whose width is the id of the request that produced it.
bitmap_of :: proc(tag: int) -> (page.Rgba_Bitmap, bool) {
	pixels, err := make([]u8, tag * 4, context.allocator)
	if err != nil {return {}, false}
	return {allocator = context.allocator, width = u32(tag), height = 1, pixels = pixels}, true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.step, s.state, s.reason, s.tag = "", "", "", 0
	source := rm.source(&s.loader)
	switch a.op {
	case "ask", "take":
		picture := source.poll(source.user, SOURCES[a.src])
		switch picture.state {
		case .Loading:
			s.state = "loading"
		case .Ready:
			s.state = "ready"
			s.tag = int(picture.bitmap.width)
			page.bitmap_destroy(&picture.bitmap)
		case .Failed:
			s.state = "failed"
			s.reason = reason_name(picture.reason)
		}
	case "drop":
		source.drop(source.user, SOURCES[a.src])
	case "beginWork":
		if s.holding {return false}
		job, step := rm.work_begin(&s.loader)
		switch step {
		case .Job:
			s.step, s.job, s.holding = "job", job, true
		case .Idle:
			s.step = "idle"
		case .Stopped:
			s.step = "stopped"
		}
	case "finishGood", "finishBad":
		if !s.holding {return false}
		bitmap: page.Rgba_Bitmap
		if a.op == "finishGood" {
			ok: bool
			bitmap, ok = bitmap_of(int(s.job.id))
			if !ok {return false}
		}
		rm.work_finish(&s.loader, s.job, a.reason, &bitmap)
		s.holding = false
	case "stop":
		rm.stop(&s.loader)
	case "join":
		if s.holding {return false}
		rm.close(&s.loader)
		s.joined = true
	case:
		return false
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	c := rm.counts(&s.loader)
	ok = q.check_field(diffs, "queued", e.queued, c.queued) && ok
	ok = q.check_field(diffs, "loading", e.loading, c.loading) && ok
	ok = q.check_field(diffs, "ready", e.ready, c.ready) && ok
	// A closed loader keeps no counters: the tracking allocator accounts for its bitmaps.
	if !e.joined {
		ok = q.check_field(diffs, "created", e.created, int(c.created)) && ok
		ok = q.check_field(diffs, "taken", e.taken, int(c.taken)) && ok
		ok = q.check_field(diffs, "freed", e.freed, int(c.freed)) && ok
	}
	ok = q.check_field(diffs, "joined", e.joined, s.joined) && ok
	ok = q.check_field(diffs, "step", e.step, s.step) && ok
	ok = q.check_field(diffs, "state", e.state, s.state) && ok
	ok = q.check_field(diffs, "reason", e.reason, s.reason) && ok
	ok = q.check_field(diffs, "tag", e.tag, s.tag) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.holding {
		rm.work_finish(&s.loader, s.job, .Unreadable, nil)
		s.holding = false
	}
	rm.close(&s.loader)
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "rich_media",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
