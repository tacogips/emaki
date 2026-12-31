#+test
package editor

import "base:runtime"
import "core:strings"
import "core:mem"
import "core:time"
import "core:log"
import "core:slice"
import "core:testing"
import "../decor"
import "../document/edit_texts"
import "../document"

@(test)
thousand_letters_undo_at_16_mib :: proc(t: ^testing.T) {
	started := time.tick_now()
	defer log.infof("16 MiB, 1,000 edits and restores: %v", time.tick_since(started))
	n :: 16 * 1024 * 1024
	count :: 1000
	source, err := make([]u8, n)
	testing.expect(t, err == nil)
	if err != nil do return
	defer delete(source)
	for &b, i in source {
		b = '\n' if i % 16 == 15 else 'a'
	}
	want, werr := make([]u8, n + count)
	testing.expect(t, werr == nil)
	if werr != nil do return
	defer delete(want)
	e := make_engine(t, string(source))
	defer engine_destroy(&e)
	for i in 0 ..< count {
		at := uint(i * (n / count) + i)
		next := document.selection_cursor(at + 1)
		ok, edit_err := engine_apply_edit(&e, {at, at, "b"}, next, .Input_Type, true)
		testing.expect(t, ok && edit_err == .None)
		depth := document.history_undo_depth(&e.history)
		testing.expect_value(t, depth, uint(i + 1))
		if depth != uint(i + 1) do return
		start := i * (n / count)
		end := (i + 1) * (n / count) if i + 1 < count else n
		want[int(at)] = 'b'
		copy(want[int(at) + 1:], source[start:end])
	}
	testing.expect_value(t, document.history_total_bytes(&e.history), uint(129000))
	testing.expect(t, !document.history_reduced(&e.history))
	for i := count - 1; i >= 0; i -= 1 {
		ok, undo_err := engine_undo(&e)
		testing.expect(t, ok && undo_err == .None)
		pos := uint((i - 1) * (n / count) + i) if i > 0 else 0
		testing.expect_value(t, e.selection, document.selection_cursor(pos))
	}
	testing.expect(t, document.document_text(&e.doc) == string(source))
	for i in 0 ..< count {
		ok, redo_err := engine_redo(&e)
		testing.expect(t, ok && redo_err == .None)
		testing.expect_value(t, e.selection, document.selection_cursor(uint(i * (n / count) + i + 1)))
	}
	testing.expect(t, document.document_text(&e.doc) == string(want))
}

@(test)
letter_cost_does_not_depend_on_the_file :: proc(t: ^testing.T) {
	requests: [2]Edit_Alloc_Probe
	for n, i in ([2]int{1024 * 1024, 16 * 1024 * 1024}) {
		source, serr := strings.repeat("0123456789abcde\n", n / 16)
		if !testing.expect(t, serr == nil) do return
		defer delete(source)
		// lifetime: the request probe is owned by the test until both engines are destroyed.
		p := &requests[i]
		p.backing = context.allocator
		e: Engine
		if !testing.expect_value(t, engine_init(&e, source, config_default(), {edit_alloc_probe, p}, context.allocator), Error.None) do return
		defer engine_destroy(&e)
		ok, err := engine_insert_text(&e, "x")
		if !testing.expect(t, ok && err == .None) do return
		at := n / 2 + 4
		size := n + 1
		rows := n / 16 + 1
		document.history_snapshot_bytes, document.text_scanned, document.text_moved = 0, 0, 0
		p.enabled = true
		ok, err = engine_apply_edit(&e, {uint(at), uint(at), "z"}, {}, .Input_Type, true)
		p.enabled = false
		testing.expect(t, ok && err == .None)
		testing.expect_value(t, document.history_snapshot_bytes, 1)
		testing.expect(t, document.text_scanned <= 2)
		testing.expect_value(t, document.text_moved, size - at + 8 * (rows - n / 32 - 1))
		sum := 0
		for value in p.sizes[:p.n] do sum += value
		testing.expect(t, sum <= 1024)
	}
	testing.expect(t, slice.equal(requests[0].sizes[:requests[0].n], requests[1].sizes[:requests[1].n]))
}

