#+test
#+build darwin
package file_editor_tests

import "core:strings"
import "core:testing"
import "../../odin/document"
import ed "../../odin/editor"
import fe "../../odin/file_editor"
import hl "../../odin/highlight"
import fx "fixture"

// The smoke script of the original app, step by step: open hello.ts, edit, save, deferred
// write with a newer edit, declined discard, failing write, cancelled Save As, retry.
@(test)
smoke_flow_keeps_edits_across_pending_and_failed_saves :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "hello.ts", "const a = 1;\n")
	if !start(t, &w) {return}
	testing.expect_value(t, fe.session_title(&w.s), "Untitled — emaki")
	w.f.open_pick = fx.pick(path_of(&w, "hello.ts"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Done)
	testing.expect_value(t, ed.engine_language(fe.session_engine(&w.s)), hl.Language_Id.TypeScript)
	testing.expect_value(t, fe.session_title(&w.s), "hello.ts — emaki")

	append_text(t, &w, "// edit")
	testing.expect(t, strings.contains(fe.session_title(&w.s), "•"))
	out := fe.dispatch(&w.s, fe.Cmd_Save{})
	expect_outcome(t, out, .Done)
	testing.expect_value(t, out.status, "Saved")
	testing.expect_value(t, disk(&w, "hello.ts"), "const a = 1;\n// edit")
	testing.expect(t, !fe.session_dirty(&w.s))

	// Deferred write: A is captured, B is typed afterwards and stays unsaved.
	append_text(t, &w, " A")
	ticket, begun := fe.begin_save(&w.s, .Save)
	expect_outcome(t, begun, .Pending)
	append_text(t, &w, " B")
	w.f.discard = .Decline
	closed := fe.dispatch(&w.s, fe.Cmd_Close{})
	expect_outcome(t, closed, .Vetoed)
	testing.expect_value(t, closed.close, fe.Close_Permission.Denied)
	testing.expect(t, fe.session_pending(&w.s)) // a veto leaves the save pending
	out = fe.finish_save(&w.s, ticket)
	expect_outcome(t, out, .Done)
	testing.expect_value(t, out.status, "Saved (newer edits unsaved)")
	testing.expect_value(t, disk(&w, "hello.ts"), "const a = 1;\n// edit A")
	testing.expect_value(t, text_of(&w), "const a = 1;\n// edit A B")
	testing.expect(t, fe.session_dirty(&w.s))
	testing.expect(t, strings.contains(fe.session_title(&w.s), "•"))

	// Declined New keeps title and text.
	before := snap(&w)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_New{}), .Vetoed)
	expect_snap(t, &w, before)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
	testing.expect_value(t, disk(&w, "hello.ts"), "const a = 1;\n// edit A B")
	testing.expect(t, !fe.session_dirty(&w.s))

	// A failed write keeps the edits, the binding, the language and the dirty state.
	fe.session_faults(&w.s).fail_stage = true
	append_text(t, &w, " C")
	before = snap(&w)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Write)
	expect_snap(t, &w, before)
	testing.expect_value(t, disk(&w, "hello.ts"), "const a = 1;\n// edit A B")
	testing.expect_value(t, ed.engine_language(fe.session_engine(&w.s)), hl.Language_Id.TypeScript)
	fe.session_faults(&w.s).fail_stage = false

	// Cancelled Save As: no write, nothing changes.
	fx.clear_log(&w.f)
	w.f.save_pick = fx.cancelled()
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Cancelled)
	testing.expect_value(t, fx.calls(&w.f), "pick_save:hello.ts")
	expect_snap(t, &w, before)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
	testing.expect_value(t, disk(&w, "hello.ts"), "const a = 1;\n// edit A B C")
	testing.expect(t, !fe.session_dirty(&w.s))
	testing.expect_value(t, len(fx.names(w.root, "")), 1) // no staging residue
}

