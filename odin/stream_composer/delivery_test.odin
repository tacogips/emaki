#+build darwin
#+test
package stream_composer

import "core:testing"
import ime "../../vendor/gekko/ime"
import ed "../editor"
import gpu "../../vendor/gekko/gpu"
import win "../../vendor/gekko/window"

@(test)
code_multiline_insertion_reveals_caret :: proc(t: ^testing.T) {
	c: Composer
	testing.expect_value(t,init(&c,{mode=.Code},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	s,_ := access(&c)
	r := insert_text(&c,"a\nb\nc\nd\ne\nf")
	testing.expect(t,r.changed && r.err == .None)
	testing.expect(t,ed.engine_scroll_top(&s.input.code) > 0)
}

@(test)
code_multiline_commit_bypasses_single_line_session :: proc(t: ^testing.T) {
	c: Composer
	testing.expect_value(t,init(&c,{mode=.Code,initial="keep"},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	s,_ := access(&c)
	// An idle commit (missing replacement) carrying hard breaks is one
	// recorded edit over the selection, in both LF and CRLF forms.
	r := deliver(&c,.Insert,"a\nb\r\nc",ime.MISSING,ime.MISSING)
	testing.expect(t,r.handled && r.changed && r.err == .None)
	testing.expect_value(t,text_session(s,s.input).last,ime.Error.None)
	d,_ := draft(&c)
	testing.expect_value(t,d.text,"a\nb\r\nckeep")
	testing.expect_value(t,key(&c,"z",{.Command}).changed,true)
	d,_ = draft(&c)
	testing.expect_value(t,d.text,"keep")
	// An explicit replacement range stays in projected-line coordinates:
	// the session refuses the hard break and the draft is untouched.
	r = deliver(&c,.Insert,"x\ny",{0,0},{0,0})
	testing.expect(t,r.handled && !r.changed && r.err == .Invalid)
	testing.expect_value(t,text_session(s,s.input).last,ime.Error.Hard_Break)
	d,_ = draft(&c)
	testing.expect_value(t,d.text,"keep")
	// While composing, a hard-break commit is refused and the mark survives.
	testing.expect_value(t,deliver(&c,.Mark,"かん",ime.MISSING,ime.MISSING).err,Error.None)
	r = deliver(&c,.Insert,"x\ny",ime.MISSING,ime.MISSING)
	testing.expect(t,r.handled && r.err == .Invalid)
	d,_ = draft(&c)
	testing.expect(t,d.marked && d.text == "かんkeep")
	testing.expect_value(t,deliver(&c,.Cancel,"",ime.MISSING,ime.MISSING).err,Error.None)
	d,_ = draft(&c)
	testing.expect_value(t,d.text,"keep")
	// Rich commits already accept multiline payloads through the bridge.
	c2: Composer
	testing.expect_value(t,init(&c2,{mode=.Rich},context.allocator,context.allocator),Error.None)
	defer destroy(&c2)
	testing.expect_value(t,layout_test(&c2).err,Error.None)
	r = deliver(&c2,.Insert,"行1\n行2",ime.MISSING,ime.MISSING)
	testing.expect(t,r.handled && r.changed && r.err == .None)
	d,_ = draft(&c2)
	testing.expect_value(t,d.text,"行1\n行2")
}

@(test)
invalid_utf8_delivery_records_error_and_preserves_draft :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		testing.expect_value(t,init(&c,{mode=mode,initial="keep"},context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		s,_ := access(&c)
		for op in ([2]Delivery{.Insert,.Mark}) {
			r := deliver(&c,op,"\xff",ime.MISSING,ime.MISSING)
			testing.expect(t,r.handled && !r.changed && r.err == .Invalid)
			testing.expect_value(t,text_session(s,s.input).last,ime.Error.Invalid_UTF8)
			d,_ := draft(&c)
			testing.expect(t,d.text == "keep" && !d.marked)
		}
		testing.expect_value(t,deliver(&c,.Insert,"!",ime.MISSING,ime.MISSING).err,Error.None)
		testing.expect_value(t,text_session(s,s.input).last,ime.Error.None)
	}
}

@(test)
code_busy_delivery_records_session_error :: proc(t: ^testing.T) {
	c: Composer
	testing.expect_value(t,init(&c,{},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	s,_ := access(&c)
	s.input.input.code.in_native = true
	r := deliver(&c,.Insert,"x",ime.MISSING,ime.MISSING)
	s.input.input.code.in_native = false
	testing.expect_value(t,r.err,Error.Busy)
	testing.expect_value(t,s.input.input.text.last,ime.Error.Busy)
}

@(test)
composition_gates_submission_cancel_and_focus_transfer :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		testing.expect_value(t,init(&c,{mode=mode},context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		testing.expect(t,insert_text(&c,"a🙂b").changed)
		// Reject a replacement starting inside the emoji's surrogate pair.
		bad := deliver(&c,.Mark,"漢",{1,0},{2,1})
		testing.expect_value(t,bad.err,Error.Invalid)
		d,_ := draft(&c)
		testing.expect(t,!d.marked && d.text == "a🙂b")
		mark := deliver(&c,.Mark,"かん",{2,0},{1,2})
		testing.expect_value(t,mark.err,Error.None)
		d,_ = draft(&c)
		testing.expect(t,d.marked && d.text == "aかんb")
		// A rejected oversized resize must not commit the active composition.
		box := gpu.Rect{0,0,320,20400}
		metrics := win.Metrics{width=320,height=20400,scale=1,pixel_w=320,pixel_h=20400,revision=2}
		testing.expect_value(t,configure(&c,box,box,metrics,false).err,Error.Overflow)
		d,_ = draft(&c)
		testing.expect(t,d.marked && d.focused && d.text == "aかんb")
		blocked := key(&c,"enter",{.Command})
		n,_ := history_count(&c)
		testing.expect(t,blocked.handled && !blocked.submitted && !blocked.changed && n == 0)
		cancel := key(&c,"escape",{})
		testing.expect_value(t,cancel.err,Error.None)
		d,_ = draft(&c)
		testing.expect(t,!d.marked && d.text == "a🙂b")
		testing.expect_value(t,deliver(&c,.Mark,"かん",{2,0},{1,2}).err,Error.None)
		testing.expect_value(t,deliver(&c,.Insert,"漢",ime.MISSING,ime.MISSING).err,Error.None)
		d,_ = draft(&c)
		testing.expect(t,!d.marked && d.text == "a漢b")
		testing.expect_value(t,deliver(&c,.Mark,"字",{1,0},ime.MISSING).err,Error.None)
		testing.expect_value(t,focus(&c,.History).err,Error.None)
		d,_ = draft(&c)
		testing.expect(t,!d.marked && d.text == "a漢字b")
		testing.expect(t,!deliver(&c,.Insert,"遅延",ime.MISSING,ime.MISSING).handled)
		testing.expect_value(t,focus(&c,.Editor).err,Error.None)
		r := key(&c,"enter",{.Command})
		testing.expect(t,r.submitted && r.id == 0)
		v,ok,_ := history_at(&c,0)
		testing.expect(t,ok && v.content == "a漢字b")
		testing.expect_value(t,deliver(&c,.Insert,"新",ime.MISSING,ime.MISSING).err,Error.None)
		d,_ = draft(&c)
		testing.expect_value(t,d.text,"新")
	}
}

@(test)
readonly_draft_rejects_ime_but_can_send :: proc(t: ^testing.T) {
	c: Composer
	cfg := ed.config_default()
	cfg.read_only = true
	testing.expect_value(t,init(&c,{code=cfg,initial="定型文"},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c).err,Error.None)
	for op in ([2]Delivery{.Insert,.Mark}) {
		r := deliver(&c,op,"拒否",ime.MISSING,ime.MISSING)
		testing.expect(t,r.handled && !r.changed)
	}
	d,_ := draft(&c)
	testing.expect(t,d.text == "定型文" && !d.marked)
	testing.expect(t,key(&c,"enter",{.Command}).submitted)
	testing.expect(t,!insert_text(&c,"不可").changed)
}

@(test)
unrecognized_command_preserves_active_composition :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		testing.expect_value(t,init(&c,{mode=mode},context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		testing.expect_value(t,deliver(&c,.Mark,"漢",{1,0},ime.MISSING).err,Error.None)
		before,_ := draft(&c)
		testing.expect(t,before.marked && before.text == "漢")
		r := key(&c,"q",{.Command})
		after,_ := draft(&c)
		testing.expect(t,!r.handled && r.err == .None && after.marked && after.text == before.text)
		testing.expect_value(t,deliver(&c,.Cancel,"",ime.MISSING,ime.MISSING).err,Error.None)
		after,_ = draft(&c)
		testing.expect(t,!after.marked && after.text == "")
	}
}
