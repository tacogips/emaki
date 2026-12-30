#+test
package editor

// Tests for the optional Vim binding (see vim_design.md). They drive the real
// ../vim controller through the engine. Fixtures are initialized in place by
// pointer; an initialized Engine is never returned or copied by value.
// Run: odin test odin/editor -out:"$(raven home --create)/editor-test"

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "../document"
import "../heightmap"
import "../vim"

// ---- helpers --------------------------------------------------------------

// Everything the binding must preserve on a recoverable error: the engine's
// observable state, the last transition, both stacks and the hidden controller
// fields (not just the public snapshot). All strings are owned copies.
Full_Snap :: struct {
	base:          Snap,
	trans:         Transition,
	present:       bool,
	mode:          vim.Mode,
	pending:       string,
	count:         uint,
	prompt_active: bool,
	prompt_kind:   vim.Prompt_Kind,
	prompt:        string,
	has_message:   bool,
	message:       string,
	has_anchor:    bool,
	anchor:        uint,
	register:      string,
	linewise:      bool,
	has_search:    bool,
	search_kind:   vim.Prompt_Kind,
	search:        string,
	done:          string,
	undone:        string,
}

stack_text :: proc(h: ^document.History, done: bool) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	depth := document.history_undo_depth(h) if done else document.history_redo_depth(h)
	for i in 0 ..< depth {
		view: document.History_Entry_View
		ok: bool
		if done {
			view, ok = document.history_undo_at(h, i)
		} else {
			view, ok = document.history_redo_at(h, i)
		}
		fmt.sbprintf(
			&b,
			"%v:%q>%q|%d,%d|%d,%d;",
			ok,
			view.before_doc,
			view.after_doc,
			view.before_sel.anchor,
			view.before_sel.head,
			view.after_sel.anchor,
			view.after_sel.head,
		)
	}
	return strings.to_string(b)
}

copy_bytes :: proc(b: [dynamic]u8) -> string {
	return strings.clone(string(b[:]), context.temp_allocator)
}

full_snap :: proc(e: ^Engine) -> Full_Snap {
	v := Full_Snap {
		base   = snap_of(e),
		trans  = e.transition,
		done   = stack_text(&e.history, true),
		undone = stack_text(&e.history, false),
	}
	c := cur_vim(e)
	if c.ready {
		v.present = true
		v.mode = c.mode
		v.pending = copy_bytes(c.pending)
		v.count = c.count
		v.prompt_active = c.prompt_active
		v.prompt_kind = c.prompt_kind
		v.prompt = copy_bytes(c.prompt_buf)
		v.has_message = c.has_message
		v.message = copy_bytes(c.message)
		v.has_anchor = c.has_anchor
		v.anchor = c.anchor
		v.register = copy_bytes(c.register)
		v.linewise = c.linewise
		v.has_search = c.has_search
		v.search_kind = c.search_kind
		v.search = copy_bytes(c.search)
	}
	return v
}

// Initializes `e` in place with the Vim binding enabled.
vim_engine :: proc(
	t: ^testing.T,
	e: ^Engine,
	text: string,
	read_only := false,
	allocator := context.allocator,
	map_allocator: runtime.Allocator = {},
	loc := #caller_location,
) {
	cfg := config_default()
	cfg.read_only = read_only
	cfg.vim_enabled = true
	err := engine_init(e, text, cfg, allocator, map_allocator)
	testing.expect_value(t, err, Error.None, loc = loc)
}

// Presses one key and requires success. The Ex strings are copied.
press :: proc(
	t: ^testing.T,
	e: ^Engine,
	k: string,
	ctrl := false,
	loc := #caller_location,
) -> (
	consumed: bool,
	ex: Ex_Command,
	has_ex: bool,
) {
	err: Error
	consumed, ex, has_ex, err = engine_handle_vim_key(e, k, ctrl)
	testing.expect_value(t, err, Error.None, loc = loc)
	if has_ex {
		ex = Ex_Command {
			strings.clone(ex.name, context.temp_allocator),
			strings.clone(ex.args, context.temp_allocator),
		}
	}
	return
}

press_all :: proc(t: ^testing.T, e: ^Engine, keys: []string, loc := #caller_location) {
	for k in keys {
		press(t, e, k, loc = loc)
	}
}

vsnap :: proc(e: ^Engine) -> vim.Snapshot {
	s, present := engine_vim_snapshot(e)
	assert(present)
	return s
}

// ---- disabled behavior ------------------------------------------------------

