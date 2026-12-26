#+build darwin
#+test
package emaki_workspace_host

import "core:mem"
import "core:testing"
import strip "../strip"
import sw "../strip_window"
import dec "./decision"

@(test)
close_zero_workspace_is_inert :: proc(t: ^testing.T) {
	ws: Workspace
	close(&ws)
	testing.expect(t, !ws.closed && !ws.ime_pending_detach)
	testing.expect_value(t, destroy(&ws), Error.None)
}

Focus_Recorder :: struct { calls: int, index: int, key: u64 }
record_focus :: proc(user: rawptr, index: int, key: u64) {
	r := (^Focus_Recorder)(user)
	r.calls += 1
	r.index = index
	r.key = key
}

// The observer's context is distinct from the command map's context. A
// duplicate host gain must not produce a second focus notification.
@(test)
focus_observer_context_and_duplicate_gain :: proc(t: ^testing.T) {
	observer, command_context: Focus_Recorder
	ws: Workspace
	ws.cfg.observer = Observer{user = &observer, focus = record_focus}
	ws.cfg.user = &command_context
	ws.dec_keys[0] = 11
	ws.st = dec.init(ws.dec_storage[:1], ws.dec_keys[:1], 11)
	b := Pane_Box{ws = &ws, host_id = sw.Pane_Id(3)}
	pane_focus(b.host_id, &b, true)
	pane_focus(b.host_id, &b, true)
	testing.expect_value(t, observer.calls, 1)
	testing.expect_value(t, observer.index, 0)
	testing.expect_value(t, observer.key, u64(11))
	testing.expect_value(t, command_context.calls, 0)
	// An unrelated host ID cannot clear the latch; a real loss permits a
	// later gain to notify exactly once again.
	pane_focus(sw.Pane_Id(4), &b, false)
	pane_focus(b.host_id, &b, true)
	testing.expect_value(t, observer.calls, 1)
	pane_focus(b.host_id, &b, false)
	pane_focus(b.host_id, &b, true)
	pane_focus(b.host_id, &b, true)
	testing.expect_value(t, observer.calls, 2)
}

// Physical slots own distinct leases. Closing with both in flight cannot
// release the pane until the final completion, even when callbacks repeat.
reserve_fixture :: proc(ws: ^Workspace, phys: int, inc: u64) {
	ws.frame = {valid=true, seq=7, slot=phys}
	ws.app.host.lc.slots[phys] = {state=.Reserved, seq=7, inc=inc}
	ws.app.host.slots[phys] = {live=true, inc=inc, meta={seq=7}}
}

@(test)
physical_slots_retire_once_after_close :: proc(t: ^testing.T) {
	ws: Workspace
	ws.dec_keys[0] = 17
	ws.st = dec.init(ws.dec_storage[:1], ws.dec_keys[:1], 17)
	_ = dec.apply(&ws.st, .tier, 17, 2, 0, 0)
	b := Pane_Box{ws = &ws}
	app: sw.App
	ws.app, ws.boxes[0] = &app, &b
	ws.st.panes[0].bridge_gone = true
	reserve_fixture(&ws,0,11)
	testing.expect(t, ticket_pin(&b, -1, true) == nil)
	testing.expect(t, ticket_pin(&b, 0, false) == nil)
	a := ticket_pin(&b, 0, true)
	reserve_fixture(&ws,1,12)
	c := ticket_pin(&b, 1, true)
	testing.expect(t, a != nil && c != nil)
	if a == nil || c == nil { return }
	testing.expect(t, a.serial == 1 && c.serial == 2 && b.lease_debt == 2)
	testing.expect(t, ticket_pin(&b, 0, true) == nil)
	_ = dec.apply(&ws.st, .close, 17, 0, 0, 0)
	_ = dec.apply(&ws.st, .permit, 17, 0, 0, 0)
	app.host.lc.slots = {}
	app.host.slots[0].sub, app.host.slots[1].sub = true,true
	app.host.slots[1].retiring = .Failure
	testing.expect_value(t,ticket_observation(&b,c),sw.Retirement.Failure)
	ticket_finish(&b, c)
	ticket_finish(&b, c)
	testing.expect(t, b.lease_debt == 1 && !b.releasable)
	testing.expect_value(t,ticket_observation(&b,a),sw.Retirement.Pending)
	app.host.slots[0].retiring = .Success
	app.host.slots[0].inc = 13
	testing.expect_value(t,ticket_observation(&b,a),sw.Retirement.Pending)
	app.host.slots[0].inc = 11
	testing.expect_value(t,ticket_observation(&b,a),sw.Retirement.Success)
	ticket_finish(&b, a)
	ticket_finish(&b, a)
	testing.expect(t, b.lease_debt == 0 && b.releasable)
	testing.expect(t, ws.dec_storage[0].retired == 2 && ws.dec_storage[0].freed)
}