@(test)
save_as_moves_the_binding_switches_language_and_keeps_history :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !start(t, &w) {return}
	append_text(t, &w, "fn main() {}\n")
	e := fe.session_engine(&w.s)
	ed.engine_set_selection(e, {3, 7})
	// Untitled Save falls through to Save As and suggests untitled.txt.
	w.f.save_pick = fx.pick(path_of(&w, "b.rs"))
	out := fe.dispatch(&w.s, fe.Cmd_Save{})
	expect_outcome(t, out, .Done)
	testing.expect_value(t, fx.calls(&w.f), strings.concatenate({"pick_save:untitled.txt,confirm_save:", path_of(&w, "b.rs")}, context.temp_allocator))
	testing.expect_value(t, disk(&w, "b.rs"), "fn main() {}\n")
	e = fe.session_engine(&w.s)
	testing.expect_value(t, ed.engine_language(e), hl.Language_Id.Rust)
	testing.expect_value(t, ed.engine_selection(e), document.Selection{3, 7})
	testing.expect(t, document.history_undo_depth(ed.engine_history(e)) > 0)
	testing.expect(t, !fe.session_dirty(&w.s))
	rel, bound := fe.session_path(&w.s)
	testing.expect(t, bound)
	testing.expect_value(t, rel, "b.rs")
	applied, _ := ed.engine_undo(e)
	testing.expect(t, applied)
	testing.expect_value(t, text_of(&w), "")
	testing.expect(t, fe.session_dirty(&w.s)) // undo past the saved snapshot is dirty
	applied, _ = ed.engine_redo(e)
	testing.expect(t, applied)
	testing.expect(t, !fe.session_dirty(&w.s)) // back at the snapshot reads clean

	// Changed suffix with newer edits typed after the capture.
	fx.clear_log(&w.f)
	w.f.save_pick = fx.pick(path_of(&w, "c.md"))
	ticket, begun := fe.begin_save(&w.s, .Save_As)
	expect_outcome(t, begun, .Pending)
	testing.expect_value(t, fx.calls(&w.f), strings.concatenate({"pick_save:b.rs,confirm_save:", path_of(&w, "c.md")}, context.temp_allocator))
	append_text(t, &w, "more\n")
	out = fe.finish_save(&w.s, ticket)
	expect_outcome(t, out, .Done)
	testing.expect_value(t, out.status, "Saved (newer edits unsaved)")
	e = fe.session_engine(&w.s)
	testing.expect_value(t, ed.engine_language(e), hl.Language_Id.Markdown)
	testing.expect_value(t, text_of(&w), "fn main() {}\nmore\n")
	testing.expect_value(t, disk(&w, "c.md"), "fn main() {}\n")
	testing.expect(t, fe.session_dirty(&w.s))
	rel, _ = fe.session_path(&w.s)
	testing.expect_value(t, rel, "c.md")
	// Manual language changes keep the baseline.
	testing.expect_value(t, ed.engine_set_language(e, .PlainText), ed.Error.None)
	testing.expect(t, fe.session_dirty(&w.s))
	testing.expect_value(t, ed.engine_clean_baseline(e), "fn main() {}\n")
}

@(test)
japanese_edits_undo_veto_save_close_and_reopen :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !start(t, &w) {return}
	append_text(t, &w, "日本語 ✓ 🎉\n")
	e := fe.session_engine(&w.s)
	ed.engine_set_selection(e, {3, 6}) // 本
	applied, err := ed.engine_insert_text(e, "X")
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, text_of(&w), "日X語 ✓ 🎉\n")
	ed.engine_undo(e)
	testing.expect_value(t, text_of(&w), "日本語 ✓ 🎉\n")
	ed.engine_redo(e)
	testing.expect_value(t, text_of(&w), "日X語 ✓ 🎉\n")

	// Unresolved composition blocks a save and leaves everything alone.
	ed.engine_set_composition(e, document.Range{0, 3}, true)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Composing)
	ed.engine_set_composition(e, document.Range{}, false)

	w.f.discard = .Decline
	w.f.open_pick = fx.pick(path_of(&w, "nothing.txt"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Vetoed)
	testing.expect_value(t, fx.count(&w.f, "pick_open"), 0)
	out := fe.dispatch(&w.s, fe.Cmd_Close{})
	expect_outcome(t, out, .Vetoed)
	testing.expect_value(t, out.close, fe.Close_Permission.Denied)

	w.f.save_pick = fx.pick(path_of(&w, "j.txt"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Done)
	discards := fx.count(&w.f, "confirm_discard")
	out = fe.dispatch(&w.s, fe.Cmd_Close{})
	testing.expect(t, out.kind == .Done && out.close == .Approved)
	testing.expect_value(t, fx.count(&w.f, "confirm_discard"), discards) // clean never asks
	testing.expect(t, fe.session_closed(&w.s))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Closed)
	testing.expect_value(t, disk(&w, "j.txt"), "日X語 ✓ 🎉\n")

	// A fresh session reads exactly the saved bytes.
	if !restart(t, &w, {"bin", "j.txt"}) {return}
	testing.expect_value(t, text_of(&w), "日X語 ✓ 🎉\n")
	testing.expect(t, !fe.session_dirty(&w.s))
}