@(test)
vim_disabled_is_identity :: proc(t: ^testing.T) {
	e: Engine
	testing.expect_value(t, engine_init(&e, RUST_SAMPLE, config_default()), Error.None)
	defer engine_destroy(&e)
	before := full_snap(&e)

	testing.expect(t, !engine_vim_enabled(&e))
	_, present := engine_vim_snapshot(&e)
	testing.expect(t, !present)
	testing.expect_value(t, engine_cursor_shape(&e), vim.Cursor_Shape.Bar)
	testing.expect(t, engine_allows_text_input(&e))
	engine_set_read_only(&e, true)
	testing.expect(t, !engine_allows_text_input(&e))
	engine_set_read_only(&e, false)

	// An invalid key is not even validated while disabled.
	for k in ([]string{"i", "x", "escape", "\xff"}) {
		consumed, ex, has_ex, err := engine_handle_vim_key(&e, k, false)
		testing.expect(t, !consumed)
		testing.expect_value(t, ex, Ex_Command{})
		testing.expect(t, !has_ex)
		testing.expect_value(t, err, Error.None)
	}
	engine_on_blur(&e)
	testing.expect_value(t, full_snap(&e), before)

	// Ordinary editing is unchanged and a load never invokes the controller.
	applied, aerr := engine_insert_text(&e, "z")
	expect_ok(t, applied, aerr)
	testing.expect_value(t, engine_set_doc(&e, "load"), Error.None)
	testing.expect_value(t, engine_revision(&e), u64(2))
}

// ---- Rust sample ------------------------------------------------------------

@(test)
vim_rust_sample_edit_undo_redo :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, RUST_SAMPLE)
	defer engine_destroy(&e)

	testing.expect(t, engine_vim_enabled(&e))
	testing.expect(t, !engine_is_dirty(&e))
	testing.expect_value(t, rows_of(&e), uint(4))
	testing.expect_value(t, engine_cursor_shape(&e), vim.Cursor_Shape.Block)
	testing.expect(t, !engine_allows_text_input(&e))

	consumed, _, _ := press(t, &e, "i")
	testing.expect(t, consumed)
	testing.expect_value(t, engine_cursor_shape(&e), vim.Cursor_Shape.Bar)
	testing.expect(t, engine_allows_text_input(&e))
	testing.expect_value(t, vsnap(&e).label, "INSERT")

	// An ordinary key passes through; the engine never synthesizes text.
	consumed, _, _ = press(t, &e, "z")
	testing.expect(t, !consumed)
	testing.expect_value(t, engine_text(&e), RUST_SAMPLE)
	testing.expect_value(t, engine_revision(&e), u64(0))

	applied, err := engine_insert_text(&e, "// hello\n")
	expect_ok(t, applied, err)
	testing.expect(t, engine_is_dirty(&e))
	testing.expect_value(t, rows_of(&e), uint(5))
	testing.expect_value(t, engine_selection(&e).head, uint(9))
	testing.expect_value(t, engine_revision(&e), u64(1))

	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), RUST_SAMPLE)
	testing.expect_value(t, rows_of(&e), uint(4))
	testing.expect_value(t, engine_selection(&e).head, uint(0))
	testing.expect_value(t, engine_revision(&e), u64(2))

	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, rows_of(&e), uint(5))
	testing.expect_value(t, engine_selection(&e).head, uint(9))
	testing.expect_value(t, engine_revision(&e), u64(3))
	// History restores never touch modal state.
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Insert)
}

// ---- lifecycle --------------------------------------------------------------

