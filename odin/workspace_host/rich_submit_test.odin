#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import re "../rich_editor"
import rc "../rich_commands"
import strip "../strip"
import sw "../strip_window"
import win "../../vendor/gekko/window"

// Rich submission through the real strip route (see rich-submission.md). The
// Rich pane sits at a nonzero spec index beside a Code pane, with a real strip
// layout and no GPU.

Submit_Pair :: struct {
	code, rich: int,
	user:       rawptr,
	index:      int,
	key:        u64,
}

submit_pair_code :: proc(user: rawptr, index: int, key: u64) {
	r := (^Submit_Pair)(user)
	r.code += 1
	r.user, r.index, r.key = user, index, key
}

submit_pair_rich :: proc(user: rawptr, index: int, key: u64) {
	r := (^Submit_Pair)(user)
	r.rich += 1
	r.user, r.index, r.key = user, index, key
}

submit_pair_observer :: proc(r: ^Submit_Pair) -> Observer {
	return {user = r, submitted = submit_pair_code, rich_submitted = submit_pair_rich}
}

rich_submit_fixture :: proc(t: ^testing.T, ws: ^Workspace, app: ^sw.App, observer: Observer, seed := "seed") -> bool {
	specs := [2]Pane_Spec{
		{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "code"},
		{kind = .Rich, title = "Rich", width = strip.proportion(1, 2), rich_text = seed},
	}
	cfg := Config{observer = observer, requested_title = "Rich"}
	if !testing.expect_value(t, init(ws, cfg, specs[:]), Error.None) {return false}
	h := &app.host
	env := sw.Env{text = {make = test_text, destroy = test_drop_text}}
	if !testing.expect_value(t, sw.host_init(h, env, strip_config()), sw.Host_Status.Ok) {return false}
	m := win.Metrics{width = 960, height = 600, scale = 1, pixel_w = 960, pixel_h = 600, revision = 1}
	sw.host_resize(h, sw.metrics_in(m), 0)
	if !testing.expect_value(t, attach(ws, app, 0), Error.None) {return false}
	app.cfg.user = ws
	for i in 0 ..< ws.nboxes {h.recs[i].ops.draw = nil}
	sw.host_focus(h, true, 0)
	if !testing.expect(t, workspace_metrics(ws, m)) {return false}
	ws.frame = {valid = true, seq = 1, slot = -1, metrics = m}
	attempt, idx := sw.host_begin_attempt(h, 0, 1, sw.metrics_in(m))
	if !testing.expect(t, attempt == .Go) {return false}
	testing.expect(t, sw.host_encoded(h, idx))
	sw.host_end_attempt(h, 0)
	sw.host_reconcile(h, 1)
	if h.lc.slots[idx].state == .Submitted {_ = sw.host_complete(h, idx, h.lc.slots[idx].inc, true)}
	frame_end(ws)
	b := ws.boxes[1]
	return testing.expect(t, ws.published && b.has_placement && b.placement.focused && !ws.failed)
}

@(test)
rich_submit_notifies_registered_pane_once :: proc(t: ^testing.T) {
	for seed in ([2]string{"seed", "別の\ntext"}) {
		ws: Workspace
		app: sw.App
		rec: Submit_Pair
		defer drop_pointer_fixture(t, &ws, &app)
		if !rich_submit_fixture(t, &ws, &app, submit_pair_observer(&rec), seed) {return}
		b, h := ws.boxes[1], &app.host
		rows: [MAX_PANES]Observation
		if !testing.expect_value(t, observe(&ws, rows[:]), 2) {return}
		testing.expect(t, rows[1].kind == .Rich && rows[1].effective_focus)
		rev := rc.revision(&b.panel.cmds)
		sel := rc.selection(&b.panel.cmds)
		history := rc.history(&b.panel.cmds)
		issued, frames := ws.st.panes[1].issued, h.cnt.frames

		keys := [?]sw.Key_In{
			{code = 36, mods = {.Command}},
			{code = 36, mods = {.Command}, is_repeat = true},
			{code = 76, mods = {.Command}},
			{code = 36, mods = {.Command, .Shift}},
			{code = 36, mods = {.Command, .Control}},
			{code = 36, mods = {.Command, .Option}},
		}
		for ev, i in keys {
			testing.expect(t, sw.host_key(h, ev, u64(i + 2)))
			testing.expect_value(t, rec.rich, i + 1)
		}
		testing.expect(t, rec.user == rawptr(&rec))
		testing.expect_value(t, rec.index, rows[1].index)
		testing.expect_value(t, rec.index, 1)
		testing.expect_value(t, rec.key, rows[1].key)
		// The pane reply consumes the key and asks for no repaint.
		reply := rich_key(b, {code = 36, mods = {.Command}})
		testing.expect(t, reply.handled && !reply.damage)
		testing.expect_value(t, rec.rich, len(keys) + 1)

		testing.expect_value(t, rec.code, 0)
		testing.expect_value(t, re.state(&b.panel).content.text, seed)
		testing.expect_value(t, rc.revision(&b.panel.cmds), rev)
		testing.expect_value(t, rc.selection(&b.panel.cmds), sel)
		testing.expect_value(t, rc.history(&b.panel.cmds), history)
		testing.expect(t, b.lease_debt == 0 && ws.st.panes[1].issued == issued && h.cnt.frames == frames)
		testing.expect(t, !ws.failed)
	}
}