@(test)
external_changes_block_current_saves_and_keep_edits :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "one\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	append_text(t, &w, "x")
	before := snap(&w)

	// Same length rewrite by another process.
	fx.put(w.root, "a.txt", "TWO\n")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Changed)
	testing.expect_value(t, disk(&w, "a.txt"), "TWO\n")
	expect_snap(t, &w, before)
	testing.expect_value(t, ed.engine_clean_baseline(fe.session_engine(&w.s)), "one\n")

	// Replacement by an object with equal bytes and a new identity.
	fx.put(w.root, "a.txt", "one\n")
	fx.put(w.root, "swap.tmp", "one\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	append_text(t, &w, "x")
	fx.rename(w.root, "swap.tmp", "a.txt")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Changed)
	testing.expect_value(t, disk(&w, "a.txt"), "one\n")

	// Deleted target.
	fx.put(w.root, "a.txt", "one\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	append_text(t, &w, "x")
	fx.remove(w.root, "a.txt")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Changed)
	testing.expect(t, !fx.exists(w.root, "a.txt"))

	// Replaced parent: the walk no longer reaches the retained directory.
	fx.mkdir(w.root, "d")
	fx.put(w.root, "d/f.txt", "in\n")
	if !restart(t, &w, {"bin", "d/f.txt"}) {return}
	append_text(t, &w, "x")
	fx.rename(w.root, "d", "d.old")
	fx.mkdir(w.root, "d")
	fx.put(w.root, "d/f.txt", "in\n")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Replaced)
	testing.expect_value(t, disk(&w, "d/f.txt"), "in\n")
	testing.expect_value(t, disk(&w, "d.old/f.txt"), "in\n")

	// A hard link present at open time cannot be replaced without losing the link.
	fx.put(w.root, "h.txt", "h\n")
	fx.hard_link(w.root, "h.txt", "h2.txt")
	if !restart(t, &w, {"bin", "h.txt"}) {return}
	append_text(t, &w, "x")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Unsupported_Metadata)
	testing.expect_value(t, disk(&w, "h.txt"), "h\n")
	testing.expect_value(t, disk(&w, "h2.txt"), "h\n")
}

@(test)
save_as_needs_its_own_consent_and_never_uses_open_authority :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "t.txt", "old\n")
	fx.put(w.root, "sentinel.txt", "keep\n")
	if !start(t, &w) {return}
	append_text(t, &w, "new\n")
	w.f.save_pick = fx.pick(path_of(&w, "t.txt"))

	// Open confirmation cannot stand in for the save approval.
	w.f.open_ok = .Accept
	w.f.save_ok = .Decline
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Cancelled)
	testing.expect_value(t, disk(&w, "t.txt"), "old\n")
	testing.expect_value(t, fx.count(&w.f, strings.concatenate({"confirm_open:", path_of(&w, "t.txt")}, context.temp_allocator)), 0)

	// Existing target needs explicit overwrite consent as well.
	w.f.save_ok = .Accept
	w.f.overwrite = .Decline
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Cancelled)
	testing.expect_value(t, disk(&w, "t.txt"), "old\n")
	w.f.overwrite = .Failed
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Callback_Failed)
	testing.expect_value(t, disk(&w, "t.txt"), "old\n")

	// The target changing between pick and consent is refused.
	w.f.overwrite = .Accept
	w.f.on_save_ok = proc(f: ^fx.Fixture) {
		host_world := (^World)(f.user)
		fx.put(host_world.root, "t.txt", "ext\n")
	}
	w.f.user = &w
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Changed)
	testing.expect_value(t, disk(&w, "t.txt"), "ext\n")
	w.f.on_save_ok = nil

	// Accepted: replaced although the open document's baseline never matched it.
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Done)
	testing.expect_value(t, disk(&w, "t.txt"), "new\n")
	testing.expect_value(t, disk(&w, "sentinel.txt"), "keep\n")
	rel, bound := fe.session_path(&w.s)
	testing.expect(t, bound && rel == "t.txt")

	// Create-only: a squatter appearing before the rename wins and the save fails.
	append_text(t, &w, "more\n")
	w.f.save_pick = fx.pick(path_of(&w, "fresh.txt"))
	fe.session_faults(&w.s).user = &w
	fe.session_faults(&w.s).before_rename = proc(user: rawptr) {
		host_world := (^World)(user)
		fx.put(host_world.root, "fresh.txt", "squatter\n")
	}
	before := snap(&w)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Conflict)
	testing.expect_value(t, disk(&w, "fresh.txt"), "squatter\n")
	expect_snap(t, &w, before)
	fe.session_faults(&w.s).before_rename = nil
	names := fx.names(w.root, "")
	testing.expect_value(t, len(names), 3) // fresh.txt, sentinel.txt, t.txt and no staging entry
}

