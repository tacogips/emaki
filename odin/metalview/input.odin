#+build darwin
package metalview

// Input and editor commands. Points are logical target points. Every result separates
// handled, selection change and revision change so a host can notify its text client
// without treating a selection change as a text edit. Platform (UTF-16, IME) conversion
// stays at the host boundary: all ranges here are half-open UTF-8 bytes.

import "../document"
import "../editor"
import "../editor_scene"
import "../heightmap"
import ui "../../vendor/gekko/ui"

Wheel_Unit :: enum u8 {
	Points,
	Lines, // multiplied by the heightmap line height exactly once
}

@(private)
Snapshot :: struct {
	revision:  u64,
	selection: document.Selection,
	scroll:    f32,
}

// True when `v` is initialized and borrows a live engine. Every public command checks
// it first so a nil, zero or destroyed view reports .Not_Ready instead of crashing.
@(private)
usable :: proc(v: ^View) -> bool {
	return v != nil && v.ready && v.eng != nil && v.eng.ready
}

@(private)
snapshot :: proc(v: ^View) -> Snapshot {
	return Snapshot{v.eng.revision, v.eng.selection, v.eng.scroll_top}
}

@(private)
result_since :: proc(v: ^View, before: Snapshot, handled: bool) -> Input_Result {
	return Input_Result {
		handled = handled,
		selection_changed = before.selection != v.eng.selection,
		revision_changed = before.revision != v.eng.revision,
	}
}

// Shaper bound to the committed table.
@(private)
committed_shaper :: proc(v: ^View) -> editor_scene.Shaper {
	return editor_scene.Shaper{user = &v.ctx, hit = shaper_hit, measure = shaper_measure}
}

// Cancels an active pointer capture through the scene so the adapter clears its drag.
cancel_capture :: proc(v: ^View) {
	if v == nil || !v.ready || v.scene == nil || !v.scene.initialized {
		return
	}
	if v.adapter.dragging || ui.window_capture(v.scene) == v.id {
		editor_scene.adapter_pointer_cancel(&v.adapter, v.eng, committed_shaper(v), v.scene)
	}
	v.adapter.dragging = false
}

// Input needs committed geometry that matches the engine and the last requested
// parameters. After a wheel, edit, font change or resize it is rebuilt first; a failed
// rebuild rejects the input rather than hitting a stale table.
@(private)
ensure_geometry :: proc(v: ^View) -> Error {
	if !v.ready || !v.want_set {
		return .Not_Prepared
	}
	if geometry_fresh(v, v.want) {
		return .None
	}
	if err := prepare(v, v.want); err != .None {
		return err
	}
	return .None
}

// A drag that outlived its document is cancelled before any further delivery.
@(private)
drop_stale_drag :: proc(v: ^View) -> bool {
	if v.adapter.dragging && v.drag_rev != v.eng.revision {
		cancel_capture(v)
		return true
	}
	return false
}

@(private)
hit_enabled :: proc(v: ^View) -> bool {
	c := v.content
	return v.committed && !v.suspended && c.width > 0 && c.height > 0
}

// Clears the latched callback failure before a delivery.
@(private)
reset_ctx_error :: proc(v: ^View) {
	v.ctx.err = .None
	v.ctx.text_err = .None
}

// Press. Focuses on press, hit-tests the committed rows and starts a drag from the
// hit offset. With `shift` and no drag in progress the previous directed anchor is
// kept: after the new Down succeeds both the adapter's drag anchor and the engine's
// directed selection are restored to the old anchor with the hit head. A press in the
// gutter or outside the content misses the editor (focus is lost, as the scene
// dictates). Read-only engines still select. A press the scene suppresses (inactive
// window) or ignores (a capture is already held) is not handled. A failed hit callback
// releases the capture it just took and reports the failure.
pointer_down :: proc(v: ^View, p: ui.Point, shift: bool) -> (res: Input_Result, err: Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	if !ui.point_finite(p) {
		return {}, .Bad_Input
	}
	drop_stale_drag(v)
	if gerr := ensure_geometry(v); gerr != .None {
		return {}, gerr
	}
	before := snapshot(v)
	pick := ui.window_pick(v.scene, p)
	can_press := v.scene.active && ui.window_capture(v.scene) == ui.NO_ID
	on_editor := can_press && hit_enabled(v) && pick.kind == .Target && pick.id == v.id
	was_dragging := v.adapter.dragging
	old_anchor := v.eng.selection.anchor
	reset_ctx_error(v)
	editor_scene.adapter_pointer_down(&v.adapter, v.eng, committed_shaper(v), v.scene, p)
	if v.ctx.err != .None {
		// The scene already took capture for a Down whose hit failed; never leave it wedged.
		cerr := v.ctx.err
		v.last_text = v.ctx.text_err
		cancel_capture(v)
		reset_ctx_error(v)
		return result_since(v, before, false), cerr
	}
	if v.adapter.dragging {
		v.drag_rev = v.eng.revision
		if shift && !was_dragging {
			v.adapter.anchor = old_anchor
			editor.engine_set_selection(v.eng, document.Selection{old_anchor, v.eng.selection.head})
		}
	} else if ui.window_capture(v.scene) == v.id {
		cancel_capture(v) // captured without a drag (no usable geometry): release it
	}
	return result_since(v, before, on_editor), .None
}