@(test)
rich_submit_without_rich_observer_is_consumed :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	rec: Submit_Pair
	defer drop_pointer_fixture(t, &ws, &app)
	if !rich_submit_fixture(t, &ws, &app, {}) {return}
	b, h := ws.boxes[1], &app.host
	enter := sw.Key_In{code = 36, mods = {.Command}}
	testing.expect(t, sw.host_key(h, enter, 2))
	reply := rich_key(b, {code = 36, mods = {.Command}})
	testing.expect(t, reply.handled && !reply.damage)
	// A Code-only observer keeps its meaning.
	ws.cfg.observer = Observer{user = &rec, submitted = submit_pair_code}
	testing.expect(t, sw.host_key(h, enter, 3))
	testing.expect_value(t, rec.code, 0)
	testing.expect_value(t, rec.rich, 0)
	testing.expect_value(t, re.state(&b.panel).content.text, "seed")
	testing.expect(t, !ws.failed)
}

@(test)
rich_submit_ignores_other_keys_focus_and_failures :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	rec: Submit_Pair
	defer drop_pointer_fixture(t, &ws, &app)
	if !rich_submit_fixture(t, &ws, &app, submit_pair_observer(&rec)) {return}
	b, h := ws.boxes[1], &app.host
	enter := sw.Key_In{code = 36, mods = {.Command}}
	// Command-S is not a submission for an ordinary Rich pane.
	testing.expect(t, !sw.host_key(h, {code = 1, shortcut = 's', mods = {.Command}}, 2))
	testing.expect(t, !sw.host_key(h, {code = 1, shortcut = 'd', mods = {.Command}}, 3))
	testing.expect_value(t, rec.rich, 0)
	testing.expect(t, sw.host_key(h, {text = "x"}, 4))
	testing.expect_value(t, re.state(&b.panel).content.text, "xseed")
	testing.expect(t, sw.host_key(h, {code = 36}, 5))
	testing.expect_value(t, re.state(&b.panel).content.text, "x\nseed")
	testing.expect_value(t, rec.rich, 0)

	// A blurred window delivers nothing.
	sw.host_focus(h, false, 6)
	testing.expect(t, !sw.host_key(h, enter, 7))
	testing.expect_value(t, rec.rich, 0)
	sw.host_focus(h, true, 8)
	testing.expect(t, sw.host_key(h, enter, 9))
	testing.expect_value(t, rec.rich, 1)

	// A placement without focus leaves the editor unfocused.
	placed := b.placement
	b.placement.focused = false
	testing.expect(t, !rich_key(b, {code = 36, mods = {.Command}}).handled)
	testing.expect_value(t, rec.rich, 1)
	b.placement = placed

	// Injected: configuration fails before dispatch.
	ws.have_metrics = false
	testing.expect(t, !sw.host_key(h, enter, 10))
	testing.expect_value(t, rec.rich, 1)
	ws.have_metrics = true
	testing.expect(t, sw.host_key(h, enter, 11))
	testing.expect_value(t, rec.rich, 2)

	// With Code focused only the Code observer hears the chord.
	if !testing.expect_value(t, focus(&ws, ws.dec_keys[0], 12), Error.None) {return}
	testing.expect(t, sw.host_key(h, enter, 13))
	testing.expect_value(t, rec.code, 1)
	testing.expect_value(t, rec.rich, 2)
	testing.expect_value(t, rec.index, 0)
	testing.expect_value(t, rec.key, ws.dec_keys[0])
	testing.expect(t, !ws.failed)
}

