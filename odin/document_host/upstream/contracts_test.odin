#+build darwin
#+test
package upstream

// These characterize the pinned dependencies used by Document Host.
// If upstream semantics change, re-evaluate the two adapter decisions.
import "core:testing"
import ime "../../../vendor/gekko/ime"
import rich "../../rich"
import rl "../../rich_layout"
import host ".."

Observation :: struct {
	session: ^ime.Session,
	calls: int,
	kind: ime.Change_Kind,
	old_intact, new_visible, marked: bool,
}

observe :: proc(user: rawptr, kind: ime.Change_Kind, before, after: ime.View) {
	o := (^Observation)(user)
	current := ime.session_read(o.session)
	o.calls += 1
	o.kind = kind
	o.old_intact = before.text == "ab" && !before.has_mark
	o.new_visible = after.text == "xab" && current.text == after.text &&
	                current.sel_lo == after.sel_lo && current.sel_hi == after.sel_hi
	o.marked = current.has_mark && after.has_mark
}

probe_edit :: proc(t: ^testing.T, kind: ime.Change_Kind) {
	s: ime.Session
	o := Observation{session = &s}
	if !testing.expect_value(t, ime.session_init(&s, "ab", 0, 0, {changed = observe}, &o), ime.Error.None) {
		return
	}
	defer ime.session_destroy(&s)
	testing.expect_value(t, o.calls, 0)
	if kind == .Commit {
		testing.expect_value(t, ime.insert_text(&s, "x", ime.MISSING), ime.Error.None)
	} else {
		testing.expect_value(t, ime.mark_text(&s, "x", ime.MISSING, ime.MISSING), ime.Error.None)
	}
	testing.expect_value(t, o.calls, 1)
	testing.expect_value(t, o.kind, kind)
	testing.expect(t, o.old_intact && o.new_visible)
	testing.expect_value(t, o.marked, kind == .Mark)
	final := ime.session_read(&s)
	testing.expect_value(t, final.text, "xab")
	testing.expect_value(t, final.has_mark, kind == .Mark)
}

@(test)
change_notification_cannot_veto_insert_or_mark :: proc(t: ^testing.T) {
	probe_edit(t, .Commit)
	probe_edit(t, .Mark)
}

@(test)
block_layout_expands_but_host_fit_preserves_natural_width :: proc(t: ^testing.T) {
	w: rl.Workspace
	p: rl.Plan
	if !testing.expect_value(t, rl.workspace_init(&w, context.allocator), rl.Error.None) {return}
	defer rl.workspace_destroy(&w)
	defer rl.plan_destroy(&p)
	content := rl.Content{
		text = "\uFFFC",
		elements = []rich.Rich_Element{{
			id = 1, pos = 0, display = .Block, media = rich.Image{"a", "b"},
			metrics = {width = 20, height = 10},
		}},
	}
	options := rl.Options{
		inputs = {viewport = {0, 0, 200, 100}, wrap_width = 200, wrap = true},
		font = {size = 16, weight = 400, line_height = 20},
		foreground = {0, 0, 0, 1},
	}
	if !testing.expect_value(t, rl.build(&p, &w, content, options), rl.Error.None) {return}
	v := rl.view(&p)
	if !testing.expect_value(t, len(v.raw_media), 1) {return}
	testing.expect_value(t, v.raw_media[0].rect.w, i32(200))
	testing.expect_value(t, v.raw_media[0].rect.h, i32(10))
	fw, fh, ok := host.fit_slot(20, 10, 200, true)
	testing.expect(t, ok && fw == 20 && fh == 10)
}
