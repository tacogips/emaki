#+build darwin
package stream_composer

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import ed "../editor"
import re "../rich_editor"
import rich "../rich"
import rp "../rich_paint"
import eh "../element_host"
import doc "../document"
import stream "../stream"
import gpu "../../vendor/gekko/gpu"
import policy "./decisions"

Composer :: struct {state: rawptr}
Pane :: enum u8 {Editor,History}
Mode :: enum u8 {Code,Rich}
Event_Sink :: #type proc(user: rawptr, submitted: Event)
Custom_Draw :: #type proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Request, value: eh.Result) -> bool
Options :: struct {
	mode: Mode,
	code: ed.Config,
	code_wrap: bool,
	family: string,
	style: re.Style,
	initial: string,
	store: ^rich.Rich_Store,
	clipboard: re.Clipboard,
	media: rp.Media_Provider,
	registry: ^eh.Registry,
	custom: Custom_Draw,
	user: rawptr,
	sink: Event_Sink,
	release_frame: proc(user: rawptr,sequence: u32,executed: bool),
}
Draft :: struct {
	text: string,
	selection: doc.Selection,
	marked: bool,
	pane: Pane,
	focused: bool,
	scroll_y: f32,
	undo,redo,spans,blocks,elements: int,
}
Result :: struct {
	handled,changed,redraw,submitted: bool,
	id: u64,
	err: Error,
}

@(private)
Bundle :: struct {
	view: ^Code_View,
	input: Input_Session,
	code: ed.Engine,
	panel: re.Panel,
	host: eh.Host,
	report: []eh.Key,
	reported,host_open,visible: bool,
}

@(private)
Owner :: struct {
	host: Native_Input,
	surface: ^Surface,
	capture: Capture,
	a,maps: runtime.Allocator,
	options: Options,
	input: ^Bundle,
	transcript: Transcript,
	pane: Pane,
	viewport: re.Viewport,
	active,usable: bool,
	phase: enum {Idle,Mutating,Notifying},
}

@(private)
initializing: u8

@(private)
access :: proc(c: ^Composer,write := false) -> (^Owner,Error) {
	if c == nil || c.state == nil {return nil,.Closed}
	if c.state == rawptr(&initializing) {return nil,.Busy}
	s := (^Owner)(c.state)
	if s.phase == .Mutating || (write && (s.phase == .Notifying || s.host.invalidating)) {return nil,.Busy}
	if write {s.phase = .Mutating}
	return s,.None
}

@(private)
code_error :: proc(err: ed.Error) -> Error {
	switch err {
	case .None: return .None
	case .Invalid_Config,.Invalid_Utf8: return .Invalid
	case .Out_Of_Memory: return .Allocation
	case .Overflow: return .Overflow
	}
	unreachable()
}

@(private)
panel_error :: proc(err: re.Error) -> Error {
	switch err {
	case .None: return .None
	case .Invalid,.Command: return .Invalid
	case .Overflow: return .Overflow
	case .Busy: return .Busy
	case .Closed: return .Closed
	case .Allocation: return .Allocation
	case .Native: return .Native
	case .Layout,.Stale: return .Layout
	case .Clipboard: return .Clipboard
	case .GPU,.Paint: return .Paint
	}
	unreachable()
}

@(private)
drop_bundle :: proc(s: ^Owner,b: ^Bundle) {
	detach_view(s,b)
	input_stop(s,b)
	if b.report != nil {free_report(s,b.report)}
	if b.host_open {
		if b.visible { _ = set_bundle_visible(s,b,false) }
		_ = eh.release(s.options.registry,b.host)
		b.host_open,b.reported,b.visible = false,false,false
	}
	if s.options.mode == .Code {
		ed.engine_destroy(&b.code)
	} else {
		err := re.destroy(&b.panel)
		assert(err == .None)
	}
	free(b,s.a)
}

@(private)
new_bundle :: proc(s: ^Owner,text: string,store: ^rich.Rich_Store) -> (^Bundle,Error) {
	b,e := new(Bundle,s.a)
	if e != nil {return nil,.Allocation}
	err: Error
	if s.options.mode == .Code {
		err = code_error(ed.engine_init(&b.code,text,s.options.code,s.a,s.maps))
	} else {
		err = panel_error(re.init(&b.panel,text,store,s.options.style,s.a))
	}
	if err != .None {free(b,s.a);return nil,err}
	if err = input_start(s,b); err != .None {drop_bundle(s,b);return nil,err}
	if custom_configured(s) {
		he: eh.Error
		b.host,he = eh.open(s.options.registry)
		if he != .None {drop_bundle(s,b);return nil,host_error(he)}
		b.host_open = true
	}
	if err = attach_view(s,b,s.surface); err != .None {drop_bundle(s,b);return nil,err}
	if s.viewport.metrics.pixel_w > 0 {
		if err = set_viewport(s,b,s.viewport); err != .None {
			drop_bundle(s,b)
			return nil,err
		}
	}
	return b,.None
}

// The initial store, text and caller palette never survive as borrowed reset
// inputs. A custom palette for the next reset lives in the active engine.
@(private)
publish_input :: proc(s: ^Owner,b: ^Bundle) {
	s.input = b
	if s.options.mode == .Code && s.options.code.palette != nil {
		s.options.code.palette = &b.code.palette
	}
}

