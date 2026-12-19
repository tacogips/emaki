#+build darwin
package stream_composer

import "core:strings"
import "core:unicode/utf8"
import ed "../editor"
import re "../rich_editor"
import ms "../mac/sync"
import ime "../../vendor/gekko/ime"

Delivery :: enum u8 {Insert,Mark,Unmark,Cancel}

@(private)
Input_Session :: struct {
	code: ms.Sync,
	text: ime.Session,
	rich: re.Bridge,
}

@(private)
session_error :: proc(e: ime.Error) -> Error {
	switch e {
	case .None: return .None
	case .Busy,.Bound,.Composing: return .Busy
	case .Allocation: return .Allocation
	case .Too_Large: return .Overflow
	case .Native,.Not_Ready: return .Native
	case .Bad_Input,.Invalid_Range,.Invalid_UTF8,.Hard_Break: return .Invalid
	}
	unreachable()
}

@(private)
input_start :: proc(s: ^Owner,b: ^Bundle) -> Error {
	// Bridge queues use the same reliable allocator as the height maps.
	if s.options.mode == .Rich {
		err := re.bridge_init(&b.input.rich,&b.panel,{user=s,to_screen=to_screen,from_screen=from_screen},s.maps)
		if err != .None {return panel_error(err)}
		b.input.rich.clipboard = s.options.clipboard
		return .None
	}
	ms.init(&b.input.code,&b.code,&b.input.text,s,nil,s.a)
	return session_error(ms.start(&b.input.code,{caret=code_caret,hit=code_hit}))
}

@(private)
input_stop :: proc(s: ^Owner,b: ^Bundle) {
	if s.options.mode == .Rich {
		err := re.bridge_destroy(&b.input.rich)
		assert(err == .None)
	} else {
		err := ime.session_destroy(&b.input.text)
		assert(err == .None)
		ms.destroy(&b.input.code)
	}
}

@(private)
input_blocked :: proc(s: ^Owner) -> bool {
	i := &s.input.input
	if s.options.mode == .Rich {
		return i.rich.dead || i.rich.in_delivery || ime.has_marked_text(&i.rich.session)
	}
	return i.code.dead || i.code.in_native || ms.composing(&i.code)
}

@(private)
resync_after :: proc(s: ^Owner,r: Result) -> Result {
	if r.err != .None || !r.changed || r.submitted {return r}
	out := r
	if s.options.mode == .Rich {
		out.err = panel_error(re.bridge_sync(&s.input.input.rich))
	} else if !ms.resync(&s.input.input.code) {
		out.err = .Native
	}
	return out
}

@(private)
deliver_locked :: proc(s: ^Owner,op: Delivery,payload: string,selected,repl: ime.Range) -> Result {
	if !s.viewport.focused || s.pane != .Editor {return {}}
	if !utf8.valid_string(payload) {
		text_session(s,s.input).last = .Invalid_UTF8
		return {handled=true,err=.Invalid}
	}
	b := s.input
	if s.options.mode == .Rich {
		bridge := &b.input.rich
		e: ime.Error
		r: re.Result
		switch op {
		case .Mark: e,r = re.bridge_mark(bridge,payload,selected,repl)
		case .Insert: e,r = re.bridge_insert(bridge,payload,repl)
		case .Unmark: e,r = re.bridge_unmark(bridge)
		case .Cancel: e,r = re.bridge_cancel(bridge)
		}
		bridge.session.last = e
		err := panel_error(r.err)
		if err == .None {err = session_error(e)}
		return {handled=true,changed=r.changed || r.selection_changed || r.input_changed,
		        redraw=r.redraw,err=err}
	}
	if (op == .Mark || op == .Insert) && !ed.engine_allows_text_input(&b.code) {return {handled=true}}
	sync := &b.input.code
	// The IME session projects one line, so a hard break can never commit
	// through it. An idle commit with no explicit replacement range targets
	// the document selection, exactly like insert_locked: route it as one
	// recorded multiline edit. Explicit ranges and active composition keep
	// the session path (and its Hard_Break refusal) unchanged.
	if op == .Insert && repl == ime.MISSING && !input_blocked(s) &&
	   (strings.contains(payload,"\n") || strings.contains(payload,"\r")) {
		r := replace_code_selection(s,payload)
		if r.err == .None {b.input.text.last = .None}
		else if r.err == .Allocation {b.input.text.last = .Allocation}
		else {b.input.text.last = .Invalid_Range}
		return {handled=true,changed=r.changed,redraw=r.redraw,err=r.err}
	}
	if sync.dead {return {handled=true,err=.Native}}
	rev := ed.engine_revision(&b.code)
	sel := ed.engine_selection(&b.code)
	marked := ms.composing(sync)
	e: ime.Error
	ok: bool
	switch op {
	case .Mark: e,ok = ms.native_mark(sync,payload,selected,repl)
	case .Insert: e,ok = ms.native_insert(sync,payload,repl)
	case .Unmark: e,ok = ms.native_unmark(sync)
	case .Cancel: e,ok = ms.native_cancel(sync)
	}
	// begin_native can refuse before the IME session receives the operation.
	// Keep its observable error consistent with the returned delivery result.
	b.input.text.last = e
	err := session_error(e)
	if !ok && err == .None {err = .Native}
	changed := rev != ed.engine_revision(&b.code) || sel != ed.engine_selection(&b.code) || marked != ms.composing(sync)
	return {handled=true,changed=changed,redraw=changed,err=err}
}

@(private)
resolve_mark :: proc(s: ^Owner,cancel := false) -> Result {
	if !read_draft(s).marked && !input_blocked(s) {return {}}
	return deliver_locked(s,.Cancel if cancel else .Unmark,"",ime.MISSING,ime.MISSING)
}

deliver :: proc(c: ^Composer,op: Delivery,payload: string,selected,repl: ime.Range) -> (outcome: Result) {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer finish_input(s,outcome)
	return deliver_locked(s,op,payload,selected,repl)
}