@(test)
injected_write_faults_leave_disk_unchanged_or_block_further_saves :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	f := fe.session_faults(&w.s)

	// Short writes complete.
	f.write = proc(user: rawptr, fd: i32, buf: rawptr, n: int) -> int {
		return int(fx.c_write(fd, buf, 1))
	}
	append_text(t, &w, "short")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
	testing.expect_value(t, disk(&w, "a.txt"), "a\nshort")
	f.write = nil

	for kind in 0 ..< 3 {
		append_text(t, &w, "!")
		before := snap(&w)
		switch kind {
		case 0:
			f.fail_fsync = true
		case 1:
			f.fail_rename = true
		case 2:
			f.fail_stage = true
		}
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Write)
		f.fail_fsync, f.fail_rename, f.fail_stage = false, false, false
		testing.expect_value(t, disk(&w, "a.txt"), "a\nshort")
		expect_snap(t, &w, before)
		testing.expect_value(t, len(fx.names(w.root, "")), 1) // owned staging is removed
		ed.engine_undo(fe.session_engine(&w.s))
		fe.session_sync(&w.s)
	}

	// Verification uncertainty after publication blocks the binding until it is reopened.
	append_text(t, &w, "?")
	f.fail_verify = true
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
	f.fail_verify = false
	testing.expect(t, fe.session_save_blocked(&w.s))
	testing.expect(t, fe.session_dirty(&w.s))
	published := disk(&w, "a.txt")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
	testing.expect_value(t, disk(&w, "a.txt"), published)
	expect_save_as_blocked(t, &w, published)
	// Reopening requires a discard decision and fresh authority.
	w.f.open_pick = fx.pick(path_of(&w, "a.txt"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Done)
	testing.expect(t, !fe.session_save_blocked(&w.s))
	testing.expect(t, !fe.session_dirty(&w.s))

	// A different destination is still usable while the binding is blocked.
	append_text(t, &w, "#")
	f.fail_verify = true
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
	f.fail_verify = false
	w.f.save_pick = fx.pick(path_of(&w, "other.txt"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Done)
	testing.expect(t, !fe.session_save_blocked(&w.s))
	testing.expect_value(t, disk(&w, "other.txt"), text_of(&w))

	expect_recovery_elsewhere(t)
	expect_missing_equivalents_blocked(t)
	expect_alias_publication_blocked(t)
}

// Saves a new edit of `name` with a verification fault, leaving the binding blocked.
@(private = "file")
block_binding :: proc(t: ^testing.T, w: ^World, name: string) -> bool {
	fx.put(w.root, name, "a\n")
	if !restart(t, w, {"bin", name}) {return false}
	append_text(t, w, "mine\n")
	f := fe.session_faults(&w.s)
	f.fail_verify = true
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
	f.fail_verify = false
	return testing.expect(t, fe.session_save_blocked(&w.s))
}

// With the bound file moved aside and the destination absent, a different name still recovers.
@(private = "file")
expect_recovery_elsewhere :: proc(t: ^testing.T) {
	for dest in ([]string{"rescue.txt", "\u6551\u51fa.txt"}) {
		w: World
		if !world_begin(t, &w) {return}
		defer world_end(&w)
		if !block_binding(t, &w, "\u539f\u7a3f.txt") {return}
		testing.expect(t, fx.rename(w.root, "\u539f\u7a3f.txt", "moved.bin"))
		moved := disk(&w, "moved.bin")
		w.f.save_pick = fx.pick(path_of(&w, dest))
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Done)
		testing.expect_value(t, disk(&w, dest), text_of(&w))
		testing.expect_value(t, disk(&w, "moved.bin"), moved)
		testing.expect(t, !fe.session_dirty(&w.s))
		testing.expect(t, !fe.session_save_blocked(&w.s))
		rel, bound := fe.session_path(&w.s)
		testing.expect(t, bound && rel == dest)
	}
}