Fault_Allocator :: struct {
	backing: mem.Allocator,
	calls, fail_at: int,
	watch: ^Pane_Box,
	content: rawptr,
	content_frees: int,
	box_frees, retired_payloads: int,
}
fault_allocate :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Fault_Allocator)(data)
	if mode == .Free && f.content != nil && old_memory == f.content {f.content_frees += 1}
	if mode == .Free && f.watch != nil && old_memory == f.watch {
		// Inspect the registered box while the backing allocator still owns it.
		// Count a second free without dereferencing the stale address.
		f.box_frees += 1
		if f.box_frees == 1 {
			b := f.watch
			if b.destroyed && b.ws.boxes[b.spec_index] == nil && b.ws.destroys == 1 &&
			   !b.code_ready && !b.panel_ready && !b.panel.ready && !b.bridge_up && !b.session_attached &&
			   (f.content == nil || f.content_frees == 1) {
				f.retired_payloads += 1
			}
		}
	}
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.fail_at { return nil, .Out_Of_Memory }
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Validation precedes ownership transfer, even when the allocator would
// fail its first request. The same workspace remains usable after rejection.
@(test)
invalid_configuration_does_not_allocate :: proc(t: ^testing.T) {
	specs := [?]Pane_Spec{
		{kind = .Code, title = "first", width = strip.proportion(1, 2)},
		{kind = .Code, title = "duplicate", width = strip.proportion(1, 2)},
	}
	f := Fault_Allocator{backing = context.allocator, fail_at = 1}
	a := mem.Allocator{procedure = fault_allocate, data = &f}
	ws: Workspace
	testing.expect_value(t, init(&ws, {}, specs[:], a), Error.Invalid)
	testing.expect_value(t, f.calls, 0)
	testing.expect_value(t, init(&ws, {}, nil, a), Error.Invalid)
	testing.expect_value(t, f.calls, 0)
	testing.expect(t, !ws.modal_ok && ws.nboxes == 0 && len(ws.specs) == 0)
	testing.expect_value(t, destroy(&ws), Error.None)
	f.fail_at = 0
	testing.expect_value(t, init(&ws, {}, specs[:1], a), Error.None)
	testing.expect_value(t, destroy(&ws), Error.None)
}

// Retrying the same nonempty configuration after an allocation failure must
// produce an owned workspace that can be destroyed normally.
@(test)
failed_init_retries_same_configuration :: proc(t: ^testing.T) {
	specs := [?]Pane_Spec{{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "retry"}}
	f := Fault_Allocator{backing = context.allocator, fail_at = 1}
	a := mem.Allocator{procedure = fault_allocate, data = &f}
	ws: Workspace
	testing.expect_value(t, init(&ws, {}, specs[:], a), Error.Allocation)
	testing.expect(t, !ws.modal_ok && ws.nboxes == 0)
	f.fail_at = 0
	testing.expect_value(t, init(&ws, {}, specs[:], a), Error.None)
	if ws.modal_ok {
		testing.expect_value(t, ws.specs[0].title, "Code")
		testing.expect_value(t, ws.specs[0].code_text, "retry")
	}
	testing.expect_value(t, destroy(&ws), Error.None)
}

// The second row fails after the first row's strings have been retained.
// Rollback must release both completed and partially copied rows.
@(test)
later_spec_string_failure_unwinds :: proc(t: ^testing.T) {
	specs := [?]Pane_Spec{
		{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "a", doc_text = "b", rich_text = "c", diagram_ops = "d"},
		{kind = .Document, title = "Document", width = strip.proportion(1, 2), code_text = "e", doc_text = "f", rich_text = "g", diagram_ops = "h"},
	}
	for n in 7 ..= 11 {
		f := Fault_Allocator{backing = context.allocator, fail_at = n}
		a := mem.Allocator{procedure = fault_allocate, data = &f}
		ws: Workspace
		testing.expect_value(t, init(&ws, {}, specs[:], a), Error.Allocation)
		testing.expect(t, !ws.modal_ok && ws.nboxes == 0 && len(ws.specs) == 0)
		testing.expect_value(t, destroy(&ws), Error.None)
		f.fail_at = 0
		testing.expect_value(t, init(&ws, {}, specs[:], a), Error.None)
		testing.expect_value(t, destroy(&ws), Error.None)
	}
}