// Drag extension; points outside clamp to the visible content edge.
pointer_move :: proc(v: ^View, p: ui.Point) -> (res: Input_Result, err: Error) {
	return deliver_drag(v, p, false)
}

// Final Up: extends once more, then ends the drag.
pointer_up :: proc(v: ^View, p: ui.Point) -> (res: Input_Result, err: Error) {
	return deliver_drag(v, p, true)
}

@(private)
deliver_drag :: proc(v: ^View, p: ui.Point, up: bool) -> (res: Input_Result, err: Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	if !ui.point_finite(p) {
		return {}, .Bad_Input
	}
	before := snapshot(v)
	if drop_stale_drag(v) {
		return result_since(v, before, true), .None
	}
	if v.adapter.dragging {
		if gerr := ensure_geometry(v); gerr != .None {
			return {}, gerr
		}
	}
	was := v.adapter.dragging
	reset_ctx_error(v)
	if up {
		editor_scene.adapter_pointer_up(&v.adapter, v.eng, committed_shaper(v), v.scene, p)
	} else {
		editor_scene.adapter_pointer_move(&v.adapter, v.eng, committed_shaper(v), v.scene, p)
	}
	if v.ctx.err != .None {
		cerr := v.ctx.err
		v.last_text = v.ctx.text_err
		if up {
			cancel_capture(v) // the scene released capture on Up; end the drag with it
		}
		reset_ctx_error(v)
		return result_since(v, before, was), cerr
	}
	return result_since(v, before, was), .None
}

// Cancels capture without blurring.
pointer_cancel :: proc(v: ^View) -> Input_Result {
	if !usable(v) {
		return {}
	}
	was := v.adapter.dragging
	cancel_capture(v)
	return Input_Result{handled = was}
}

// Window deactivation: cancels capture, then blurs; input stays suppressed until
// `activate`.
deactivate :: proc(v: ^View) -> Input_Result {
	if !usable(v) || v.scene == nil || !v.scene.initialized {
		return {}
	}
	was := v.adapter.focused || v.adapter.dragging
	editor_scene.adapter_deliver(&v.adapter, v.eng, committed_shaper(v), v.scene, ui.deactivate(v.scene))
	return Input_Result{handled = was}
}

activate :: proc(v: ^View) {
	if v != nil && v.ready && v.scene != nil {
		ui.activate(v.scene)
		invalidate(v)
	}
}

// Wheel at `p`. `delta_y` follows the GPUI convention (positive moves content down);
// it is negated exactly once into positive-downward points, and a line delta is
// multiplied by the heightmap line height exactly once. Returns true when this view's
// target won the pick. The geometry is rebuilt by the next prepare.
wheel :: proc(v: ^View, p: ui.Point, delta_y: f32, unit: Wheel_Unit = .Points) -> bool {
	if !usable(v) || !v.committed || v.suspended {
		return false
	}
	pts := -delta_y
	if unit == .Lines {
		pts *= heightmap.line_height(&v.eng.hm)
	}
	return editor_scene.adapter_wheel(&v.adapter, v.eng, v.scene, p, pts)
}

// ---- engine commands ----------------------------------------------------------

@(private)
engine_failed :: proc(v: ^View, before: Snapshot, applied: bool, eerr: editor.Error) -> (Input_Result, Error) {
	after_edit(v, before)
	if eerr != .None {
		v.last_engine = eerr
		return result_since(v, before, false), .Engine
	}
	return result_since(v, before, applied), .None
}