// Spellings the volume would join stay refused even when neither entry exists.
@(private = "file")
expect_missing_equivalents_blocked :: proc(t: ^testing.T) {
	Pair :: struct {
		bound, other: string,
	}
	pairs := []Pair{
		{"\u00e9.txt", "e\u0301.txt"}, // composed and decomposed
		{"e\u0301.txt", "\u00c9.TXT"},
		{"stra\u00dfe.txt", "STRASSE.TXT"}, // full case folding
		{"\ud55c.txt", "\u1112\u1161\u11ab.txt"}, // Hangul syllable and jamo
		{"q\u0307\u0323.txt", "q\u0323\u0307.txt"}, // combining mark order
		{"\u212a.txt", "k.txt"}, // Kelvin sign
	}
	for pair in pairs {
		w: World
		if !world_begin(t, &w) {return}
		defer world_end(&w)
		// Only pairs the volume itself joins can be asserted.
		fx.put(w.root, pair.bound, "x")
		joined := fx.exists(w.root, pair.other)
		testing.expect(t, fx.remove(w.root, pair.bound))
		if !joined {continue}
		if !block_binding(t, &w, pair.bound) {return}
		testing.expect(t, fx.remove(w.root, pair.bound))
		w.f.save_pick = fx.pick(path_of(&w, pair.other))
		fx.clear_log(&w.f)
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Post_Publish)
		testing.expectf(t, len(fx.names(w.root, "")) == 0, "%q wrote %q", pair.bound, pair.other)
	}
}

// A failed verification of a Save As that names the bound file by another spelling blocks the
// binding, because the destination may have changed.
@(private = "file")
expect_alias_publication_blocked :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	if !fx.exists(w.root, "A.TXT") {return} // a case-sensitive volume
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	append_text(t, &w, "mine\n")
	f := fe.session_faults(&w.s)
	f.fail_verify = true
	w.f.save_pick = fx.pick(path_of(&w, "A.TXT"))
	before := snap(&w)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Post_Publish)
	f.fail_verify = false
	testing.expect(t, fe.session_save_blocked(&w.s))
	expect_snap(t, &w, before)
	testing.expect(t, before.dirty && before.rel == "a.txt")
	append_text(t, &w, "again\n")
	published := disk(&w, "a.txt")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
	for name in ([]string{"a.txt", "A.TXT"}) {
		w.f.save_pick = fx.pick(path_of(&w, name))
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Post_Publish)
		testing.expect_value(t, disk(&w, "a.txt"), published)
	}
	w.f.open_pick = fx.pick(path_of(&w, "a.txt"))
	w.f.discard = .Accept
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Done)
	testing.expect(t, !fe.session_save_blocked(&w.s))
}

// Save As is not a way around the block: the bound destination is refused in every spelling, even
// after another inode took its place or it disappeared.
@(private = "file")
expect_save_as_blocked :: proc(t: ^testing.T, w: ^World, published: string) {
	w.f.save_pick = fx.pick(path_of(w, "a.txt"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Post_Publish)
	testing.expect_value(t, disk(w, "a.txt"), published)
	upper := fx.exists(w.root, "A.TXT") // a case-insensitive volume
	if upper {
		w.f.save_pick = fx.pick(path_of(w, "A.TXT"))
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Post_Publish)
		testing.expect_value(t, disk(w, "a.txt"), published)
	}
	// Another inode at the same name, then no entry at all.
	testing.expect(t, fx.put(w.root, "swap", "external\n") && fx.rename(w.root, "swap", "a.txt"))
	w.f.save_pick = fx.pick(path_of(w, "a.txt"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Post_Publish)
	testing.expect_value(t, disk(w, "a.txt"), "external\n")
	testing.expect(t, fx.remove(w.root, "a.txt"))
	for name in ([]string{"a.txt", "A.TXT"}) {
		if name != "a.txt" && !upper {
			continue
		}
		w.f.save_pick = fx.pick(path_of(w, name))
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Post_Publish)
		testing.expect(t, !fx.exists(w.root, "a.txt"))
	}
	testing.expect(t, fx.put(w.root, "a.txt", published))
}