@(private)
history_draw :: proc(seed: ^u64, limit: int) -> int {
	seed^ ~= seed^ << 13
	seed^ ~= seed^ >> 7
	seed^ ~= seed^ << 17
	return int(seed^ % u64(limit))
}

@(private)
Snapshot_Entry :: struct {
	view: document.History_Entry_View,
	bridge: uint,
}

@(private)
Snapshot_Oracle :: struct {
	done, undone: [dynamic]Snapshot_Entry,
	text: string,
	sel: document.Selection,
	pending, total, budget: uint,
	reduced, at_before: bool,
}

@(private)
oracle_trim :: proc(o: ^Snapshot_Oracle) {
	for o.total > o.budget && len(o.done) + len(o.undone) != 0 {
		stack := &o.undone
		if len(o.done) != 0 do stack = &o.done
		o.total -= stack^[0].view.bytes
		copy(stack^[:], stack^[1:])
		resize(stack, len(stack^) - 1)
		o.reduced = true
	}
	if len(o.done) + len(o.undone) == 0 {
		o.pending, o.total, o.at_before = 0, 0, false
	}
}

@(private)
oracle_edit :: proc(o: ^Snapshot_Oracle, next: string, sel: document.Selection, bytes: uint, record: bool) {
	if !record && bytes != 0 && len(o.done) + len(o.undone) > 0 {
		o.pending += 24 + bytes
		o.total += 24 + bytes
		oracle_trim(o)
	} else if record && bytes != 0 {
		bridge: uint
		if len(o.done) > 0 {
			bridge = o.pending
			if o.at_before do bridge += o.undone[len(o.undone) - 1].bridge
		}
		for entry in o.undone do o.total -= entry.view.bytes
		clear(&o.undone)
		o.total -= o.pending
		o.pending, o.at_before = 0, false
		charge := 128 + bytes
		if charge + bridge > o.budget {
			clear(&o.done)
			o.total, o.reduced, bridge = 0, true, 0
		}
		if charge <= o.budget {
			append(&o.done, Snapshot_Entry{{o.text, next, o.sel, sel, charge + bridge}, bridge})
			o.total += charge + bridge
			oracle_trim(o)
		}
	}
	o.text, o.sel = next, sel
}

@(private)
oracle_restore :: proc(o: ^Snapshot_Oracle, undo: bool) -> bool {
	src, dst := &o.undone, &o.done
	if undo do src, dst = &o.done, &o.undone
	if len(src^) == 0 do return false
	entry := pop(src)
	append(dst, entry)
	o.text, o.sel = entry.view.after_doc, entry.view.after_sel
	if undo do o.text, o.sel = entry.view.before_doc, entry.view.before_sel
	o.total -= o.pending
	o.pending, o.at_before = 0, undo
	return true
}