// A changed revision means a document transition: cancel capture before any further
// drag delivery.
@(private)
after_edit :: proc(v: ^View, before: Snapshot) {
	if before.revision != v.eng.revision {
		cancel_capture(v)
	}
}

@(private)
movement :: proc(v: ^View, before: Snapshot) -> (Input_Result, Error) {
	after_edit(v, before)
	return result_since(v, before, true), .None
}

move_left :: proc(v: ^View, extend := false) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	editor.engine_move_left(v.eng, extend)
	return movement(v, b)
}

move_right :: proc(v: ^View, extend := false) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	editor.engine_move_right(v.eng, extend)
	return movement(v, b)
}

move_up :: proc(v: ^View, extend := false) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	editor.engine_move_up(v.eng, extend)
	return movement(v, b)
}

move_down :: proc(v: ^View, extend := false) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	editor.engine_move_down(v.eng, extend)
	return movement(v, b)
}

move_line_start :: proc(v: ^View, extend := false) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	editor.engine_move_line_start(v.eng, extend)
	return movement(v, b)
}

move_line_end :: proc(v: ^View, extend := false) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	editor.engine_move_line_end(v.eng, extend)
	return movement(v, b)
}

select_all :: proc(v: ^View) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	editor.engine_select_all(v.eng)
	return movement(v, b)
}

set_selection :: proc(v: ^View, sel: document.Selection) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	editor.engine_set_selection(v.eng, sel)
	return movement(v, b)
}

insert_text :: proc(v: ^View, s: string) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	applied, err := editor.engine_insert_text(v.eng, s)
	return engine_failed(v, b, applied, err)
}

delete_backward :: proc(v: ^View) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	applied, err := editor.engine_delete_backward(v.eng)
	return engine_failed(v, b, applied, err)
}

delete_forward :: proc(v: ^View) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	applied, err := editor.engine_delete_forward(v.eng)
	return engine_failed(v, b, applied, err)
}

// A raw edit (e.g. from a platform text client). Capture is cancelled when the
// revision changes, exactly as for the typed commands.
apply_edit :: proc(
	v: ^View,
	edit: document.Edit,
	next_sel: document.Selection,
	event: document.User_Event,
	record_history: bool,
) -> (
	Input_Result,
	Error,
) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	applied, err := editor.engine_apply_edit(v.eng, edit, next_sel, event, record_history)
	return engine_failed(v, b, applied, err)
}

// Undo and redo re-read the restored selection and line count from the live engine;
// nothing saved is reused.
undo :: proc(v: ^View) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	applied, err := editor.engine_undo(v.eng)
	return engine_failed(v, b, applied, err)
}

redo :: proc(v: ^View) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	applied, err := editor.engine_redo(v.eng)
	return engine_failed(v, b, applied, err)
}

// Replaces the whole document (no history). The revision always changes, even for
// identical text, so no cached row survives.
load :: proc(v: ^View, s: string) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	b := snapshot(v)
	err := editor.engine_set_doc(v.eng, s)
	return engine_failed(v, b, err == .None, err)
}

// Replaces the whole document and rebinds the syntax language from `path` (borrowed
// only for detection; an empty path selects plaintext). The detected language ID is staged
// (no allocation, no state change) and two revision increments are reserved before the
// document changes; a failed or unpublished load discards the stage, so the previous
// language and document pairing is kept. Installing after a successful load is one
// allocation-free editor.engine_set_language call. Use for every path-bearing load or
// reload, including same-language and same-byte replacements.
load_path :: proc(v: ^View, s: string, path: string) -> (Input_Result, Error) {
	if !usable(v) {
		return {}, .Not_Ready
	}
	st, serr := syntax_stage(v, path)
	if serr != .None {
		return {}, serr
	}
	// A path load consumes two revision increments: the document, then the language.
	// Reserve both before any mutation (r <= max(u64) - 2).
	if v.eng.revision > max(u64) - 2 {
		syntax_discard(&st)
		v.last_engine = .Overflow
		return {}, .Engine
	}
	st.after_load = true
	res, lerr := load(v, s)
	if lerr != .None || !res.revision_changed {
		syntax_discard(&st)
		return res, lerr
	}
	if ierr := syntax_install_checked(v, &st); ierr != .None {
		return res, ierr
	}
	return res, .None
}