// A replacement must not change the group or drop file flags, before or after the rename.
@(test)
replacement_keeps_group_and_flags_or_reports_it :: proc(t: ^testing.T) {
	Drift :: struct {
		phase: fe.Meta_Phase,
		gid:   bool,
	}
	for phase in ([]fe.Meta_Phase{.Existing, .Staged, .Published}) {
		for gid in ([]bool{true, false}) {
			// The group of the destination itself is the one to keep, so it cannot mismatch.
			if phase == .Existing && gid {
				continue
			}
			w: World
			if !world_begin(t, &w) {return}
			defer world_end(&w)
			fx.put(w.root, "a.txt", "a\n")
			if !restart(t, &w, {"bin", "a.txt"}) {return}
			drift := Drift{phase, gid}
			f := fe.session_faults(&w.s)
			f.user = &drift
			f.meta = proc(user: rawptr, phase: fe.Meta_Phase, gid, flags: ^u32) {
				d := (^Drift)(user)
				if phase != d.phase {
					return
				}
				if d.gid {
					gid^ += 1
				} else {
					flags^ |= 0x8000 // UF_HIDDEN
				}
			}
			append_text(t, &w, "more")
			if phase == .Published {
				expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
				testing.expect(t, fe.session_save_blocked(&w.s))
			} else {
				expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Unsupported_Metadata)
				testing.expect_value(t, disk(&w, "a.txt"), "a\n")
			}
			testing.expect_value(t, len(fx.names(w.root, "")), 1) // owned staging is removed
		}
	}
	// A normal replacement still works.
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	append_text(t, &w, "more")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
	testing.expect_value(t, disk(&w, "a.txt"), "a\nmore")
}

// Confirmation accepts unrelated activity in the parent, but not another parent or leaf.
@(test)
confirmation_ignores_siblings_and_refuses_replaced_entries :: proc(t: ^testing.T) {
	Change :: enum {
		Sibling,
		Parent,
		Leaf,
	}
	State :: struct {
		w:      ^World,
		change: Change,
	}
	apply :: proc(f: ^fx.Fixture) {
		s := (^State)(f.user)
		root := s.w.root
		switch s.change {
		case .Sibling:
			fx.put(root, "d/sibling", "x")
		case .Parent:
			fx.rename(root, "d", "d-old")
			fx.mkdir(root, "d")
			fx.put(root, "d/a.txt", "same\n")
		case .Leaf:
			fx.put(root, "d/swap", "same\n")
			fx.rename(root, "d/swap", "d/a.txt")
		}
	}
	for save_as in ([]bool{false, true}) {
		for change in Change {
			w: World
			if !world_begin(t, &w) {return}
			defer world_end(&w)
			fx.mkdir(w.root, "d")
			fx.put(w.root, "d/a.txt", "same\n")
			if !start(t, &w) {return}
			state := State{&w, change}
			w.f.user = &state
			out: fe.Outcome
			if save_as {
				append_text(t, &w, "mine\n")
				w.f.save_pick = fx.pick(path_of(&w, "d/a.txt"))
				w.f.on_save_ok = apply
				out = fe.dispatch(&w.s, fe.Cmd_Save_As{})
			} else {
				w.f.on_open_ok = apply
				out = fe.dispatch(&w.s, fe.Cmd_Open_Named{path = "d/a.txt"})
			}
			if change == .Sibling {
				expect_outcome(t, out, .Done)
			} else {
				expect_outcome(t, out, .Failed, .Changed)
				testing.expect_value(t, disk(&w, "d/a.txt"), "same\n")
			}
		}
	}
}