@(test)
vim_toggle_lifecycle :: proc(t: ^testing.T) {
	e: Engine
	testing.expect_value(t, engine_init(&e, "", config_default()), Error.None)
	defer engine_destroy(&e)

	applied, err := engine_insert_text(&e, "x")
	expect_ok(t, applied, err)
	edit_tr := engine_transition(&e)
	testing.expect_value(t, edit_tr.kind, Transition_Kind.Edit)
	testing.expect_value(t, engine_revision(&e), u64(1))

	testing.expect_value(t, engine_set_vim_enabled(&e, true), Error.None)
	testing.expect_value(t, engine_revision(&e), u64(2))
	// The certificate is preserved by value and now predates the revision.
	testing.expect_value(t, engine_transition(&e), edit_tr)
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Normal)

	press(t, &e, ":")
	testing.expect(t, vsnap(&e).has_prompt)
	testing.expect(t, !engine_allows_text_input(&e))
	// on -> on keeps the whole session.
	testing.expect_value(t, engine_set_vim_enabled(&e, true), Error.None)
	testing.expect_value(t, engine_revision(&e), u64(3))
	testing.expect(t, vsnap(&e).has_prompt)

	testing.expect_value(t, engine_set_vim_enabled(&e, false), Error.None)
	testing.expect_value(t, engine_revision(&e), u64(4))
	testing.expect(t, !engine_vim_enabled(&e))
	testing.expect_value(t, engine_cursor_shape(&e), vim.Cursor_Shape.Bar)
	testing.expect(t, engine_allows_text_input(&e))
	// off -> off still bumps once.
	testing.expect_value(t, engine_set_vim_enabled(&e, false), Error.None)
	testing.expect_value(t, engine_revision(&e), u64(5))
	// Re-enable starts fresh.
	testing.expect_value(t, engine_set_vim_enabled(&e, true), Error.None)
	testing.expect_value(t, engine_revision(&e), u64(6))
	testing.expect(t, !vsnap(&e).has_prompt)
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Normal)

	// The next document commit uses the then-current revision.
	applied, err = engine_insert_text(&e, "y")
	expect_ok(t, applied, err)
	tr := engine_transition(&e)
	testing.expect_value(t, tr.old_revision, u64(6))
	testing.expect_value(t, tr.new_revision, u64(7))

	// Exhausted revision: nothing changes.
	e.revision = max(u64)
	before := full_snap(&e)
	testing.expect_value(t, engine_set_vim_enabled(&e, false), Error.Overflow)
	testing.expect_value(t, engine_set_vim_enabled(&e, true), Error.Overflow)
	testing.expect_value(t, full_snap(&e), before)
}

@(test)
vim_config_default_off_and_enabled_start :: proc(t: ^testing.T) {
	testing.expect(t, !config_default().vim_enabled)
	e: Engine
	vim_engine(t, &e, "abc")
	defer engine_destroy(&e)
	testing.expect_value(t, engine_revision(&e), u64(0))
	testing.expect_value(t, engine_transition(&e).kind, Transition_Kind.Initial)
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Normal)
}

@(test)
vim_clone_sessions_are_independent :: proc(t: ^testing.T) {
	for order in 0 ..< 2 {
		e, c: Engine
		vim_engine(t, &e, "ab cd\nef\n")
		press(t, &e, "x")
		press(t, &e, ":")
		press(t, &e, "a")
		testing.expect_value(t, engine_clone(&c, &e, context.allocator, context.allocator), Error.None)
		testing.expect_value(t, full_snap(&c), full_snap(&e))
		testing.expect(
			t,
			raw_data(cur_vim(&c).register[:]) != raw_data(cur_vim(&e).register[:]),
			"clone must own its register",
		)

		_, ex, has_ex := press(t, &c, "enter")
		testing.expect(t, has_ex)
		testing.expect_value(t, ex.name, "a")
		testing.expect(t, !vsnap(&c).has_prompt)
		testing.expect(t, vsnap(&e).has_prompt)
		testing.expect_value(t, vsnap(&e).prompt_text, "a")

		if order == 0 {
			engine_destroy(&e)
			engine_destroy(&c)
		} else {
			engine_destroy(&c)
			engine_destroy(&e)
		}
	}

	// A disabled engine clones disabled.
	e, c: Engine
	testing.expect_value(t, engine_init(&e, "q", config_default()), Error.None)
	defer engine_destroy(&e)
	testing.expect_value(t, engine_clone(&c, &e, context.allocator, context.allocator), Error.None)
	defer engine_destroy(&c)
	testing.expect(t, !engine_vim_enabled(&c))
}

// ---- Unicode, layout and visual ---------------------------------------------

@(test)
vim_unicode_cut_paste_and_history :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "🙂é\na")
	defer engine_destroy(&e)

	press(t, &e, "x")
	testing.expect_value(t, engine_text(&e), "é\na")
	testing.expect_value(t, engine_revision(&e), u64(1))
	testing.expect_value(t, string(cur_vim(&e).register[:]), "🙂")

	press(t, &e, "p")
	// The raw paste cursor (byte 5) is inside the emoji and floors to 2.
	testing.expect_value(t, engine_text(&e), "é🙂\na")
	testing.expect_value(t, engine_selection(&e), sel(2, 2))
	testing.expect_value(t, engine_revision(&e), u64(2))
	testing.expect_value(t, document.history_undo_depth(&e.history), uint(2))
	testing.expect(t, engine_is_dirty(&e))

	applied, err := engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "é\na")
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "🙂é\na")
	testing.expect(t, !engine_is_dirty(&e))
	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "é\na")
	testing.expect_value(t, engine_revision(&e), u64(5))
}