// Both rows have been copied when allocation of the first pane box fails.
// Rollback must free the complete spec array as well as all ten strings.
@(test)
first_box_failure_after_two_rows_unwinds :: proc(t: ^testing.T) {
	specs := [?]Pane_Spec{
		{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "a", doc_text = "b", rich_text = "c", diagram_ops = "d"},
		{kind = .Document, title = "Document", width = strip.proportion(1, 2), code_text = "e", doc_text = "f", rich_text = "g", diagram_ops = "h"},
	}
	f := Fault_Allocator{backing = context.allocator, fail_at = 12}
	a := mem.Allocator{procedure = fault_allocate, data = &f}
	ws: Workspace
	testing.expect_value(t, init(&ws, {}, specs[:], a), Error.Allocation)
	testing.expect_value(t, f.calls, 12)
	testing.expect(t, !ws.modal_ok && ws.nboxes == 0 && len(ws.specs) == 0)
	testing.expect_value(t, destroy(&ws), Error.None)
	f.fail_at = 0
	testing.expect_value(t, init(&ws, {}, specs[:], a), Error.None)
	testing.expect_value(t, destroy(&ws), Error.None)
}

// Fail the spec array, each retained string, and the pane box allocation.
// The test allocator detects leaks and invalid frees when the test ends.
@(test)
init_string_failure_unwinds_and_allows_retry :: proc(t: ^testing.T) {
	specs := [?]Pane_Spec{{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "code", doc_text = "doc", rich_text = "rich", diagram_ops = "ops"}}
	for n in 1 ..= 7 {
		f := Fault_Allocator{backing = context.allocator, fail_at = n}
		a := mem.Allocator{procedure = fault_allocate, data = &f}
		ws: Workspace
		err := init(&ws, {}, specs[:], a)
		testing.expect_value(t, err, Error.Allocation)
		testing.expect(t, !ws.modal_ok && ws.nboxes == 0 && len(ws.specs) == 0)
		testing.expect_value(t, destroy(&ws), Error.None)
		f.fail_at = 0
		testing.expect_value(t, init(&ws, {}, specs[:], a), Error.None)
		testing.expect_value(t, destroy(&ws), Error.None)
	}
}

// A pinned or attached workspace cannot be destroyed. No owned box is freed
// while either condition holds; the workspace remains destroyable later.
@(test)
destroy_waits_for_attachment_and_pin :: proc(t: ^testing.T) {
	ws: Workspace
	specs := [?]Pane_Spec{{kind = .Code, title = "Code", width = strip.proportion(1, 2)}}
	testing.expect_value(t, init(&ws, {}, specs[:]), Error.None)
	ws.attached = true
	testing.expect_value(t, destroy(&ws), Error.Busy)
	testing.expect(t, ws.modal_ok)
	ws.attached = false
	box := ws.boxes[0]
	box.lease_debt = 1
	testing.expect_value(t, destroy(&ws), Error.Busy)
	testing.expect(t, ws.modal_ok && ws.boxes[0] == box)
	box.lease_debt = 0
	testing.expect_value(t, destroy(&ws), Error.None)
	testing.expect_value(t, destroy(&ws), Error.None)
}

// A stale destroy for another host ID must not release the current box.
@(test)
stale_destroy_keeps_registered_box :: proc(t: ^testing.T) {
	ws: Workspace
	b := Pane_Box{ws = &ws, host_id = sw.Pane_Id(3)}
	ws.boxes[0] = &b
	ws.nboxes = 1
	pane_destroy_cb(sw.Pane_Id(4), &b)
	testing.expect(t, ws.boxes[0] == &b && ws.destroys == 0 && !b.destroyed)
}

// An old numeric index is not an alias for a different stable key. Closing
// a pane also prevents a pre-attach focus from resurrecting its selection.
@(test)
focus_rejects_stale_keys_and_closed_panes :: proc(t: ^testing.T) {
	ws: Workspace
	ws.modal_ok = true
	ws.nboxes = 1
	ws.dec_keys[0] = 17
	ws.st = dec.init(ws.dec_storage[:1], ws.dec_keys[:1], 17)
	b := Pane_Box{ws = &ws}
	ws.boxes[0] = &b
	testing.expect_value(t, focus(&ws, 1, 0), Error.No_Pane)
	testing.expect_value(t, ws.st.selected, u64(17))
	_ = dec.apply(&ws.st, .close, 17, 0, 0, 0)
	testing.expect_value(t, focus(&ws, 17, 0), Error.Stale)
	testing.expect_value(t, ws.st.selected, u64(0))
}