init :: proc(out: ^Composer,options: Options,allocator,map_allocator: runtime.Allocator) -> Error {
	if out == nil || allocator.procedure == nil || map_allocator.procedure == nil {return .Invalid}
	if out.state != nil {return .Busy}
	if !utf8.valid_string(options.initial) || !utf8.valid_string(options.family) ||
	   strings.contains(options.family,"\x00") {return .Invalid}
	o := options
	if o.mode == .Code {
		o.style = {}
		if o.code_wrap {return .Unsupported}
		if o.registry != nil || o.custom != nil {return .Unsupported}
		if o.store != nil {return .Invalid}
		if o.code == {} {o.code = ed.config_default()}
		if !finite_point(f64(o.code.font_size)) || o.code.font_size <= 0 {return .Invalid}
	} else if o.mode == .Rich {
		if (o.registry == nil) != (o.custom == nil) {return .Unsupported}
		o.code = {}
		if o.style == {} {
			o.style.font = {size=16,weight=400,line_height=20}
			o.style.wrap = true
			o.style.foreground = {0,0,0,1}
			o.style.caret = {0,0,0,1}
			o.style.composition = {0,0,0,1}
		}
	} else {return .Invalid}
	// Guard the first allocator call as well. The sentinel lives only until init returns.
	out.state = &initializing
	committed := false
	defer if !committed {out.state = nil}
	s,e := new(Owner,allocator)
	if e != nil {return .Allocation}
	defer if !committed {free(s,allocator)}
	family,err := clone_event({text=o.family},allocator)
	if err != .None {return err}
	defer if !committed {destroy_event(&family,allocator)}
	name := o.style.font.family.name
	if !utf8.valid_string(name) || strings.contains(name,"\x00") {return .Invalid}
	font,fe := clone_event({text=name},allocator)
	if fe != .None {return fe}
	defer if !committed {destroy_event(&font,allocator)}
	o.style.font.family.name = font.text
	o.family,o.initial,o.store = family.text,"",nil
	s.a,s.maps,s.options = allocator,map_allocator,o
	size := o.code.font_size if o.mode == .Code else o.style.font.size
	transcript_init(&s.transcript,o.family,f64(size),allocator,map_allocator)
	defer if !committed {transcript_destroy(&s.transcript)}
	b,be := new_bundle(s,options.initial,options.store)
	if be != .None {return be}
	publish_input(s,b)
	out.state,committed = s,true
	return .None
}

destroy :: proc(c: ^Composer) -> Error {
	if c == nil || c.state == nil {return .None}
	s,e := access(c,true)
	if e != .None {return e}
	if s.surface != nil {s.phase = .Idle;return .Busy}
	drop_bundle(s,s.input)
	transcript_destroy(&s.transcript)
	family := Event{text=s.options.family}
	destroy_event(&family,s.a)
	font := Event{text=s.options.style.font.family.name}
	destroy_event(&font,s.a)
	// The allocator may reenter while releasing the owner itself. Keep the
	// public handle guarded without leaving it pointing at freed storage.
	guard := Owner{phase=.Mutating}
	c.state = &guard
	free(s,s.a)
	c.state = nil
	return .None
}

@(private)
read_draft :: proc(s: ^Owner) -> Draft {
	d := Draft{pane=s.pane,focused=s.viewport.focused}
	if s.options.mode == .Code {
		engine := &s.input.code
		d.text,d.selection = ed.engine_text(engine),ed.engine_selection(engine)
		_,d.marked = ed.engine_composition(engine)
		h := ed.engine_history(engine)
		d.undo,d.redo = len(h.done),len(h.undone)
		d.scroll_y = ed.engine_scroll_top(engine)
	} else {
		p := re.state(&s.input.panel)
		v := p.content
		d.text,d.selection,d.marked = v.text,v.selection,v.marked.present
		d.undo,d.redo,d.scroll_y = p.history.undo,p.history.redo,p.scroll_y
		d.spans,d.blocks,d.elements = len(v.spans),len(v.blocks),len(v.elements)
	}
	return d
}

draft :: proc(c: ^Composer) -> (Draft,Error) {
	s,e := access(c)
	if e != .None {return {},e}
	return read_draft(s),.None
}

@(private)
submit_locked :: proc(s: ^Owner) -> Result {
	r := Result{handled=true}
	d := read_draft(s)
	if policy.submit_gate(d.focused && d.pane == .Editor && !input_blocked(s),d.marked,u64(len(d.text))) != .Send {return r}
	id,_,ok := policy.issue(stream.stream_next_id(&s.transcript.history.store))
	if !ok {r.err = .Overflow;return r}
	event,e := clone_event({id,d.text},s.a)
	if e != .None {r.err = e;return r}
	defer destroy_event(&event,s.a)
	next,err := new_bundle(s,"",nil)
	if err != .None {r.err = err;return r}
	serial := s.host.serial
	if s.host.window != nil {
		serial = u64(reserve_ticket())
		if serial == 0 {drop_bundle(s,next);r.err = .Overflow;return r}
	}
	if r.err = rebind(s,s.input,next); r.err != .None {drop_bundle(s,next);return r}
	u := History_Update{kind=.Submit,chunk=event.text}
	r.err = transcript_apply(&s.transcript,s.transcript.view.viewport,&u)
	if r.err != .None {
		restored := rebind(s,next,s.input)
		assert(restored == .None)
		drop_bundle(s,next)
		return r
	}
	assert(u64(u.index) == id)
	old := s.input
	cancel_capture(s)
	publish_input(s,next)
	if s.host.window != nil {
		s.host.serial = serial
		serial_slot(s.host.native.view)^ = serial
	}
	if s.surface == nil || s.surface.slot.bundle != old {drop_bundle(s,old)}
	r.submitted,r.changed,r.redraw,r.id = true,true,true,id
	if s.options.sink != nil {
		s.phase = .Notifying
		s.options.sink(s.options.user,event)
		s.phase = .Mutating
	}
	return r
}
