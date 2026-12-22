#+test
#+build darwin
package file_editor_tests

import "core:strings"
import "core:testing"
import fe "../../odin/file_editor"
import fx "fixture"

// Regression cases for the three examples/tauri-editor/src-tauri rows (build.rs, lib.rs,
// main.rs). Expected values are literals taken from the pinned Rust behavior and tests,
// never computed by the code under test. tauri_rows_review.md maps each Rust command to
// these tests and lists the observable differences.

// Relaunch never carries unsaved text. The Rust app kept no state outside the webview, so
// a relaunch showed the file as it was on disk. Closing a clean document never asks.
@(test)
relaunch_shows_disk_bytes_and_never_restores_unsaved_edits :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "hello\nworld\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}

	// Clean relaunch is identical to the first launch and asks nothing.
	clean := snap(&w)
	testing.expect(t, !clean.dirty)
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	expect_snap(t, &w, clean)
	testing.expect_value(t, fx.calls(&w.f), "")

	// Dirty relaunch without a save: the edit is gone and the disk is untouched.
	append_text(t, &w, "unsaved")
	testing.expect(t, fe.session_dirty(&w.s))
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	testing.expect_value(t, text_of(&w), "hello\nworld\n")
	testing.expect(t, !fe.session_dirty(&w.s))
	testing.expect_value(t, disk(&w, "a.txt"), "hello\nworld\n")
	testing.expect_value(t, fe.session_title(&w.s), "a.txt — emaki")

	// Saved then edited again: the relaunch shows exactly the saved snapshot.
	append_text(t, &w, "one")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
	append_text(t, &w, "two")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	testing.expect_value(t, text_of(&w), "hello\nworld\none")
	testing.expect(t, !fe.session_dirty(&w.s))
	testing.expect_value(t, fx.calls(&w.f), "")
}

// The CLI path grants one exact file for reading and writing without any dialog. A save to
// any other path is a separate choice and the Rust set never allowed it silently.
@(test)
cli_grant_covers_exactly_one_path_for_reads_and_writes :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	fx.put(w.root, "b.txt", "b\n")
	if !restart(t, &w, {"bin", "a.txt"}) {return}

	// write_text_file on the granted path needs no callback.
	append_text(t, &w, "edit\n")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
	testing.expect_value(t, disk(&w, "a.txt"), "a\nedit\n")
	testing.expect_value(t, disk(&w, "b.txt"), "b\n")
	testing.expect_value(t, fx.calls(&w.f), "")

	// Another path is not covered by that grant. Declining its save approval writes nothing.
	append_text(t, &w, "more\n")
	w.f.save_pick = fx.pick(path_of(&w, "b.txt"))
	w.f.save_ok = .Decline
	before := snap(&w)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Cancelled)
	testing.expect_value(t, fx.calls(&w.f), strings.concatenate({"pick_save:a.txt,confirm_save:", path_of(&w, "b.txt")}, context.temp_allocator))
	testing.expect_value(t, disk(&w, "b.txt"), "b\n")
	expect_snap(t, &w, before)

	// A destination outside the trusted root is refused before any approval is asked.
	fx.clear_log(&w.f)
	w.f.save_pick = fx.pick("/etc/hosts")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save_As{}), .Failed, .Not_Permitted)
	testing.expect_value(t, fx.calls(&w.f), "pick_save:a.txt")
	expect_snap(t, &w, before)
}

// confirm_open_path: the full absolute path is shown for relative and absolute inputs, and
// untrusted names never reach the confirmation or the disk.
@(test)
named_open_resolves_confirms_and_rejects_untrusted_names :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.mkdir(w.root, "rel")
	fx.put(w.root, "a.txt", "a\n")
	fx.put(w.root, "rel/x.txt", "hello\nworld\n")
	fx.put(w.root, "bad.bin", "\xff\xfe\x41")
	if !restart(t, &w, {"bin", "a.txt"}) {return}

	// Relative input resolves against the working directory.
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open_Named{path = "rel/x.txt"}), .Done)
	testing.expect_value(t, fx.calls(&w.f), strings.concatenate({"confirm_open:", path_of(&w, "rel/x.txt")}, context.temp_allocator))
	testing.expect_value(t, text_of(&w), "hello\nworld\n")

	// An absolute input is shown unchanged.
	fx.clear_log(&w.f)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open_Named{path = path_of(&w, "a.txt")}), .Done)
	testing.expect_value(t, fx.calls(&w.f), strings.concatenate({"confirm_open:", path_of(&w, "a.txt")}, context.temp_allocator))
	testing.expect_value(t, text_of(&w), "a\n")

	// Untrusted names fail without any confirmation and keep the document.
	before := snap(&w)
	Reject :: struct {
		path: string,
		err:  fe.Error,
	}
	for r in ([]Reject{{"", .Invalid_Path}, {"../a.txt", .Invalid_Path}, {"rel/../a.txt", .Invalid_Path}, {"/etc/hosts", .Not_Permitted}}) {
		fx.clear_log(&w.f)
		expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open_Named{path = r.path}), .Failed, r.err)
		testing.expectf(t, fx.calls(&w.f) == "", "%q reached a dialog: %s", r.path, fx.calls(&w.f))
		expect_snap(t, &w, before)
	}

	// Missing and non UTF-8 targets are confirmed first, then fail and keep the document.
	fx.clear_log(&w.f)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open_Named{path = "missing.txt"}), .Failed, .Not_Found)
	testing.expect_value(t, fx.calls(&w.f), strings.concatenate({"confirm_open:", path_of(&w, "missing.txt")}, context.temp_allocator))
	expect_snap(t, &w, before)
	fx.clear_log(&w.f)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open_Named{path = "bad.bin"}), .Failed, .Invalid_Utf8)
	testing.expect_value(t, fx.calls(&w.f), strings.concatenate({"confirm_open:", path_of(&w, "bad.bin")}, context.temp_allocator))
	expect_snap(t, &w, before)

	// The failed open granted nothing: saving still writes the retained binding only.
	append_text(t, &w, "z")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
	testing.expect_value(t, disk(&w, "a.txt"), "a\nz")
	testing.expect_value(t, disk(&w, "bad.bin"), "\xff\xfe\x41")
}

// pick_open_path and read_text_file: a picked file that is not UTF-8 is refused after the
// discard guard, leaving the dirty document, its binding and the disk exactly as they were.
@(test)
picked_non_utf8_open_after_discard_consent_keeps_the_dirty_document :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	fx.put(w.root, "bad.bin", "\xff\xfe\x41")
	if !restart(t, &w, {"bin", "a.txt"}) {return}
	append_text(t, &w, "dirty")
	before := snap(&w)
	w.f.discard = .Accept
	w.f.open_pick = fx.pick(path_of(&w, "bad.bin"))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Failed, .Invalid_Utf8)
	testing.expect_value(t, fx.calls(&w.f), "confirm_discard,pick_open")
	expect_snap(t, &w, before)
	testing.expect(t, fe.session_dirty(&w.s))
	testing.expect_value(t, disk(&w, "a.txt"), "a\n")
	testing.expect_value(t, disk(&w, "bad.bin"), "\xff\xfe\x41")
	// The edit survives and can still be saved to its own binding.
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
	testing.expect_value(t, disk(&w, "a.txt"), "a\ndirty")
}