@(test)
tickets_are_single_use_session_bound_and_cancelled_by_close :: proc(t: ^testing.T) {
	w, other: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !world_begin(t, &other) {return}
	defer world_end(&other)
	if !start(t, &w) || !start(t, &other) {return}
	w.f.save_pick = fx.pick(path_of(&w, "n.txt"))
	other.f.save_pick = fx.pick(path_of(&other, "n.txt"))
	append_text(t, &w, "w")
	append_text(t, &other, "o")

	zero := fe.finish_save(&w.s, {})
	expect_outcome(t, zero, .Failed, .Stale)
	ticket, begun := fe.begin_save(&w.s, .Save_As)
	expect_outcome(t, begun, .Pending)
	otk, _ := fe.begin_save(&other.s, .Save_As)
	// A ticket of another session, a forged generation and a forged id change nothing.
	expect_outcome(t, fe.finish_save(&w.s, fe.Ticket{owner = otk.owner, id = ticket.id, gen = ticket.gen}), .Failed, .Stale)
	expect_outcome(t, fe.finish_save(&w.s, fe.Ticket{owner = ticket.owner, id = ticket.id, gen = ticket.gen + 1}), .Failed, .Stale)
	expect_outcome(t, fe.finish_save(&w.s, fe.Ticket{owner = ticket.owner, id = ticket.id + 1, gen = ticket.gen}), .Failed, .Stale)
	testing.expect(t, fe.session_pending(&w.s))
	testing.expect(t, !fx.exists(w.root, "n.txt"))
	// File commands and a second save are busy while one is pending.
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_New{}), .Failed, .Busy)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Busy)
	_, again := fe.begin_save(&w.s, .Save_As)
	expect_outcome(t, again, .Failed, .Busy)

	expect_outcome(t, fe.finish_save(&w.s, ticket), .Done)
	testing.expect_value(t, disk(&w, "n.txt"), "w")
	expect_outcome(t, fe.finish_save(&w.s, ticket), .Failed, .Stale) // repeated

	// An approved close cancels pending work and the ticket is dead.
	append_text(t, &w, "2")
	ticket, begun = fe.begin_save(&w.s, .Save)
	expect_outcome(t, begun, .Pending)
	w.f.discard = .Accept
	out := fe.dispatch(&w.s, fe.Cmd_Close{})
	testing.expect(t, out.kind == .Done && out.close == .Approved)
	testing.expect(t, !fe.session_pending(&w.s))
	expect_outcome(t, fe.finish_save(&w.s, ticket), .Failed, .Closed)
	testing.expect_value(t, disk(&w, "n.txt"), "w")
	// Destroy with a pending save of the other session releases it without a write.
	testing.expect_value(t, fe.session_destroy(&other.s), fe.Error.None)
	other.up = false
	testing.expect(t, !fx.exists(other.root, "n.txt"))
}

@(test)
callbacks_cannot_reenter_or_destroy_the_session :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	append_text(t, &w, "d")
	Probe :: struct {
		w:       ^World,
		nested:  fe.Outcome,
		saved:   fe.Outcome,
		destroy: fe.Error,
	}
	probe := Probe {
		w = &w,
	}
	w.f.user = &probe
	w.f.on_discard = proc(f: ^fx.Fixture) {
		p := (^Probe)(f.user)
		p.nested = fe.dispatch(&p.w.s, fe.Cmd_Save{})
		_, p.saved = fe.begin_save(&p.w.s, .Save)
		p.destroy = fe.session_destroy(&p.w.s)
	}
	w.f.discard = .Decline
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_New{}), .Vetoed)
	expect_outcome(t, probe.nested, .Failed, .Reentrant)
	expect_outcome(t, probe.saved, .Failed, .Reentrant)
	testing.expect_value(t, probe.destroy, fe.Error.Reentrant)
	testing.expect_value(t, text_of(&w), "a\nd")
	testing.expect(t, !fe.session_pending(&w.s))
	// Teardown works afterwards and is idempotent.
	w.f.on_discard = nil
	testing.expect_value(t, fe.session_destroy(&w.s), fe.Error.None)
	testing.expect_value(t, fe.session_destroy(&w.s), fe.Error.None)
	w.up = false
}

// publish_title runs from session_init and session_sync outside dispatch. The title callback is
// still a host callback, so nested dispatch, begin_save and destroy must be rejected there too.
Title_Probe :: struct {
	s:     ^fe.Session,
	calls: int,
	bad:   int,
}

title_probe_cb :: proc(user: rawptr, title: string) -> bool {
	p := (^Title_Probe)(user)
	p.calls += 1
	nested := fe.dispatch(p.s, fe.Cmd_Save{})
	_, saved := fe.begin_save(p.s, .Save)
	destroy := fe.session_destroy(p.s)
	if nested.kind != .Failed || nested.err != .Reentrant || saved.kind != .Failed || saved.err != .Reentrant || destroy != .Reentrant {
		p.bad += 1
	}
	return true
}

@(test)
title_callback_cannot_reenter_during_init_and_sync :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	probe := Title_Probe {
		s = &w.s,
	}
	host := fx.host_of(&w.f)
	host.user = &probe
	host.set_title = title_probe_cb
	cfg := fe.Config {
		root = w.root,
		cwd  = w.root,
		argv = {"bin", "a.txt"},
		host = host,
	}
	if !testing.expect_value(t, fe.session_init(&w.s, cfg, context.allocator), fe.Error.None) {return}
	w.up = true
	testing.expect(t, probe.calls > 0, "init published a title")
	testing.expect_value(t, probe.bad, 0)
	testing.expect_value(t, text_of(&w), "a\n")
	after_init := probe.calls
	append_text(t, &w, "d") // session_sync publishes the dirty title
	testing.expect(t, probe.calls > after_init, "sync published a title")
	testing.expect_value(t, probe.bad, 0)
	testing.expect_value(t, text_of(&w), "a\nd")
	testing.expect(t, fe.session_dirty(&w.s))
	_, bound := fe.session_path(&w.s)
	testing.expect(t, bound)
}