@(test)
random_history_matches_whole_texts :: proc(t: ^testing.T) {
	tokens := [?]string{"", "x", "xy", "\n", "a longer replacement\n"}
	for budget in ([3]uint{300, 2000, 32 * 1024 * 1024}) {
		for seed in 1 ..= 20 {
			random := u64(seed)
			e := make_engine(t, "seed\n")
			defer engine_destroy(&e)
			h := &e.history
			h.budget = budget
			o := Snapshot_Oracle{text = "seed\n", budget = budget}
			defer delete(o.done)
			defer delete(o.undone)
			// lifetime: observer strings live in this arena until the step comparison ends.
			scratch: mem.Dynamic_Arena
			mem.dynamic_arena_init(&scratch, block_size = 256 * 1024, out_band_size = 128 * 1024)
			defer mem.dynamic_arena_destroy(&scratch)
			observer := mem.dynamic_arena_allocator(&scratch)
			owned: [500]string
			defer for text in owned do delete(text)
			for i in 0 ..< 500 {
				action := history_draw(&random, 7)
				kind := e.transition.kind
				switch action {
				case 0, 1, 2, 3:
					a, b := history_draw(&random, len(o.text) + 1), history_draw(&random, len(o.text) + 1)
					from, to := min(a, b), max(a, b)
					insert := tokens[history_draw(&random, len(tokens))]
					next, nerr := strings.concatenate({o.text[:from], insert, o.text[to:]})
					if !testing.expect(t, nerr == nil) do return
					owned[i] = next
					sel := document.Selection{uint(from), uint(from + len(insert))}
					record := action < 2
					oracle_edit(&o, next, sel, uint(to - from + len(insert)), record)
					ok, err := engine_apply_edit(&e, {uint(from), uint(to), insert}, sel, .Programmatic, record)
					if !testing.expect(t, ok && err == .None) do return
					kind = .Edit
				case 4:
					next := tokens[history_draw(&random, len(tokens))]
					// Independent ASCII common prefix and suffix lengths for the load charge.
					shared := min(len(o.text), len(next))
					start, end := 0, 0
					for start < shared && o.text[start] == next[start] do start += 1
					for end < shared - start && o.text[len(o.text) - end - 1] == next[len(next) - end - 1] do end += 1
					bytes := len(o.text) + len(next) - 2 * (start + end)
					oracle_edit(&o, next, {}, uint(bytes), false)
					if !testing.expect_value(t, engine_set_doc(&e, next), Error.None) do return
					kind = .Reset
				case 5, 6:
					undo := action == 5
					want := oracle_restore(&o, undo)
					restore_op := engine_undo if undo else engine_redo
					ok, err := restore_op(&e)
					if !testing.expect(t, ok == want && err == .None) do return
					if want do kind = .Reset
				}
				if !testing.expectf(t, engine_text(&e) == o.text && e.selection == o.sel &&
				                    h.total == o.total && h.pending_bytes == o.pending && h.reduced == o.reduced &&
				                    h.at_before == o.at_before && e.transition.kind == kind,
				                    "budget %d seed %d operation %d action %d", budget, seed, i, action) {
					return
				}
				for undo in ([2]bool{true, false}) {
					entries, ok := edit_texts.stack(h, engine_text(&e), undo, observer)
					want := o.done if undo else o.undone
					if !testing.expect(t, ok && len(entries) == len(want)) do return
					for view, index in entries {
						if !testing.expect(t, view == want[index].view) do return
					}
				}
				mem.dynamic_arena_reset(&scratch)
			}
		}
	}
}

@(test)
depth_is_never_below_the_snapshot_history :: proc(t: ^testing.T) {
	e := make_engine(t, "abc")
	defer engine_destroy(&e)
	e.history.budget = 2000
	old: document.History
	document.history_init(&old, 2000)
	defer document.history_destroy(&old)
	state: u64 = 719
	for _ in 0 ..< 500 {
		entry: document.History_Entry
		defer document.entry_destroy(&entry)
		action := history_draw(&state, 5)
		if action <= 2 {
			before := engine_text(&e)
			after, aerr := strings.concatenate({"x", before})
			if !testing.expect(t, aerr == nil) do return
			defer delete(after)
			if !testing.expect_value(t, document.entry_init(&entry, before, after, {}, {}), document.Error.None) do return
			if !testing.expect_value(t, document.history_push(&old, &entry), document.Error.None) do return
			ok, err := engine_apply_edit(&e, {0, 0, "x"}, {}, .Programmatic, true)
			if !testing.expect(t, ok && err == .None) do return
		} else {
			// Exercise the same restore while both histories have the requested entry.
			undo := action == 3
			move := document.history_undo if undo else document.history_redo
			found, err := move(&old, &entry)
			if !testing.expect_value(t, err, document.Error.None) do return
			if found {
				apply := engine_undo if undo else engine_redo
				ok, eerr := apply(&e)
				if !testing.expect(t, ok && eerr == .None) do return
			}
		}
		testing.expect(t, document.history_undo_depth(&e.history) >= document.history_undo_depth(&old))
		testing.expect(t, document.history_redo_depth(&e.history) >= document.history_redo_depth(&old))
	}
}

