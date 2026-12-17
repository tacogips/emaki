#+build darwin
#+test
package document_host_contracts

// Public API probes for the read-only document host. Keep editable input
// sessions and full-width block rows out of its selection and media policy.
import "core:testing"
import ime "../../vendor/gekko/ime"
import rich "../../odin/rich"
import rl "../../odin/rich_layout"
import typography "../../odin/typography"

Observation :: struct {
	session: ^ime.Session,
	calls: int,
	kind: ime.Change_Kind,
	was_original, already_published: bool,
}

observe :: proc(user: rawptr, kind: ime.Change_Kind, old, next: ime.View) {
	o := (^Observation)(user)
	current := ime.session_read(o.session)
	o.calls += 1
	o.kind = kind
	// Only store comparisons. Both views borrow the session's buffers.
	o.was_original = old.text == "ab" && !old.has_mark
	o.already_published = current.text == next.text && current.text != old.text &&
	                      current.has_mark == next.has_mark &&
	                      current.sel_lo == next.sel_lo && current.sel_hi == next.sel_hi
}

@(test)
editable_session_publishes_before_notifying :: proc(t: ^testing.T) {
	for marking in ([?]bool{false, true}) {
		session: ime.Session
		o := Observation{session = &session}
		err := ime.session_init(&session, "ab", 0, 0, {changed = observe}, &o)
		testing.expect_value(t, err, ime.Error.None)
		if err != .None {return}
		defer ime.session_destroy(&session)
		if marking {
			err = ime.mark_text(&session, "に", ime.MISSING, ime.MISSING)
		} else {
			err = ime.insert_text(&session, "x", ime.MISSING)
		}
		testing.expect_value(t, err, ime.Error.None)
		testing.expect_value(t, o.calls, 1)
		testing.expect_value(t, o.kind, ime.Change_Kind.Mark if marking else ime.Change_Kind.Commit)
		testing.expect(t, o.was_original && o.already_published)
		published := ime.session_read(&session)
		testing.expect_value(t, published.text, "にab" if marking else "xab")
		testing.expect_value(t, published.has_mark, marking)
	}
}

@(test)
block_row_uses_viewport_width_before_clipping :: proc(t: ^testing.T) {
	work: rl.Workspace
	plan: rl.Plan
	err := rl.workspace_init(&work, context.allocator)
	testing.expect_value(t, err, rl.Error.None)
	if err != .None {return}
	defer rl.workspace_destroy(&work)
	defer rl.plan_destroy(&plan)
	font, status := typography.named_font("Helvetica")
	testing.expect(t, status == .Ok)
	if status != .Ok {return}
	elements := []rich.Rich_Element{
		{id = 9, pos = 0, display = .Block, media = rich.Image{"a", "b"}, metrics = {width = 20, height = 40}},
	}
	for width in ([?]i32{200, 120}) {
		options := rl.Options{
			inputs = {viewport = {0, 0, width, 100}, wrap_width = width, wrap = true},
			font = {size = 16, weight = 400, line_height = 20, family = font},
			foreground = {0, 0, 0, 1},
		}
		err = rl.build(&plan, &work, {text = "\uFFFC", elements = elements}, options)
		testing.expect_value(t, err, rl.Error.None)
		if err != .None {return}
		v := rl.view(&plan)
		testing.expect_value(t, len(v.raw_media), 1)
		testing.expect_value(t, len(v.media), 1)
		if len(v.raw_media) != 1 || len(v.media) != 1 {return}
		testing.expect_value(t, v.raw_media[0].id, u64(9))
		testing.expect_value(t, v.raw_media[0].rect.w, width)
		testing.expect_value(t, v.raw_media[0].rect.h, i32(40))
		testing.expect_value(t, v.media[0].rect, v.raw_media[0].rect)
		testing.expect_value(t, elements[0].metrics.width, f32(20))
	}
}