@(test)
rich_submit_dispatch_error_is_silent :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	rec: Submit_Pair
	defer drop_pointer_fixture(t, &ws, &app)
	if !rich_submit_fixture(t, &ws, &app, submit_pair_observer(&rec)) {return}
	// Injected: the editor refuses the delivery with a native error.
	ws.boxes[1].panel.input_dead = true
	_ = sw.host_key(&app.host, {code = 36, mods = {.Command}}, 2)
	testing.expect_value(t, rec.rich, 0)
	testing.expect_value(t, rec.code, 0)
	testing.expect(t, ws.failed && ws.first_err == .Component)
}

@(test)
rich_submit_composition_routes :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	rec: Submit_Pair
	defer drop_pointer_fixture(t, &ws, &app)
	if !rich_submit_fixture(t, &ws, &app, submit_pair_observer(&rec)) {return}
	b, h := ws.boxes[1], &app.host
	native := win.Key{kind = .Down, key_code = 36, modifiers = {.Command}}
	marked := re.dispatch(&b.panel, re.Event{kind = .Mark, text = "に"})
	if !testing.expect(t, marked.err == .None && b.panel.comp.active && composing(&ws)) {return}

	// The native hook consumes Command-Return while composing without submitting.
	testing.expect(t, workspace_key(nil, &app, native))
	testing.expect_value(t, rec.rich, 0)
	testing.expect(t, b.panel.comp.active)

	// Direct strip delivery still submits and leaves the mark alone.
	testing.expect(t, sw.host_key(h, {code = 36, mods = {.Command}}, 2))
	testing.expect_value(t, rec.rich, 1)
	testing.expect(t, b.panel.comp.active)

	committed := re.dispatch(&b.panel, re.Event{kind = .Commit, text = "に"})
	testing.expect(t, committed.err == .None && !composing(&ws))
	testing.expect(t, workspace_key(nil, &app, native))
	testing.expect_value(t, rec.rich, 2)

	// While composing, Command-S passes through and keeps the mark. Plain
	// Enter resolves it and edits without submitting.
	again := re.dispatch(&b.panel, re.Event{kind = .Mark, text = "ほ"})
	if !testing.expect(t, again.err == .None && b.panel.comp.active) {return}
	testing.expect(t, !sw.host_key(h, {code = 1, shortcut = 's', mods = {.Command}}, 3))
	testing.expect(t, b.panel.comp.active)
	rev := rc.revision(&b.panel.cmds)
	testing.expect(t, sw.host_key(h, {code = 36}, 4))
	testing.expect(t, !b.panel.comp.active && rc.revision(&b.panel.cmds) != rev)
	testing.expect_value(t, rec.rich, 2)
	testing.expect_value(t, rec.code, 0)
	testing.expect(t, !ws.failed)
}

// Pointer and wheel deliveries never notify, even with Command held.
@(test)
rich_submit_pointer_and_wheel_are_silent :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	rec: Submit_Pair
	defer drop_pointer_fixture(t, &ws, &app)
	if !rich_submit_fixture(t, &ws, &app, submit_pair_observer(&rec)) {return}
	b := ws.boxes[1]
	mid := [2]f64{b.body.w / 2, b.body.h / 2}
	testing.expect(t, rich_pointer(b, .Down, mid, {.Command}).handled)
	_ = rich_pointer(b, .Move, mid, {.Command})
	_ = rich_pointer(b, .Up, mid, {.Command})
	_ = rich_wheel(b, {local = mid, dy = -1, lines = true, mods = {.Command}})
	testing.expect_value(t, rec.rich, 0)
	testing.expect_value(t, rec.code, 0)
	testing.expect(t, !ws.failed)
}

