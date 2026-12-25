#+test
#+build darwin
package file_editor_tests

import "core:testing"
import "core:unicode/utf8"
import ed "../../odin/editor"
import fe "../../odin/file_editor"
import "../../odin/vim"
import fx "fixture"

key :: proc(w: ^World, k: string) -> fe.Outcome {
	return fe.dispatch(&w.s, fe.Cmd_Vim_Key{key = k})
}

// ex types a colon command through real Vim keys and submits it.
ex :: proc(w: ^World, text: string) -> fe.Outcome {
	key(w, ":")
	for r in text {
		buf, n := utf8.encode_rune(r)
		key(w, string(buf[:n]))
	}
	return key(w, "enter")
}

vim_open :: proc(t: ^testing.T, w: ^World, name := "v.txt", data := "ab\n") -> bool {
	fx.put(w.root, name, data)
	if !restart(t, w, {"bin", name}) {return false}
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Set_Vim{enabled = true}), .Done)
	testing.expect(t, !fe.session_dirty(&w.s)) // enabling Vim preserves the baseline
	return ed.engine_vim_enabled(fe.session_engine(&w.s))
}

mode_of :: proc(w: ^World) -> vim.Mode {
	view, _ := ed.engine_vim_snapshot(fe.session_engine(&w.s))
	return view.mode
}

prompt_of :: proc(w: ^World) -> (text: string, open: bool) {
	view, _ := ed.engine_vim_snapshot(fe.session_engine(&w.s))
	return view.prompt_text, view.has_prompt
}

@(test)
vim_insert_write_search_and_prompt_paste :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !vim_open(t, &w) {return}
	testing.expect_value(t, mode_of(&w), vim.Mode.Normal)
	out := key(&w, "i")
	testing.expect(t, out.kind == .Handled)
	testing.expect_value(t, mode_of(&w), vim.Mode.Insert)
	e := fe.session_engine(&w.s)
	testing.expect(t, ed.engine_allows_text_input(e))
	ed.engine_insert_text(e, "hi")
	fe.session_sync(&w.s)
	key(&w, "escape")
	testing.expect_value(t, mode_of(&w), vim.Mode.Normal)
	testing.expect(t, fe.session_dirty(&w.s))
	testing.expect_value(t, fe.session_title(&w.s), "v.txt • — emaki")

	// :w opens the prompt, shows it, and writes on enter.
	key(&w, ":")
	key(&w, "w")
	prompt, open := prompt_of(&w)
	testing.expect(t, open && prompt == "w")
	out = key(&w, "enter")
	expect_outcome(t, out, .Done)
	testing.expect_value(t, out.status, "Saved")
	testing.expect_value(t, disk(&w, "v.txt"), "hiab\n")
	testing.expect(t, !fe.session_dirty(&w.s))

	// Mod S while Normal, then search submit and cancel leave the text alone.
	append_text(t, &w, "x")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Shortcut{key = 's'}), .Done)
	testing.expect_value(t, disk(&w, "v.txt"), "hiab\nx")
	saved := text_of(&w)
	key(&w, "/")
	key(&w, "h")
	key(&w, "enter")
	key(&w, "/")
	key(&w, "z")
	key(&w, "z")
	key(&w, "escape")
	testing.expect_value(t, text_of(&w), saved)
	testing.expect_value(t, mode_of(&w), vim.Mode.Normal)
	_, open = prompt_of(&w)
	testing.expect(t, !open)

	// Save during a /ab prompt keeps the prompt, then paste ZZ extends it scalar by scalar.
	append_text(t, &w, "y")
	key(&w, "/")
	key(&w, "a")
	key(&w, "b")
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Shortcut{key = 's'}), .Done)
	prompt, open = prompt_of(&w)
	testing.expect(t, open && prompt == "ab")
	before := text_of(&w)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Paste{text = "ZZ"}), .Done)
	prompt, open = prompt_of(&w)
	testing.expect(t, open && prompt == "abZZ")
	testing.expect_value(t, text_of(&w), before)
	key(&w, "escape")
}

@(test)
vim_quit_and_edit_follow_the_discard_order :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "other.txt", "other\n")
	if !vim_open(t, &w) {return}
	append_text(t, &w, "d")
	w.f.discard = .Decline
	out := ex(&w, "q")
	expect_outcome(t, out, .Vetoed)
	testing.expect_value(t, out.close, fe.Close_Permission.Denied)
	testing.expect(t, !fe.session_closed(&w.s))
	testing.expect_value(t, fx.count(&w.f, "confirm_discard"), 1)

	// :e: discard denial, then path denial, then success.
	fx.clear_log(&w.f)
	expect_outcome(t, ex(&w, "e other.txt"), .Vetoed)
	testing.expect_value(t, fx.calls(&w.f), "confirm_discard")
	w.f.discard = .Accept
	w.f.open_ok = .Decline
	fx.clear_log(&w.f)
	expect_outcome(t, ex(&w, "e other.txt"), .Cancelled)
	testing.expect_value(t, text_of(&w), "ab\nd")
	testing.expect_value(t, fx.count(&w.f, "pick_open"), 0)
	w.f.open_ok = .Accept
	expect_outcome(t, ex(&w, "e other.txt"), .Done)
	testing.expect_value(t, text_of(&w), "other\n")
	testing.expect_value(t, fe.session_title(&w.s), "other.txt — emaki")
	testing.expect(t, ed.engine_vim_enabled(fe.session_engine(&w.s))) // the preference survives

	// :e without an argument uses the picker, and a cancelled pick stops there.
	fx.clear_log(&w.f)
	w.f.open_pick = fx.cancelled()
	expect_outcome(t, ex(&w, "e"), .Cancelled)
	testing.expect_value(t, fx.calls(&w.f), "pick_open")

	// :q! skips the guard.
	append_text(t, &w, "z")
	fx.clear_log(&w.f)
	out = ex(&w, "q!")
	testing.expect(t, out.kind == .Done && out.close == .Approved)
	testing.expect_value(t, fx.count(&w.f, "confirm_discard"), 0)
	testing.expect(t, fe.session_closed(&w.s))
}