// Title fallback skips closed rows and reports an empty workspace when the
// last row closes, even if its box has not yet retired.
@(test)
focus_title_skips_closed_rows :: proc(t: ^testing.T) {
	ws: Workspace
	ws.modal_ok = true
	ws.nboxes = 2
	ws.dec_keys[0], ws.dec_keys[1] = 17, 23
	ws.st = dec.init(ws.dec_storage[:2], ws.dec_keys[:2], 17)
	specs := [?]Pane_Spec{{title = "Code"}, {title = "Document"}}
	ws.specs = specs[:]
	a := Pane_Box{ws = &ws, spec_index = 0}
	b := Pane_Box{ws = &ws, spec_index = 1}
	ws.boxes[0], ws.boxes[1] = &a, &b
	_ = dec.apply(&ws.st, .close, 17, 0, 0, 0)
	testing.expect_value(t, focus_title(&ws, "Code", 0), Error.None)
	testing.expect_value(t, ws.st.selected, u64(23))
	_ = dec.apply(&ws.st, .close, 23, 0, 0, 0)
	testing.expect_value(t, focus_title(&ws, "missing", 0), Error.No_Pane)
}


// A discard published after the frame exits settles only the matching lease.
@(test)
discard_after_frame_exit_retires_matching_lease :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	ws.app = &app
	ws.dec_keys[0] = 17
	ws.st = dec.init(ws.dec_storage[:1], ws.dec_keys[:1], 17)
	_ = dec.apply(&ws.st, .tier, 17, 2, 0, 0)
	b := Pane_Box{ws = &ws}
	ws.boxes[0] = &b
	reserve_fixture(&ws, 0, 11)
	s := ticket_pin(&b, 0, true)
	testing.expect(t, s != nil)
	if s == nil {return}
	ws.frame.valid = false
	app.host.lc.slots[0] = {}
	app.host.slots[0].retiring = .Discard
	app.host.slots[0].inc = 12
	testing.expect_value(t, ticket_observation(&b, s), sw.Retirement.Pending)
	app.host.slots[0].inc = 11
	testing.expect_value(t, ticket_observation(&b, s), sw.Retirement.Discard)
	ticket_finish(&b, s)
	testing.expect(t, !s.active && b.lease_debt == 0 && ws.dec_storage[0].retired == 1)
	ticket_finish(&b, s)
	testing.expect_value(t, ws.dec_storage[0].retired, u64(1))
}

// Exhaust the title arena before each transfer, then sweep the backing
// allocations for the same three registrations without a capacity limit.
@(test)
registration_capacity_preserves_ownership :: proc(t: ^testing.T) {
	width := strip.proportion(1,2)
	specs := [?]Pane_Spec{
		{kind=.Document,title="Doc",width=width,doc_text="text"},
		{kind=.Rich,title="Edit",width=width,rich_text="文"},
		{kind=.Draw,title="Draw",width=width},
	}
	count := 0
	for n := -3; n <= count; n += 1 {
		limit := 11
		limits := [3]int{2,6,10}
		if n < 0 {limit = limits[n+3]}
		ws: Workspace
		app: sw.App
		f := Fault_Allocator{backing=context.allocator}
		a := mem.Allocator{procedure=fault_allocate,data=&f}
		if !testing.expect_value(t,init(&ws,{},specs[:],a),Error.None) {return}
		h := &app.host
		cfg := strip_config()
		cfg.limits.title_bytes = limit
		if !testing.expect_value(t,sw.host_init(h,{text={make=test_text,destroy=test_drop_text}},cfg,a),sw.Host_Status.Ok) {return}
		sw.host_resize(h,{width=960,height=600,scale=1,pixel_w=960,pixel_h=600,revision=1},0)
		f.calls,f.fail_at = 0,max(n,0)
		err := attach(&ws,&app,0)
		f.fail_at = 0
		accepted := h.nrecs
		testing.expect_value(t,err,Error.None if n == 0 else Error.Component)
		if n == 0 {
			count = f.calls
			testing.expect(t,count > 0 && accepted == len(specs))
		} else if n < 0 {
			testing.expect_value(t,accepted,n+3)
		} else {
			testing.expect(t,f.calls >= n && accepted < len(specs))
		}
		for b,i in ws.boxes[:ws.nboxes] {
			testing.expect(t,b != nil && b.registered == (i < accepted))
			if i < accepted {testing.expect(t,h.recs[i].user == b && h.recs[i].id == b.host_id)}
		}
		sw.host_close(h)
		testing.expect(t,sw.host_destroy(h))
		testing.expect_value(t,ws.destroys,accepted)
		for b,i in ws.boxes[:ws.nboxes] {testing.expect(t,(b == nil) == (i < accepted))}
		ws.attached,ws.app = false,nil
		testing.expect_value(t,destroy(&ws),Error.None)
	}
}