@(test)
vim_reversed_visual_delete_keeps_directed_undo_selection :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "é🙂x")
	defer engine_destroy(&e)
	engine_set_selection(&e, sel(7, 7))
	press(t, &e, "v")
	press(t, &e, "h")
	press(t, &e, "h")
	press(t, &e, "h")
	testing.expect_value(t, engine_selection(&e), sel(7, 0))
	press(t, &e, "d")
	testing.expect_value(t, engine_text(&e), "")
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Normal)
	testing.expect_value(t, string(cur_vim(&e).register[:]), "é🙂x")
	applied, err := engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "é🙂x")
	// The stored pair is the directed selection at the time of the edit.
	testing.expect_value(t, engine_selection(&e), sel(7, 0))
}

@(test)
vim_stale_visual_anchor_is_clamped_after_host_shrink :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "é🙂x")
	defer engine_destroy(&e)
	engine_set_selection(&e, sel(6, 6))
	press(t, &e, "v")
	applied, err := engine_apply_edit(&e, document.Edit{2, 7, ""}, sel(2, 2), .Programmatic, false)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "é")
	testing.expect_value(t, cur_vim(&e).anchor, uint(6))
	press(t, &e, "h")
	// The stale anchor 6 floors at the new length; the head moved to 0.
	testing.expect_value(t, engine_selection(&e), sel(2, 0))
}

@(test)
vim_linewise_yank_paste_and_trailing_lf :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "ab\ncd\n")
	defer engine_destroy(&e)
	press(t, &e, "y")
	press(t, &e, "y")
	testing.expect(t, vsnap(&e).has_message)
	testing.expect_value(t, engine_revision(&e), u64(0))
	press(t, &e, "p")
	testing.expect_value(t, engine_text(&e), "ab\nab\ncd\n")
	testing.expect_value(t, engine_selection(&e), sel(3, 3))
	press(t, &e, "G")
	testing.expect(t, document.document_line_at_offset(&e.doc, engine_selection(&e).head) == 3)
	press(t, &e, "g")
	press(t, &e, "g")
	testing.expect_value(t, engine_selection(&e), sel(0, 0))
}

@(test)
vim_reveal_with_one_row_viewport :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "a\nb\nc\nd\ne\n")
	defer engine_destroy(&e)
	engine_set_viewport_height(&e, 20)
	press(t, &e, "j")
	testing.expect_value(t, engine_scroll_top(&e), f32(20))
	press(t, &e, "j")
	testing.expect_value(t, engine_scroll_top(&e), f32(40))
	press(t, &e, "G")
	last_row := document.document_line_at_offset(&e.doc, engine_selection(&e).head)
	testing.expect(t, last_row == 5)
	testing.expect_value(t, engine_scroll_top(&e), f32(last_row) * 20)
	press(t, &e, "g")
	press(t, &e, "g")
	testing.expect_value(t, engine_scroll_top(&e), f32(0))
	// A Move to the same head still reveals the caret.
	engine_scroll_to(&e, 60)
	press(t, &e, "h")
	testing.expect_value(t, engine_scroll_top(&e), f32(0))
}

// ---- read-only interaction ---------------------------------------------------

@(test)
vim_read_only_denies_replace_but_reveals_and_keeps_register :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "ab\ncd\nef", read_only = true)
	defer engine_destroy(&e)
	engine_set_viewport_height(&e, 20)
	engine_scroll_to(&e, 40)
	testing.expect_value(t, engine_scroll_top(&e), f32(40))

	consumed, _, _ := press(t, &e, "x")
	testing.expect(t, consumed)
	testing.expect_value(t, engine_text(&e), "ab\ncd\nef")
	testing.expect_value(t, engine_revision(&e), u64(0))
	testing.expect_value(t, engine_transition(&e).kind, Transition_Kind.Initial)
	testing.expect_value(t, document.history_undo_depth(&e.history), uint(0))
	testing.expect_value(t, engine_scroll_top(&e), f32(0)) // revealed anyway
	testing.expect_value(t, string(cur_vim(&e).register[:]), "a")

	engine_set_read_only(&e, false)
	press(t, &e, "p")
	testing.expect_value(t, engine_text(&e), "aab\ncd\nef")
	testing.expect_value(t, engine_revision(&e), u64(1))

	engine_set_read_only(&e, true)
	press(t, &e, "o")
	testing.expect_value(t, engine_text(&e), "aab\ncd\nef")
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Insert)
	testing.expect(t, !engine_allows_text_input(&e))
	applied, err := engine_insert_text(&e, "禁止")
	testing.expect(t, !applied && err == .None)
	testing.expect_value(t, engine_text(&e), "aab\ncd\nef")
	engine_set_read_only(&e, false)
	testing.expect(t, engine_allows_text_input(&e))
}