// Injected: the editor reports a submission, but the pane or workspace is no
// longer healthy. rich_key is called directly because routing would stop first.
@(test)
rich_submit_unhealthy_workspace_is_silent :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	rec: Submit_Pair
	defer drop_pointer_fixture(t, &ws, &app)
	if !rich_submit_fixture(t, &ws, &app, submit_pair_observer(&rec)) {return}
	b := ws.boxes[1]
	enter := sw.Key_Event{code = 36, mods = {.Command}}
	for flag in ([3]^bool{&b.dead, &ws.closed, &ws.failed}) {
		flag^ = true
		testing.expect(t, rich_key(b, enter).handled)
		testing.expect_value(t, rec.rich, 0)
		flag^ = false
	}
	// The same delivery notifies once health is restored.
	testing.expect(t, rich_key(b, enter).handled)
	testing.expect_value(t, rec.rich, 1)
}

// Classic Rich initialization has no mode selector, so these flags are set by
// the fixture only.
@(test)
rich_submit_save_shortcut_modes :: proc(t: ^testing.T) {
	for source in ([2]bool{false, true}) {
		ws: Workspace
		app: sw.App
		rec: Submit_Pair
		defer drop_pointer_fixture(t, &ws, &app)
		if !rich_submit_fixture(t, &ws, &app, submit_pair_observer(&rec)) {return}
		b, h := ws.boxes[1], &app.host
		b.panel.source_mode, b.panel.save_shortcut = source, !source
		keys := [?]sw.Key_In{
			{code = 1, shortcut = 's', mods = {.Command}},
			{code = 1, shortcut = 's', mods = {.Command}, is_repeat = true},
			{code = 41, shortcut = 's', mods = {.Command}}, // layout-derived S
			{code = 1, mods = {.Command}}, // no layout data: physical S
			{code = 36, mods = {.Command}},
			{code = 76, mods = {.Command}},
		}
		for ev, i in keys {
			testing.expect(t, sw.host_key(h, ev, u64(i + 2)))
			testing.expect_value(t, rec.rich, i + 1)
		}
		// A layout shortcut takes precedence over the physical S key.
		testing.expect(t, !sw.host_key(h, {code = 1, shortcut = 'd', mods = {.Command}}, 10))
		for extra in ([3]sw.Mods{{.Shift}, {.Control}, {.Option}}) {
			testing.expect(t, !sw.host_key(h, {code = 1, shortcut = 's', mods = sw.Mods{.Command} + extra}, 11))
			testing.expect(t, !sw.host_key(h, {code = 36, mods = sw.Mods{.Command} + extra}, 12))
		}
		testing.expect_value(t, rec.rich, len(keys))

		// A save key that reaches the panel commits the mark once, puts the caret behind it
		// and submits. The workspace's native route stops the key first and keeps the mark.
		words := [2]string{"かな", "かに"}
		for word, i in words {
			_ = re.dispatch(&b.panel, re.Event{kind = .Key, key = "a", mods = {.Command}})
			marked := re.dispatch(&b.panel, re.Event{kind = .Mark, text = word, relative = {true, {0, 1}}})
			if !testing.expect(t, marked.err == .None && b.panel.comp.active) {return}
			before := rc.revision(&b.panel.cmds)
			code := u16(1) if i == 0 else u16(36)
			testing.expect(t, workspace_key(nil, &app, win.Key{kind = .Down, key_code = code, modifiers = {.Command}}))
			testing.expect(t, b.panel.comp.active)
			testing.expect_value(t, rec.rich, len(keys) + i)
			testing.expect_value(t, rc.revision(&b.panel.cmds), before)

			testing.expect(t, sw.host_key(h, keys[0] if i == 0 else keys[4], u64(13 + i)))
			testing.expect(t, !b.panel.comp.active)
			testing.expect_value(t, rec.rich, len(keys) + i + 1)
			testing.expect_value(t, rc.text(&b.panel.cmds), word)
			sel := rc.selection(&b.panel.cmds)
			testing.expect(t, sel.anchor == uint(len(word)) && sel.head == sel.anchor)
		}
		testing.expect_value(t, rec.code, 0)
		testing.expect(t, !ws.failed)
	}
}