import ed "../editor"
import re "../rich_editor"

@(test)
registered_edit_failure_sweep :: proc(t: ^testing.T) {
	for kind in ([2]Kind{.Code,.Rich}) {
		count := 0
		for n := 0; n <= count; n += 1 {
			ws: Workspace
			app: sw.App
			f := Fault_Allocator{backing=context.allocator}
			a := mem.Allocator{procedure=fault_allocate,data=&f}
			defer {
				drop_pointer_fixture(t,&ws,&app)
				testing.expect_value(t,f.retired_payloads,1)
				testing.expect_value(t,f.box_frees,1)
			}
			if !pointer_fixture(t,&ws,&app,kind,a) {return}
			b := ws.boxes[0]
			ws.metrics = {width=960,height=600,scale=1,pixel_w=960,pixel_h=600,revision=1}
			if kind == .Rich && !testing.expect(t,rich_configure(b,b.placement)) {return}
			f.watch = b
			before := ed.engine_text(&b.eng) if kind == .Code else re.state(&b.panel).content.text
			testing.expect_value(t,before,"")
			testing.expect(t,b.code_ready if kind == .Code else b.panel_ready)
			text :: "編集中"
			f.calls,f.fail_at = 0,n
			handled := sw.host_key(&app.host,{code=7,text=text},2)
			f.fail_at = 0
			got := ed.engine_text(&b.eng) if kind == .Code else re.state(&b.panel).content.text
			if n == 0 {
				count = f.calls
				testing.expect(t,count > 0 && handled && !ws.failed)
				testing.expect_value(t,got,text)
			} else {
				testing.expect(t,f.calls >= n && ws.failed && ws.first_err == .Component)
				testing.expect_value(t,got,"")
			}
			testing.expect(t,!app.host.busy && b.lease_debt == 0 && ws.destroys == 0)
		}
	}
}

@(test)
registered_document_prepare_failure_sweep :: proc(t: ^testing.T) {
	count := 0
	for n := 0; n <= count; n += 1 {
		ws: Workspace
		app: sw.App
		f := Fault_Allocator{backing=context.allocator}
		a := mem.Allocator{procedure=fault_allocate,data=&f}
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Document,a) {return}
		b := ws.boxes[0]
		f.calls,f.fail_at = 0,n
		ok := document_prepare(b)
		f.fail_at = 0
		if n == 0 {
			count = f.calls
			testing.expect(t,count > 0 && ok && b.doc_surface.prepared)
		} else {
			testing.expect(t,f.calls >= n)
			testing.expect_value(t,ok,false)
			testing.expect(t,!b.doc_surface.prepared)
			testing.expect(t,document_prepare(b) && b.doc_surface.prepared)
		}
	}
}

import dh "../document_host"
import "core:thread"
import NS "core:sys/darwin/Foundation"
import win "../../vendor/gekko/window"

@(test)
selection_failure_invalidates_published_stamp :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	f := Fault_Allocator{backing=context.allocator}
	a := mem.Allocator{procedure=fault_allocate,data=&f}
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document,a) {return}
	b := ws.boxes[0]
	if !testing.expect(t,document_prepare(b)) {return}
	s := &b.doc_surface
	old := s.stamp
	if !testing.expect_value(t,dh.set_selection16(&b.doc_host,{location=1,length=3},false).err,dh.Error.None) {return}
	shaped := s.lines_compared
	f.calls,f.fail_at = 0,1
	ok := document_prepare(b)
	f.fail_at = 0
	_,valid := dh.frame(&b.doc_host,old)
	testing.expect(t,!ok && !valid && !s.prepared && !s.has_stamp && !s.warm_valid)
	testing.expect_value(t,s.lines_compared,shaped)
	if !testing.expect(t,document_prepare(b)) {return}
	_,fresh := dh.frame(&b.doc_host,s.stamp)
	testing.expect(t,fresh && s.prepared && len(s.layout.sel_bgs[0]) > 0)
}