@(test)
vim_read_only_history_parity :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "ab")
	defer engine_destroy(&e)
	press(t, &e, "x")
	testing.expect_value(t, engine_text(&e), "b")
	engine_set_read_only(&e, true)

	// Restores bypass read-only.
	consumed, _, _ := press(t, &e, "u")
	testing.expect(t, consumed)
	testing.expect_value(t, engine_text(&e), "ab")
	testing.expect_value(t, engine_revision(&e), u64(2))
	testing.expect_value(t, engine_transition(&e).kind, Transition_Kind.Reset)
	// Empty stack: consumed, nothing changes.
	consumed, _, _ = press(t, &e, "u")
	testing.expect(t, consumed)
	testing.expect_value(t, engine_revision(&e), u64(2))
	consumed, _, _ = press(t, &e, "r", true)
	testing.expect(t, consumed)
	testing.expect_value(t, engine_text(&e), "b")
	testing.expect_value(t, engine_revision(&e), u64(3))
	consumed, _, _ = press(t, &e, "r", true)
	testing.expect(t, consumed)
	testing.expect_value(t, engine_revision(&e), u64(3))
}

@(test)
vim_read_only_empty_replace_still_applies :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "a\n\nb", read_only = true)
	defer engine_destroy(&e)
	engine_set_selection(&e, sel(1, 1))
	engine_move_down(&e, false)
	testing.expect(t, e.has_preferred_col && e.preferred_col == 1)
	press(t, &e, "c")
	press(t, &e, "c")
	testing.expect(t, !e.has_preferred_col && e.preferred_col == 0)
	// cc on an empty row is a valid empty Replace: applied, bumped, unrecorded.
	testing.expect_value(t, engine_revision(&e), u64(1))
	testing.expect_value(t, engine_transition(&e).kind, Transition_Kind.Edit)
	testing.expect_value(t, document.history_undo_depth(&e.history), uint(0))
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Insert)
	testing.expect_value(t, engine_text(&e), "a\n\nb")
}

// ---- prompt, blur and document boundary -----------------------------------------

@(test)
vim_ex_search_and_numeric_prompts :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "one two\nthree\n")
	defer engine_destroy(&e)

	press(t, &e, ":")
	press_all(t, &e, {"w", " ", " ", "f", "o", "o", " ", " ", "b", "a", "r"})
	consumed, ex, has_ex := press(t, &e, "enter")
	testing.expect(t, consumed && has_ex)
	testing.expect_value(t, ex.name, "w")
	testing.expect_value(t, ex.args, "foo  bar")

	press(t, &e, ":")
	press(t, &e, "w")
	_, ex, has_ex = press(t, &e, "enter")
	testing.expect(t, has_ex)
	testing.expect_value(t, ex.args, "")

	press(t, &e, ":")
	press(t, &e, "2")
	_, _, has_ex = press(t, &e, "enter")
	testing.expect(t, !has_ex)
	testing.expect_value(t, engine_selection(&e), sel(8, 8))
	testing.expect_value(t, engine_revision(&e), u64(0))

	// A failed search leaves a message and is remembered for n / N.
	press(t, &e, "/")
	press_all(t, &e, {"z", "z", "enter"})
	s := vsnap(&e)
	testing.expect(t, s.has_message)
	testing.expect(t, strings.contains(s.message, "zz"))
	testing.expect(t, cur_vim(&e).has_search)
	press(t, &e, "n")
	testing.expect(t, vsnap(&e).has_message)
	press(t, &e, "N")

	// :noh forgets the search and produces no command.
	press(t, &e, ":")
	press_all(t, &e, {"n", "o", "h"})
	_, _, has_ex = press(t, &e, "enter")
	testing.expect(t, !has_ex)
	testing.expect(t, !cur_vim(&e).has_search)
}

@(test)
vim_blur_semantics :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "one two\nthree\n")
	defer engine_destroy(&e)

	press(t, &e, "2")
	press(t, &e, "d")
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Operator_Pending)
	before_rev := engine_revision(&e)
	engine_on_blur(&e)
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Normal)
	testing.expect_value(t, vsnap(&e).pending, "")
	testing.expect_value(t, cur_vim(&e).count, uint(0))

	press(t, &e, "v")
	engine_on_blur(&e)
	testing.expect_value(t, vsnap(&e).mode, vim.Mode.Visual)
	testing.expect(t, cur_vim(&e).has_anchor)
	press(t, &e, "escape")

	press(t, &e, ":")
	press(t, &e, "é")
	engine_on_blur(&e)
	testing.expect(t, vsnap(&e).has_prompt)
	testing.expect_value(t, vsnap(&e).prompt_text, "é")
	testing.expect_value(t, engine_revision(&e), before_rev)
}