@(test)
vim_write_aliases_and_wq_close_only_on_clean_success :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !vim_open(t, &w) {return}
	append_text(t, &w, "1")
	expect_outcome(t, ex(&w, "write"), .Done)
	testing.expect_value(t, disk(&w, "v.txt"), "ab\n1")

	// A named write suggests only the basename, and the picked destination governs.
	append_text(t, &w, "2")
	fx.clear_log(&w.f)
	w.f.save_pick = fx.cancelled()
	expect_outcome(t, ex(&w, "w sub/dir/name.txt"), .Cancelled)
	testing.expect_value(t, fx.calls(&w.f), "pick_save:name.txt")
	w.f.save_pick = fx.pick(path_of(&w, "picked.txt"))
	expect_outcome(t, ex(&w, "sav ignored.txt"), .Done)
	testing.expect_value(t, disk(&w, "picked.txt"), "ab\n12")
	testing.expect_value(t, fx.count(&w.f, "pick_save:ignored.txt"), 1)
	rel, _ := fe.session_path(&w.s)
	testing.expect_value(t, rel, "picked.txt")

	// Unsupported names and bangs have no effect.
	append_text(t, &w, "3")
	before := snap(&w)
	expect_outcome(t, ex(&w, "foo"), .Unsupported)
	expect_outcome(t, ex(&w, "w!"), .Unsupported)
	expect_outcome(t, ex(&w, "saveas"), .Unsupported)
	expect_snap(t, &w, before)

	// :wq closes only after a successful write that leaves the document clean.
	fe.session_faults(&w.s).fail_stage = true
	out := ex(&w, "wq")
	expect_outcome(t, out, .Failed, .Write)
	testing.expect_value(t, out.close, fe.Close_Permission.Denied)
	testing.expect(t, !fe.session_closed(&w.s))
	fe.session_faults(&w.s).fail_stage = false
	out = ex(&w, "x")
	testing.expect(t, out.kind == .Done && out.close == .Approved)
	testing.expect(t, fe.session_closed(&w.s))
	testing.expect_value(t, disk(&w, "picked.txt"), "ab\n123")
}

@(test)
vim_toggle_preserves_the_baseline_and_routes_keys :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	if !vim_open(t, &w) {return}
	append_text(t, &w, "e")
	testing.expect(t, fe.session_dirty(&w.s))
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Set_Vim{enabled = false}), .Done)
	testing.expect(t, !ed.engine_vim_enabled(fe.session_engine(&w.s)))
	testing.expect(t, fe.session_dirty(&w.s))
	testing.expect_value(t, ed.engine_clean_baseline(fe.session_engine(&w.s)), "ab\n")
	testing.expect_value(t, key(&w, "i").kind, fe.Outcome_Kind.Ignored)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Set_Vim{enabled = true}), .Done)
	testing.expect_value(t, mode_of(&w), vim.Mode.Normal)
	testing.expect(t, fe.session_dirty(&w.s))
	// Shortcut equivalents of the original window shortcuts.
	w.f.discard = .Decline
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Shortcut{key = 'n'}), .Vetoed)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Shortcut{key = 'o'}), .Vetoed)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Shortcut{key = 'q'}), .Unsupported)
	w.f.save_pick = fx.cancelled()
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Shortcut{key = 's', shift = true}), .Cancelled)
	expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Shortcut{key = 's'}), .Done)
	testing.expect(t, !fe.session_dirty(&w.s))
}

@(test)
named_write_quit_requires_picker_consent :: proc(t: ^testing.T) {
	commands := [2]string{"wq sub/B.txt", "x sub/B.txt"}
	for cmd in commands {
		w: World
		if !world_begin(t, &w) {return}
		if !vim_open(t, &w, "a.txt", "old") {world_end(&w); return}
		fx.put(w.root, "c.txt", "sentinel")
		append_text(t, &w, "new")
		w.f.save_pick = fx.cancelled()
		out := ex(&w, cmd)
		expect_outcome(t, out, .Cancelled)
		testing.expect(t, out.close == .Denied)
		testing.expect_value(t, fx.calls(&w.f), "pick_save:B.txt")
		testing.expect_value(t, disk(&w, "a.txt"), "old")
		testing.expect(t, fe.session_dirty(&w.s) && !fe.session_closed(&w.s))
		w.f.save_pick = fx.pick(path_of(&w, "c.txt"))
		w.f.overwrite = .Decline
		out = ex(&w, cmd)
		expect_outcome(t, out, .Cancelled)
		testing.expect(t, out.close == .Denied)
		testing.expect_value(t, disk(&w, "c.txt"), "sentinel")
		testing.expect(t, fe.session_dirty(&w.s) && !fe.session_closed(&w.s))
		w.f.overwrite = .Accept
		out = ex(&w, cmd)
		testing.expect(t, out.kind == .Done && out.close == .Approved)
		testing.expect_value(t, disk(&w, "a.txt"), "old")
		testing.expect_value(t, disk(&w, "c.txt"), "oldnew")
		rel, bound := fe.session_path(&w.s)
		testing.expect(t, bound && rel == "c.txt")
		world_end(&w)
	}
}