@(test)
moved_parent_before_publication_is_rejected :: proc(t: ^testing.T) {
	cases := [2]bool{false, true}
	for create in cases {
		w: World
		if !world_begin(t, &w) {return}
		testing.expect(t, fx.mkdir(w.root, "d"))
		if !create {fx.put(w.root, "d/f", "old")}
		if create {if !start(t, &w) {world_end(&w); return}} else if !restart(t, &w, {"bin", "d/f"}) {world_end(&w); return}
		append_text(t, &w, "new")
		before := snap(&w)
		baseline := "" if create else "old"
		w.f.save_pick = fx.pick(path_of(&w, "d/f"))
		f := fe.session_faults(&w.s)
		f.user = &w
		f.before_rename = proc(user: rawptr) {
			w := (^World)(user)
			assert(fx.rename(w.root, "d", "moved"))
			assert(fx.mkdir(w.root, "d"))
		}
		out := fe.dispatch(&w.s, fe.Cmd_Save_As{}) if create else fe.dispatch(&w.s, fe.Cmd_Save{})
		expect_outcome(t, out, .Failed, .Replaced)
		testing.expect(t, !fx.exists(w.root, "d/f"))
		if create {testing.expect(t, !fx.exists(w.root, "moved/f"))} else {testing.expect_value(t, disk(&w, "moved/f"), "old")}
		testing.expect_value(t, len(fx.names(w.root, "d")), 0)
		testing.expect_value(t, len(fx.names(w.root, "moved")), 0 if create else 1)
		expect_snap(t, &w, before)
		testing.expect_value(t, ed.engine_clean_baseline(fe.session_engine(&w.s)), baseline)
		world_end(&w)
	}
}

@(test)
ticket_from_prior_session_cannot_finish_new_pending_save :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !start(t, &w) {return}
	append_text(t, &w, "first")
	w.f.save_pick = fx.pick(path_of(&w, "a"))
	old, begun := fe.begin_save(&w.s, .Save_As)
	expect_outcome(t, begun, .Pending)
	if !restart(t, &w, {"bin"}) {return}
	append_text(t, &w, "second")
	w.f.save_pick = fx.pick(path_of(&w, "b"))
	current, next := fe.begin_save(&w.s, .Save_As)
	expect_outcome(t, next, .Pending)
	expect_outcome(t, fe.finish_save(&w.s, old), .Failed, .Stale)
	testing.expect(t, fe.session_pending(&w.s))
	testing.expect(t, !fx.exists(w.root, "a") && !fx.exists(w.root, "b"))
	testing.expect_value(t, text_of(&w), "second")
	testing.expect_value(t, ed.engine_clean_baseline(fe.session_engine(&w.s)), "")
	expect_outcome(t, fe.finish_save(&w.s, current), .Done)
	testing.expect_value(t, disk(&w, "b"), "second")
	expect_outcome(t, fe.finish_save(&w.s, current), .Failed, .Stale)
}

@(test)
moved_parent_after_publication_is_uncertain :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	testing.expect(t, fx.mkdir(w.root, "d"))
	fx.put(w.root, "d/f", "old")
	if !restart(t, &w, {"bin", "d/f"}) {return}
	append_text(t, &w, "new")
	before := snap(&w)
	f := fe.session_faults(&w.s)
	f.user = &w
	f.after_rename = proc(user: rawptr) {
		w := (^World)(user)
		assert(fx.rename(w.root, "d", "moved"))
		assert(fx.mkdir(w.root, "d"))
	}
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
	expect_snap(t, &w, before)
	testing.expect_value(t, ed.engine_clean_baseline(fe.session_engine(&w.s)), "old")
	testing.expect(t, !fe.session_pending(&w.s) && fe.session_dirty(&w.s) && fe.session_save_blocked(&w.s))
	testing.expect(t, !fx.exists(w.root, "d/f"))
	testing.expect_value(t, disk(&w, "moved/f"), "oldnew")
	testing.expect_value(t, len(fx.names(w.root, "moved")), 1)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Failed, .Post_Publish)
}
