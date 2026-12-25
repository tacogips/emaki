#+build darwin
package main

// A committed edit costs as much at the end of a long text as of one twice as long, and
// edits anywhere keep the engine's bytes and selection equal to the control's. Nothing is
// saved: the window is closed with a discard.

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import editor "emaki:editor"
import fe "emaki:file_editor"
import fw "emaki:file_window"

// Every limit is independent of the length of the text.
SPAN_LIMIT :: 32 // converted bytes of one short edit
COMPARE_LIMIT :: 64
SCAN_LIMIT :: 1024
INDEX_LIMIT :: 1024
POINT_LIMIT :: 4

bounded_work :: proc(w: ^fw.File_Window, what: string, loc := #caller_location) {
	k := w.work
	ok :=
		k.full_syncs == 0 &&
		k.converted_bytes <= SPAN_LIMIT &&
		k.compared_bytes <= COMPARE_LIMIT &&
		k.scanned_bytes <= SCAN_LIMIT &&
		k.index_bytes <= INDEX_LIMIT &&
		k.index_points <= POINT_LIMIT &&
		k.caret_lookups == 1
	if !ok {
		fmt.eprintfln("acceptance: %s did unbounded work: %v", what, k)
	}
	expect(ok, "bounded work", loc)
}

// The position in bytes of a UTF-16 position, by a walk of the whole text.
byte_of :: proc(text: string, units: int) -> int {
	seen := 0
	for r, i in text {
		if seen >= units {
			return i
		}
		seen += 2 if r >= 0x10000 else 1
	}
	return len(text)
}

// The engine holds the control's bytes and, after an edit, its caret.
agrees :: proc(w: ^fw.File_Window, loc := #caller_location) -> bool {
	control := fw.window_text(w)
	live := live_bytes(w)
	location, length := fw.window_selection(w)
	selection := editor.engine_selection(fe.session_engine(&w.session))
	ok := control == live && int(selection.anchor) == byte_of(control, location) && int(selection.head) == byte_of(control, location + length)
	expect(ok, "the engine agrees with the control", loc)
	return ok
}

measured :: proc(w: ^fw.File_Window, text: string) {
	w.work = {}
	fw.window_insert(w, text)
	bounded_work(w, text)
	agrees(w)
}

end_edits :: proc(w: ^fw.File_Window) {
	measured(w, "a")
	measured(w, "🎉")
	measured(w, "é")
	// An input method commit at the end: nothing is converted while the text is marked.
	w.work = {}
	fw.window_mark(w, "にほん")
	expect(w.work.converted_bytes == 0 && fw.window_has_marked(w), "marked text stays in the control")
	fw.window_insert(w, "日本")
	bounded_work(w, "input method commit")
	agrees(w)
}

mixed_edits :: proc(w: ^fw.File_Window) {
	inserts := [?]string{"", "x", "🎉", "é✓", "\n", "日本語テキスト", "", strings.repeat("ab😀", 200, context.temp_allocator)}
	state := u64(20261226)
	next :: proc(state: ^u64, n: int) -> int {
		state^ = state^ * 6364136223846793005 + 1442695040888963407
		return int((state^ >> 33) % u64(n))
	}
	// The text grows and shrinks across many checkpoints of the index.
	for round in 0 ..< 300 {
		control := fw.window_text(w)
		// pick positions on scalar boundaries
		at := next(&state, len(control) + 1)
		for at < len(control) && !utf8.rune_start(control[at]) {
			at += 1
		}
		span := next(&state, 4) == 0 ? next(&state, 700) : next(&state, 4)
		to := min(len(control), at + span)
		for to < len(control) && !utf8.rune_start(control[to]) {
			to += 1
		}
		location, length := units_of(control[:at]), units_of(control[at:to])
		text := inserts[next(&state, len(inserts))]
		if length == 0 && text == "" {
			text = "y"
		}
		fw.window_select(w, location, length)
		w.work = {}
		fw.window_insert(w, text)
		wanted := strings.concatenate({control[:at], text, control[to:]}, context.temp_allocator)
		if live_bytes(w) != wanted || !agrees(w) || w.work.full_syncs != 0 {
			fmt.eprintfln("acceptance: round %d at %d..%d insert %d bytes: %v", round, at, to, len(text), w.work)
			expect(false, "mixed edit")
			return
		}
		free_all(context.temp_allocator)
	}
	expect(true, "mixed edits")
}

units_of :: proc(text: string) -> (units: int) {
	for r in text {
		units += 2 if r >= 0x10000 else 1
	}
	return
}

bounded_sync :: proc(root: string) {
	argv := []string{"file-window", "other.txt"}
	s := &harness.script
	w := &harness.window
	expect(open_window(root, argv) == .None, "open for the work limits")
	if w.phase != .Live {
		return
	}
	block := strings.repeat("abcdefg\n", 2048)
	defer delete(block)
	fw.window_select_all(w)
	fw.window_insert(w, block)
	fw.window_insert(w, "w") // warm-up
	end_edits(w) // N
	fw.window_insert(w, block)
	fw.window_insert(w, "w")
	end_edits(w) // 2N

	// The control for the counters: an unknown range converts and compares everything.
	bytes := len(live_bytes(w))
	fw.window_forget_edit_range(w)
	w.work = {}
	fw.window_insert(w, "z")
	expect(w.work.full_syncs == 1 && w.work.converted_bytes >= bytes && w.work.compared_bytes >= 2 * bytes, "full sync is counted")
	agrees(w)
	fw.window_insert(w, "w") // the index is rebuilt once, then edits are bounded again
	measured(w, "w")

	mixed_edits(w)

	// A rejected edit restores the engine's text, and the next edit is bounded again.
	before := strings.clone(live_bytes(w))
	defer delete(before)
	fw.window_insert_unpaired(w)
	expect(live_bytes(w) == before && fw.window_text(w) == before, "a rejected edit is rolled back")
	expect(strings.contains(fw.window_status(w), "Edit rejected"), "the rejection is shown")
	fw.window_select(w, units_of(before), 0)
	measured(w, "r") // an end edit: an earlier one also moves the later checkpoints

	s.discard = .Accept
	invoke(w, .Close)
	expect(prompts(s) == "discard", "discard approval")
	finish(w, root)
}