// Each engine refusal keeps its class. Overflow needs an exhausted revision, which no spec can
// reach, so the mapping itself covers it.
@(test)
code_engine_errors_keep_their_class :: proc(t: ^testing.T) {
	testing.expect_value(t, code_error(.None), Error.None)
	testing.expect_value(t, code_error(.Invalid_Utf8), Error.Invalid)
	testing.expect_value(t, code_error(.Invalid_Config), Error.Invalid)
	testing.expect_value(t, code_error(.Out_Of_Memory), Error.Allocation)
	testing.expect_value(t, code_error(.Overflow), Error.Limit)
}

@(test)
code_startup_classifies_text_and_allocation_failures :: proc(t: ^testing.T) {
	bad := [?]Pane_Spec{{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "\xff"}}
	ws: Workspace
	testing.expect_value(t, init(&ws, {}, bad[:]), Error.Invalid)
	testing.expect(t, !ws.modal_ok && ws.nboxes == 0 && len(ws.specs) == 0)
	testing.expect_value(t, destroy(&ws), Error.None)

	for vim_on in ([?]bool{false, true}) {
		specs := [?]Pane_Spec{{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "one\ntwo\n", vim = vim_on}}
		f := Fault_Allocator{backing = context.allocator}
		a := mem.Allocator{procedure = fault_allocate, data = &f}
		testing.expect_value(t, init(&ws, {}, specs[:], a), Error.None)
		count := f.calls
		testing.expect_value(t, destroy(&ws), Error.None)
		// 1 to 4 are the spec copies and the pane box, then the engine and its line map.
		// 5 reserves the visible rows, which grow later if refused.
		testing.expect(t, count > 8)
		for n in 1 ..= count {
			if n == 5 {continue}
			f.calls, f.fail_at = 0, n
			err := init(&ws, {}, specs[:], a)
			testing.expectf(t, err == .Allocation, "vim=%v allocation %d: %v", vim_on, n, err)
			testing.expect(t, !ws.modal_ok && ws.nboxes == 0 && len(ws.specs) == 0)
			testing.expect_value(t, destroy(&ws), Error.None)
			f.fail_at = 0
			testing.expect_value(t, init(&ws, {}, specs[:], a), Error.None)
			testing.expect_value(t, destroy(&ws), Error.None)
		}
	}
}

Worker_Run :: struct {
	ws:    ^Workspace,
	track: ^mem.Tracking_Allocator,
	off:   bool,
	ok:    bool,
	out:   Report,
}

// A refused run acquired no timer, so its cleanup must not report a leak.
@(test)
run_refused_off_the_main_thread_releases_the_session :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ws, ws_err := new(Workspace)
	if !testing.expect(t, ws_err == nil && ws != nil, "setup: workspace allocation") {return}
	defer free(ws)
	specs := [?]Pane_Spec{{kind = .Code, title = "Code", width = strip.proportion(1, 2), code_text = "x"}}
	if !testing.expect_value(t, init(ws, {}, specs[:], mem.tracking_allocator(&track)), Error.None) {return}
	run := Worker_Run{ws = ws, track = &track}
	// lifetime: the worker borrows `run`, `ws` and `track` and is joined below.
	worker := thread.create_and_start_with_poly_data(&run, proc(r: ^Worker_Run) {
		context.allocator = mem.tracking_allocator(r.track)
		r.off = !bool(NS.Thread.isMainThreadStatic())
		if !r.off {return}
		r.out, r.ok = run_window(r.ws, {title = "refused", width = 640, height = 480})
	})
	if !testing.expect(t, worker != nil) {_ = destroy(ws);return}
	thread.destroy(worker)
	testing.expect(t, run.off)
	testing.expect(t, !run.ok)
	testing.expect_value(t, run.out.window_failure, win.Failure.Not_Main_Thread)
	testing.expect(t, !run.out.cleanup_failed)
	testing.expect(t, !ws.init_entered && !ws.attached && ws.app == nil && ws.schedule == (Schedule{}))
	testing.expect_value(t, destroy(ws), Error.None)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