@(test)
vim_document_boundary_resets_modal_state :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "one two\nthree\n")
	defer engine_destroy(&e)
	press(t, &e, "/")
	press_all(t, &e, {"t", "enter"})
	press(t, &e, "x")
	press(t, &e, "y")
	press(t, &e, "y") // message
	press(t, &e, "v")
	press(t, &e, ":")
	testing.expect(t, vsnap(&e).has_prompt)
	text := strings.clone(engine_text(&e), context.temp_allocator)
	undo_depth := document.history_undo_depth(&e.history)

	for load in ([]string{text, "different\n"}) {
		testing.expect_value(t, engine_set_doc(&e, load), Error.None)
		s := vsnap(&e)
		testing.expect_value(t, s.mode, vim.Mode.Normal)
		testing.expect(t, !s.has_prompt && !s.has_message)
		testing.expect(t, !cur_vim(&e).has_anchor)
		testing.expect(t, cur_vim(&e).has_search)
		testing.expect_value(t, string(cur_vim(&e).search[:]), "t")
		testing.expect(t, len(cur_vim(&e).register) > 0)
		testing.expect_value(t, document.history_undo_depth(&e.history), undo_depth)
		// Re-dirty the modal state for the second load.
		press(t, &e, "v")
		press(t, &e, ":")
	}
}

// ---- classification against the real reducer --------------------------------------

@(test)
vim_classifier_covers_every_host_effect :: proc(t: ^testing.T) {
	setups := [?][]string {
		{},
		{"d"},
		{"y"},
		{"c"},
		{"d", "3"},
		{"y", "3"},
		{"2"},
		{"g"},
		{"3", "g"},
		{"v"},
		{"V"},
		{"v", "l"},
		{":"},
		{"/", "a"},
		{"i"},
		{"x", "d"},
		{"x", "v"},
		{"y", "y", "d"},
		{"o", "escape", "d"},
	}
	keys := [?]string {
		"h", "j", "k", "l", "w", "b", "e", "$", "0", "^", "G", "g", "d", "c", "y",
		"i", "a", "I", "A", "o", "O", "v", "V", "x", "p", "u", "n", "N", ":", "/",
		"?", "1", "3", "escape", "enter", "backspace", "é",
	}
	ctrl_keys := [?]string{"r", "[", "u", "x"}

	needs_txn := 0
	host_effects := 0
	for setup in setups {
		for variant in 0 ..< len(keys) + len(ctrl_keys) {
			e: Engine
			vim_engine(t, &e, "ab cd\nef gh\nij\n")
			defer engine_destroy(&e)
			for k in setup {
				press(t, &e, k)
			}
			k: string
			ctrl: bool
			if variant < len(keys) {
				k, ctrl = keys[variant], false
			} else if variant < len(keys) + len(ctrl_keys) {
				k, ctrl = ctrl_keys[variant - len(keys)], true
			} else {
				continue
			}
			live := cur_vim(&e)
			predicted := vim_needs_host_txn(live, k, ctrl)
			cand: vim.Controller
			testing.expect_value(t, vim.controller_clone(&cand, live, context.allocator), vim.Error.None)
			_, eff, rerr := vim.handle_key(&cand, k, ctrl, &e.doc, e.selection)
			vim.controller_destroy(&cand)
			if rerr != .None {
				continue
			}
			is_host := eff.kind == .Replace || eff.kind == .Undo || eff.kind == .Redo
			if predicted {
				needs_txn += 1
			}
			if is_host {
				host_effects += 1
				testing.expectf(
					t,
					predicted,
					"setup %v key %q ctrl=%v yields %v but is classified direct",
					setup,
					k,
					ctrl,
					eff.kind,
				)
			}
		}
	}
	testing.expect(t, needs_txn > 0 && host_effects > 0)
}

// ---- atomicity -----------------------------------------------------------------

Vim_Scenario :: enum {
	X,
	Cc,
	O,
	Linewise_Paste,
	Undo,
	Redo,
	Load,
	Prompt_Growth,
	Visual_Delete,
}

