#+build darwin
#+test
package stream_composer

import "base:runtime"
import "core:testing"
import dv "../document_view"
import "../document"

@(test)
windowed_history_reuses_only_unchanged_rows :: proc(t: ^testing.T) {
	h: History
	history_init(&h,context.allocator)
	defer history_destroy(&h)
	p := new(History_Projection)
	defer free(p)
	p.size,p.map_allocator = 13,context.allocator
	defer page_release(&p.pages[p.active],h.allocator)
	check_change(t,&h,{kind=.Start})
	check_change(t,&h,{kind=.Append,chunk="\t猫\nend\r"})
	check_change(t,&h,{kind=.Start})
	testing.expect_value(t,history_project(&h,p,0,513),Error.Overflow)
	if !testing.expect_value(t,history_project(&h,p,0,3),Error.None) {return}
	history_publish(&h,p)
	old := &p.pages[p.active]
	first,second,third := old.lines[0],old.lines[1],old.lines[2]
	testing.expect(t,old.count == 3 && old.widest > 0 && first.display.display != "\t猫")
	testing.expect(t,second.display.display != "end")
	u := History_Update{kind=.Append,chunk="\n"}
	testing.expect_value(t,history_stage(&h,&u),Error.None)
	p.selected,p.first,p.last = true,{1,0},{0,1}
	if !testing.expect_value(t,history_project(&h,p,0,4,&u),Error.None) {return}
	before,_ := dv.selection(&first.view)
	testing.expect_value(t,before,document.selection_cursor(0))
	next := &p.pages[1-p.active]
	testing.expect(t,next.count == 4 && next.lines[0] == first && next.lines[1] != second)
	testing.expect(t,next.lines[1].display.display == "end" && next.lines[3] == third)
	testing.expect_value(t,history_commit(&h,&u),Error.None)
	history_publish(&h,p)
	after,_ := dv.selection(&first.view)
	testing.expect_value(t,after,document.Selection{4,1})
	testing.expect_value(t,next.rows[1].selection,document.Selection{4,0})
	p.last = {0,2}
	testing.expect_value(t,history_project(&h,p,0,4),Error.Invalid)
	testing.expect(t,next.count == 4 && old.count == 0)
	p.selected = false
	testing.expect_value(t,history_project(&h,p,3,1),Error.None)
	history_publish(&h,p)
	testing.expect(t,old.count == 1 && old.lines[0] == third)
}

@(test)
history_projection_allocator_rollback :: proc(t: ^testing.T) {
	f := Fail_Allocator{backing=context.allocator,fail_at=max(int)}
	h: History
	history_init(&h,runtime.Allocator{procedure=fail_alloc,data=&f})
	defer history_destroy(&h)
	p := new(History_Projection)
	defer free(p)
	p.size,p.map_allocator = 13,context.allocator
	defer page_release(&p.pages[p.active],h.allocator)
	check_change(t,&h,{kind=.Start})
	check_change(t,&h,{kind=.Append,chunk="first\nsecond"})
	testing.expect_value(t,history_project(&h,p,0,2),Error.None)
	history_publish(&h,p)
	old := &p.pages[p.active]
	gen := dv.generation(&old.lines[0].view)
	p.selected,p.first,p.last = true,{0,1},{0,6}
	u := History_Update{kind=.Append,chunk="猫"}
	testing.expect_value(t,history_stage(&h,&u),Error.None)
	for n in 0..<256 {
		f.calls,f.fail_at = 0,n
		e := history_project(&h,p,0,2,&u)
		if e == .None {
			page_release(&p.pages[1-p.active],h.allocator)
			testing.expect(t,n > 0)
			return
		}
		testing.expect(t,e == .Allocation || e == .Layout)
		testing.expect(t,p.pages[1-p.active].count == 0 && old.rows[1].entry.content == "second")
		testing.expect_value(t,dv.generation(&old.lines[0].view),gen)
	}
	testing.expect(t,false,"projection never succeeded")
}