@(test)
budget_cases :: proc(t: ^testing.T) {
	for budget in ([2]uint{128, 129}) {
		e := make_engine(t, "")
		defer engine_destroy(&e)
		e.history.budget = budget
		ok, err := engine_insert_text(&e, "x")
		testing.expect(t, ok && err == .None)
		testing.expect_value(t, document.history_undo_depth(&e.history), uint(1 if budget == 129 else 0))
		testing.expect_value(t, e.history.reduced, budget == 128)
	}
	for budget in ([2]uint{288, 289}) {
		e := make_engine(t, "")
		defer engine_destroy(&e)
		e.history.budget = budget
		ok, err := engine_insert_text(&e, "x")
		testing.expect(t, ok && err == .None)
		ok, err = engine_apply_edit(&e, {1, 1, "1234567"}, {}, .Programmatic, false)
		testing.expect(t, ok && err == .None)
		ok, err = engine_insert_text(&e, "y")
		testing.expect(t, ok && err == .None)
		testing.expect_value(t, document.history_undo_depth(&e.history), uint(2 if budget == 289 else 1))
		testing.expect_value(t, e.history.total, uint(160 if budget == 288 else 289))
		testing.expect_value(t, e.history.reduced, budget == 288)
	}
	for budget in ([2]uint{199, 200}) {
		e := make_engine(t, "")
		defer engine_destroy(&e)
		e.history.budget = budget
		ok, err := engine_insert_text(&e, "x")
		testing.expect(t, ok && err == .None)
		text, terr := strings.repeat("z", 176)
		if !testing.expect(t, terr == nil) do return
		defer delete(text)
		pending, perr := document.edit_history_stage_pending(&e.history, 0, "", text)
		testing.expect_value(t, perr, document.Error.None)
		want := document.Edit_Pending_Kind.Keep if budget == 200 else .Drop
		testing.expect_value(t, pending.kind, want)
		ok, err = engine_apply_edit(&e, {0, 0, text}, {}, .Programmatic, false)
		testing.expect(t, ok && err == .None && e.history.reduced)
		testing.expect_value(t, e.history.total, uint(0))
	}
	// The edit itself fits, but its bridge does not. The entry becomes the oldest.
	e := make_engine(t, "")
	defer engine_destroy(&e)
	e.history.budget = 190
	ok, err := engine_insert_text(&e, "x")
	testing.expect(t, ok && err == .None)
	ok, err = engine_apply_edit(&e, {0, 0, "1234567"}, {}, .Programmatic, false)
	testing.expect(t, ok && err == .None)
	ok, err = engine_insert_text(&e, "12345678901234567890123456789012")
	testing.expect(t, ok && err == .None)
	v, found := document.edit_history_undo_at(&e.history, 0)
	testing.expect(t, found && v.bytes == 160 && len(v.bridge) == 0 && e.history.reduced)
}

// The backing allocator keeps retired blocks alive so a stale read is defined
// and sees poison even when the platform normally grows a buffer in place.
@(private)
// lifetime: Poison_Allocator owns the backing block until the test ends.
Poison_Allocation :: struct {
	data: rawptr,
	size, alignment: int,
}

@(private)
Poison_Allocator :: struct {
	backing: runtime.Allocator,
	blocks: [512]Poison_Allocation,
	count: int,
}

@(private)
poison_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) {
	p := (^Poison_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if p.count == len(p.blocks) do return nil, .Out_Of_Memory
		buf, err := p.backing.procedure(p.backing.data, .Alloc, size, alignment, nil, 0, loc)
		if err != nil do return nil, err
		p.blocks[p.count] = {raw_data(buf), size, alignment}
		p.count += 1
		if old != nil {
			prior := (cast([^]u8)old)[:old_size]
			copy(buf, prior)
			for &b in prior do b = 0xdd
		}
		return buf, nil
	case .Free:
		if old != nil {
			for &b in (cast([^]u8)old)[:old_size] do b = 0xdd
		}
		return nil, nil
	case:
		return p.backing.procedure(p.backing.data, mode, size, alignment, old, old_size, loc)
	}
}

@(private)
undo_test_marker :: proc(e: ^Engine) -> Error {
	fm := []decor.Line_Format{{pos = 1, style = decor.Line_Format_Style{gutter_marker = decor.Gutter_Marker{"mk", {0, 0, 1, 1}}}}}
	return engine_set_line_formats(e, "test", fm)
}