scenario_setup :: proc(t: ^testing.T, e: ^Engine, sc: Vim_Scenario) {
	switch sc {
	case .X:
		// A populated redo stack and a pending count survive a failure.
		applied, err := engine_insert_text(e, "Z")
		expect_ok(t, applied, err)
		applied, err = engine_undo(e)
		expect_ok(t, applied, err)
		press(t, e, "2")
	case .Cc:
		press(t, e, "c")
	case .O:
		press(t, e, "y")
		press(t, e, "y") // leaves a message
	case .Linewise_Paste:
		press(t, e, "y")
		press(t, e, "y")
		press(t, e, "j")
	case .Undo:
		press(t, e, "x")
	case .Redo:
		press(t, e, "x")
		applied, err := engine_undo(e)
		expect_ok(t, applied, err)
	case .Load:
		press(t, e, "x")
		press(t, e, ":")
	case .Prompt_Growth:
		press(t, e, ":")
	case .Visual_Delete:
		press(t, e, "v")
		press(t, e, "l")
	}
}

// Runs the scenario's action and returns the editor-visible error.
scenario_act :: proc(e: ^Engine, sc: Vim_Scenario) -> Error {
	err: Error
	switch sc {
	case .X:
		_, _, _, err = engine_handle_vim_key(e, "x", false)
	case .Cc:
		_, _, _, err = engine_handle_vim_key(e, "c", false)
	case .O:
		_, _, _, err = engine_handle_vim_key(e, "o", false)
	case .Linewise_Paste:
		_, _, _, err = engine_handle_vim_key(e, "p", false)
	case .Undo:
		_, _, _, err = engine_handle_vim_key(e, "u", false)
	case .Redo:
		_, _, _, err = engine_handle_vim_key(e, "r", true)
	case .Load:
		err = engine_set_doc(e, "load\ning")
	case .Prompt_Growth:
		_, _, _, err = engine_handle_vim_key(e, "é", false)
	case .Visual_Delete:
		_, _, _, err = engine_handle_vim_key(e, "d", false)
	}
	return err
}

run_vim_scenario :: proc(t: ^testing.T, sc: Vim_Scenario) {
	// Clean control on plain allocators.
	control: Engine
	vim_engine(t, &control, "ab\ncd\n")
	scenario_setup(t, &control, sc)
	testing.expect_value(t, scenario_act(&control, sc), Error.None)
	expected := full_snap(&control)
	engine_destroy(&control)

	failures := 0
	succeeded := false
	for limit in 0 ..< 80 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = -1,
		}
		e: Engine
		vim_engine(t, &e, "ab\ncd\n", false, fail_allocator(&fa), context.allocator)
		scenario_setup(t, &e, sc)
		before := full_snap(&e)

		fa.count = 0
		fa.limit = limit
		err := scenario_act(&e, sc)
		fa.limit = -1

		if err == .None {
			succeeded = true
			testing.expect_value(t, full_snap(&e), expected)
			engine_destroy(&e)
			break
		}
		failures += 1
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect_value(t, full_snap(&e), before)
		// The same call succeeds on a clean retry with the identical result.
		testing.expect_value(t, scenario_act(&e, sc), Error.None)
		testing.expect_value(t, full_snap(&e), expected)
		engine_destroy(&e)
	}
	testing.expectf(t, succeeded, "scenario %v never succeeded", sc)
	testing.expectf(t, failures > 0, "scenario %v never reached an allocation failure", sc)
}

@(test)
vim_atomicity_sweeps :: proc(t: ^testing.T) {
	for sc in Vim_Scenario {
		run_vim_scenario(t, sc)
	}
}

@(test)
vim_init_and_clone_allocation_failures :: proc(t: ^testing.T) {
	cfg := config_default()
	cfg.vim_enabled = true
	init_ok, clone_ok := false, false
	for limit in 0 ..< 40 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = limit,
		}
		e: Engine
		err := engine_init(&e, "ab\ncd", cfg, fail_allocator(&fa), context.allocator)
		if err == .None {
			init_ok = true
			engine_destroy(&e)
			break
		}
		testing.expect(t, !e.ready)
	}
	testing.expect(t, init_ok)

	src: Engine
	vim_engine(t, &src, "ab\ncd")
	defer engine_destroy(&src)
	press(t, &src, "x")
	press(t, &src, ":")
	for limit in 0 ..< 60 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = limit,
		}
		dst: Engine
		err := engine_clone(&dst, &src, fail_allocator(&fa), context.allocator)
		if err == .None {
			clone_ok = true
			testing.expect_value(t, full_snap(&dst), full_snap(&src))
			engine_destroy(&dst)
			break
		}
		testing.expect(t, !dst.ready)
	}
	testing.expect(t, clone_ok)
}

