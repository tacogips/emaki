#+build darwin
#+test
package stream_composer

import "core:testing"
import ime "../../vendor/gekko/ime"
import ed "../editor"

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