@(test)
insertion_may_borrow_anything :: proc(t: ^testing.T) {
	for mode in 0 ..< 9 {
		// lifetime: the test owns the poisoning allocator through engine_destroy.
		p := Poison_Allocator{backing = context.allocator}
		defer for block in p.blocks[:p.count] {
			p.backing.procedure(p.backing.data, .Free, 0, block.alignment, block.data, block.size, #location())
		}
		e: Engine
		if !testing.expect_value(t, engine_init(&e, "abcd", config_default(), {poison_proc, &p}, context.allocator), Error.None) do return
		defer engine_destroy(&e)
		kind := mode / 2
		record := mode % 2 == 0
		ok, err := engine_insert_text(&e, "r")
		if !testing.expect(t, ok && err == .None) do return
		insert: string
		switch kind {
		case 0:
			insert = engine_text(&e)[1:4]
		case 1:
			if !testing.expect_value(t, undo_test_marker(&e), Error.None) do return
			fm, found := decor.store_owner_formats(engine_decor(&e), "test")
			if !testing.expect(t, found && len(fm) == 1) do return
			marker, present := fm[0].style.gutter_marker.?
			if !testing.expect(t, present) do return
			insert = marker.text
		case 2:
			ok, err = engine_undo(&e)
			if !testing.expect(t, ok && err == .None) do return
			view, found := document.edit_history_redo_at(&e.history, 0)
			if !testing.expect(t, found) do return
			insert = view.inserted
		case 3, 4:
			ok, err = engine_apply_edit(&e, {0, 0, "12345678"}, {}, .Programmatic, false)
			if !testing.expect(t, ok && err == .None && len(e.history.text) == cap(e.history.text)) do return
			insert = string(e.history.text[:])
		}
		want, werr := strings.concatenate({insert, engine_text(&e)})
		if !testing.expect(t, werr == nil) do return
		defer delete(want)
		ptr := raw_data(e.history.text)
		if kind == 4 {
			testing.expect_value(t, engine_set_doc(&e, insert), Error.None)
			testing.expect_value(t, engine_text(&e), "12345678")
			testing.expect(t, raw_data(e.history.text) != ptr)
		} else {
			ok, err = engine_apply_edit(&e, {0, 0, insert}, {}, .Programmatic, record)
			testing.expect(t, ok && err == .None)
			testing.expect(t, engine_text(&e) == want, "borrowed insertion must survive staging")
			if kind == 3 && !record do testing.expect(t, raw_data(e.history.text) != ptr)
		}
	}
}

@(test)
refused_edit_leaves_everything :: proc(t: ^testing.T) {
	for action in 0 ..< 5 {
		for ordinal := 1; ; ordinal += 1 {
			// lifetime: deny outlives the engine that allocates through it.
			deny := Deny_One{backing = context.allocator, deny = ordinal}
			e: Engine
			if !testing.expect_value(t, engine_init(&e, "abc\ndef", config_default(), {deny_one_proc, &deny}, context.allocator), Error.None) do return
			defer engine_destroy(&e)
			ok, err := engine_insert_text(&e, "x")
			if !testing.expect(t, ok && err == .None) do return
			ok, err = engine_apply_edit(&e, {1, 1, "pq"}, {}, .Programmatic, false)
			if !testing.expect(t, ok && err == .None) do return
			ok, err = engine_insert_text(&e, "r")
			if !testing.expect(t, ok && err == .None) do return
			if action >= 3 {
				ok, err = engine_undo(&e)
				if !testing.expect(t, ok && err == .None) do return
				if action == 4 {
					ok, err = engine_undo(&e)
					if !testing.expect(t, ok && err == .None) do return
					ok, err = engine_redo(&e)
					if !testing.expect(t, ok && err == .None) do return
				}
				// A short load leaves exact capacity. Restoring the bridge then needs new room.
				if !testing.expect_value(t, engine_set_doc(&e, "s"), Error.None) do return
			} else {
				ok, err = engine_apply_edit(&e, {0, 0, "v"}, {}, .Programmatic, false)
				if !testing.expect(t, ok && err == .None) do return
			}
			if !testing.expect_value(t, undo_test_marker(&e), Error.None) do return
			engine_set_composition(&e, {1, 3}, true)
			before := full_snap(&e)
			formats, has_format := decor.store_owner_formats(engine_decor(&e), "test")
			if !testing.expect(t, has_format && len(formats) == 1) do return
			format := formats[0]
			store_revision := e.decor_store.revision
			index, ierr := slice.clone(e.doc.line_starts[:])
			if !testing.expect(t, ierr == nil) do return
			defer delete(index)
			pending_steps, perr := slice.clone(e.history.steps[:])
			if !testing.expect(t, perr == nil) do return
			defer delete(pending_steps)
			text_ptr, line_ptr := raw_data(e.doc.text), raw_data(e.doc.line_starts)
			pending := e.history.pending_bytes
			at_before := e.history.at_before
			words := string(e.history.text[:])
			saved, serr := strings.clone(words)
			if !testing.expect(t, serr == nil) do return
			defer delete(saved)
			total, reduced := e.history.total, e.history.reduced
			run :: proc(e: ^Engine, action: int) -> (bool, Error) {
				switch action {
				case 0, 1: return engine_apply_edit(e, {0, 1, "some\nmore\nlines\n"}, {2, 1}, .Programmatic, action == 0)
				case 2:
					err := engine_set_doc(e, "a changed\nbaseline\n")
					return err == .None, err
				case 3: return engine_undo(e)
				case 4: return engine_redo(e)
				}
				return false, .None
			}
			deny.enabled = true
			ok, err = run(&e, action)
			deny.enabled = false
			if ok {
				testing.expect_value(t, err, Error.None)
				testing.expect(t, ordinal > 1, "fixture makes at least one recoverable allocation")
				break
			}
			if !testing.expect_value(t, err, Error.Out_Of_Memory) do return
			testing.expect_value(t, full_snap(&e), before)
			testing.expect(t, raw_data(e.doc.text) == text_ptr && raw_data(e.doc.line_starts) == line_ptr)
			testing.expect(t, e.history.pending_bytes == pending && e.history.at_before == at_before)
			testing.expect(t, slice.equal(e.doc.line_starts[:], index) && slice.equal(e.history.steps[:], pending_steps))
			after_formats, present := decor.store_owner_formats(engine_decor(&e), "test")
			testing.expect(t, present && len(after_formats) == 1 && after_formats[0] == format &&
			               raw_data(after_formats) == raw_data(formats) && e.decor_store.revision == store_revision)
			testing.expect(t, string(e.history.text[:]) == saved && e.history.total == total && e.history.reduced == reduced)
			ok, err = run(&e, action)
			if !testing.expect(t, ok && err == .None) do return
		}
	}
}

@(test)
shared_payload_restores :: proc(t: ^testing.T) {
	for source_first in ([2]bool{false, true}) {
		e := make_engine(t, "abc")
		projection: Engine
		defer if e.ready do engine_destroy(&e)
		defer if projection.ready do engine_destroy(&projection)
		ok, err := engine_insert_text(&e, "x")
		if !testing.expect(t, ok && err == .None) do return
		ok, err = engine_apply_edit(&e, {0, 0, "z"}, {}, .Programmatic, false)
		if !testing.expect(t, ok && err == .None) do return
		if !testing.expect_value(t, engine_clone_projection(&projection, &e), Error.None) do return
		testing.expect(t, projection.history.done[0].edits == e.history.done[0].edits)
		ok, err = engine_undo(&e)
		testing.expect(t, ok && err == .None && engine_text(&e) == "abc")
		testing.expect_value(t, engine_text(&projection), "zxabc")
		ok, err = engine_undo(&projection)
		testing.expect(t, ok && err == .None && engine_text(&projection) == "abc")
		retire, keep := &projection, &e
		if source_first do retire, keep = &e, &projection
		engine_destroy(retire)
		ok, err = engine_redo(keep)
		testing.expect(t, ok && err == .None && engine_text(keep) == "xabc")
	}
}