@(test)
vim_errors_leave_hidden_state_untouched :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "ab\ncd\n")
	defer engine_destroy(&e)
	press(t, &e, "x") // register and a history entry
	press(t, &e, "3") // pending count
	before := full_snap(&e)

	consumed, ex, has_ex, err := engine_handle_vim_key(&e, "\xff", false)
	testing.expect(t, !consumed && !has_ex)
	testing.expect_value(t, ex, Ex_Command{})
	testing.expect_value(t, err, Error.Invalid_Utf8)
	testing.expect_value(t, full_snap(&e), before)

	// Exhausted revision: the recorded edit fails after the controller reduced
	// on its candidate; the live controller must be untouched.
	e.revision = max(u64)
	before = full_snap(&e)
	consumed, ex, has_ex, err = engine_handle_vim_key(&e, "x", false)
	testing.expect(t, !consumed && !has_ex)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, full_snap(&e), before)
	consumed, _, has_ex, err = engine_handle_vim_key(&e, "u", false)
	testing.expect(t, !consumed && !has_ex)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, full_snap(&e), before)
}

// ---- motion cost ------------------------------------------------------------------

@(test)
vim_motions_never_allocate :: proc(t: ^testing.T) {
	fa := Fail_Alloc {
		backing = context.allocator,
		limit   = -1,
	}
	e: Engine
	vim_engine(t, &e, "alpha beta\ngamma delta\nepsilon zeta\n", false, fail_allocator(&fa), context.allocator)
	defer engine_destroy(&e)
	press(t, &e, "x") // populated register
	press(t, &e, "/")
	press_all(t, &e, {"b", "enter"}) // remembered search
	press_all(t, &e, {"2", "h"}) // warm the prefix capacity

	fa.count = 0
	fa.limit = 0 // every further allocation attempt would fail and be counted
	motions := [?]string {
		"l", "l", "j", "k", "w", "b", "$", "0", "e", "G", "g", "g", "n", "N", "v", "l", "l", "h", "j", "escape", "2", "h",
	}
	for k in motions {
		_, _, _, err := engine_handle_vim_key(&e, k, false)
		testing.expect_value(t, err, Error.None)
	}
	fa.limit = -1
	testing.expect_value(t, fa.count, 0)
	testing.expect_value(t, engine_revision(&e), u64(1))
}

@(test)
vim_combining_scalar_and_insert_escape :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "e\u0301x\n")
	defer engine_destroy(&e)
	press(t, &e, "l")
	testing.expect_value(t, engine_selection(&e), sel(1, 1))
	press(t, &e, "x")
	testing.expect_value(t, engine_text(&e), "ex\n")
	press(t, &e, "h")
	press(t, &e, "p")
	testing.expect_value(t, engine_text(&e), "e\u0301x\n")
	engine_set_selection(&e, sel(5, 5))
	press(t, &e, "i")
	press(t, &e, "escape")
	testing.expect_value(t, engine_selection(&e), sel(5, 5))
	press(t, &e, "i")
	ok, err := engine_insert_text(&e, "日🙂")
	expect_ok(t, ok, err)
	press(t, &e, "escape")
	testing.expect_value(t, engine_selection(&e), sel(8, 8))
}

@(test)
vim_reveals_custom_row_after_block :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "0\n1\n2\n3\n4\n5")
	defer engine_destroy(&e)
	engine_set_viewport_height(&e, 20)
	hm := engine_heightmap_mut(&e)
	heightmap.set_text_heights(hm, []heightmap.Text_Update{{line = 1, height = 60}})
	heightmap.set_blocks(hm, []heightmap.Block_Entry{{line = 5, above = 30, below = 10}})
	press(t, &e, "G")
	testing.expect_value(t, engine_scroll_top(&e), f32(170))
	press(t, &e, "g")
	press(t, &e, "g")
	testing.expect_value(t, engine_scroll_top(&e), f32(0))
}

@(test)
vim_undo_across_load_then_branch :: proc(t: ^testing.T) {
	e: Engine
	vim_engine(t, &e, "日本語")
	defer engine_destroy(&e)
	press(t, &e, "x")
	testing.expect_value(t, engine_set_doc(&e, "other"), Error.None)
	press(t, &e, "u")
	testing.expect_value(t, engine_text(&e), "日本語")
	testing.expect_value(t, document.history_redo_depth(&e.history), uint(1))
	press(t, &e, "l")
	press(t, &e, "x")
	testing.expect_value(t, document.history_redo_depth(&e.history), uint(0))
	press(t, &e, "r", true)
	testing.expect_value(t, engine_text(&e), "日語")
}
