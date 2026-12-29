#+build darwin
package workspace_diagram

import dec "../decision"
import dg "../../diagram"
import "core:mem"
import cat "../../diagram_catalog"
import cmd "../../diagram_command"
import edit "../../diagram_edit"
import input "../../diagram_input"
import tools "../../diagram_tools"
import watch "../../diagram_watch"
import present "../../diagram_presenter"
import view "../../diagram_view"
import gpu "../../../vendor/gekko/gpu"
import paths "../../../vendor/gekko/paths"
import text "../../../vendor/gekko/text"

Input_Counts :: struct {down, move, up, zoom, fit, arm, disarm: int}

// Keep Pane at one address. The controller and presenter borrow the same
// published document. Navigation cannot publish edits into the command index.
Pane :: struct {
	// Optional, borrowed for one synchronous input dispatch.
	counts: ^Input_Counts,
	allocator: mem.Allocator,
	catalog: cat.Load_Result,
	// lifetime: the pane owns the watcher, which borrows catalog and fs.
	watcher: ^watch.Watcher,
	fs: watch.Fs_Counters,
	// lifetime: borrowed from the live watcher or the pane's builtin catalog.
	active: ^cat.Catalog,
	catalog_epoch, idle_ns, last_poll_ns: u64,
	polled: bool,
	warning: [watch.MAX_DIAG_BYTES]u8,
	warning_len: int,
	// lifetime: borrowed by ctrl (through its binding) and by the presenter while
	// they live; destroy tears both down before the session.
	session: edit.Session,
	ctrl: input.Controller,
	presenters: [2]present.Presenter,
	slot: int,
	painter: paths.Painter,
	view: view.View,
	renderer: ^gpu.Renderer,
	tp: ^text.Painter,
	epoch: u64,
	up: bit_set[Resource],
	// Initially follow the pane dimensions. A user camera change detaches
	// the fit until an explicit Fit, even if that Fit has zero delta.
	manual_camera: bool,
	fit_size: [2]f64,
	// The catalog shape the Insert tool places.
	shape_index: int,
}
Resource :: enum {Catalog, Session, Controller, Presenter, Painter, View}

destroy :: proc(p: ^Pane) {
	if .View in p.up {view.view_destroy(&p.view)}
	if .Painter in p.up {paths.painter_destroy(&p.painter)}
	if .Presenter in p.up {present.presenter_destroy(&p.presenters[p.slot])}
	if .Controller in p.up {input.controller_destroy(&p.ctrl)}
	if .Session in p.up {edit.session_destroy(&p.session)}
	if p.watcher != nil {
		watch.watcher_destroy(p.watcher)
		free(p.watcher, p.allocator)
	}
	if .Catalog in p.up {cat.load_result_destroy(&p.catalog)}
	p^ = {}
}

init :: proc(p: ^Pane, batch: string, epoch: u64, allocator := context.allocator, libraries: []string = nil, reader: watch.Reader = {}) -> (ok: bool) {
	if p == nil || p.up != {} || epoch == 0 || batch == "" {return false}
	defer if !ok {destroy(p)}
	p.allocator, p.epoch = allocator, epoch
	if !cat.load_builtin(&p.catalog, allocator) {return false}
	p.up += {.Catalog}
	p.active, p.catalog_epoch = &p.catalog.catalog, epoch
	if !libraries_start(p, libraries, reader) {return false}
	doc: edit.Owned_Doc
	if !edit.doc_new(&doc, "workspace", "Diagram", allocator) {return false}
	defer edit.doc_destroy(&doc)
	// The batch is run on a local command session, and the pane keeps only the
	// resulting document: it is the baseline of the history, so it cannot be undone.
	seed: cmd.Session
	defer cmd.session_destroy(&seed)
	if cmd.session_init(&seed, &doc.doc, active_catalog(p), allocator) != .Ok {return false}
	result: cmd.Json_Result
	cmd.execute_json(&seed, batch, &result, allocator)
	defer cmd.json_result_destroy(&result)
	if result.status != .Ok {return false}
	if edit.session_init(&p.session, cmd.session_doc(&seed), cat.view(active_catalog(p)), allocator) != .Ok {return false}
	p.up += {.Session}
	if input.controller_init(&p.ctrl, allocator) != .Ok {return false}
	p.up += {.Controller}
	binding := input.Binding{session = &p.session, catalog = active_catalog(p), session_epoch = epoch, catalog_epoch = epoch}
	if input.controller_bind(&p.ctrl, binding) != .Ok {return false}
	input.controller_set_editable(&p.ctrl, true)
	p.shape_index = tools.default_shape(active_catalog(p))
	if present.presenter_init(&p.presenters[p.slot], allocator) != .Ok {return false}
	p.up += {.Presenter}
	return true
}

event :: proc(p: ^Pane, ev: input.Event) -> (ok, changed: bool) {
	if .Controller not_in p.up {return}
	if c := p.counts; c != nil {
		#partial switch e in ev {
		case input.Pointer_Down: c.down += 1
		case input.Pointer_Move: c.move += 1
		case input.Pointer_Up: c.up += 1
		case input.Pinch: c.zoom += 1
		case input.Wheel: if e.zoom {c.zoom += 1}
		case input.Key_Event:
			#partial switch e.cmd {
			case .Fit: c.fit += 1
			case .Space_Down: c.arm += 1
			case .Space_Up: c.disarm += 1
			}
		}
	}
	before := probe_of(p)
	out: input.Outcome
	defer input.outcome_destroy(&out)
	status := input.handle_event(&p.ctrl, ev, &out, p.allocator)
	if status == .Ok {
		if key,is_key := ev.(input.Key_Event); is_key && key.cmd == .Fit {
			p.manual_camera = false
			p.fit_size = p.ctrl.viewport
		} else if out.camera_changed {
			p.manual_camera = true
		}
	}
	return status == .Ok, probe_of(p) != before
}

layout :: proc(p: ^Pane, size: [2]f64) -> bool {
	if .Controller not_in p.up || size.x <= 0 || size.y <= 0 {return false}
	if input.controller_set_viewport(&p.ctrl, size) != .Ok {return false}
	if dec.refit_on_layout(p.manual_camera, p.fit_size != size, p.ctrl.drag.kind != .None) {
		ok, _ := event(p, input.Key_Event{cmd = .Fit})
		if !ok {return false}
	}
	return true
}

attach :: proc(p: ^Pane, renderer: ^gpu.Renderer, tp: ^text.Painter) -> bool {
	if .Presenter not_in p.up || renderer == nil || tp == nil {return false}
	if .View in p.up {return p.renderer == renderer && p.tp == tp}
	if paths.painter_init(&p.painter, renderer) != .None {return false}
	if view.view_init(&p.view, renderer, &p.painter, tp, p.allocator) != .None {
		paths.painter_destroy(&p.painter)
		return false
	}
	p.up += {.Painter, .View}
	p.renderer, p.tp = renderer, tp
	return true
}

// What a change of the pane can change on screen.
Probe :: struct {
	generation, revision: u64,
	camera: dg.Diagram_Camera,
}

probe_of :: proc(p: ^Pane) -> Probe {
	return {edit.generation(&p.session), input.controller_revision(&p.ctrl), input.controller_camera(&p.ctrl)}
}

set_tool :: proc(p: ^Pane, kind: input.Tool_Kind) -> (ok, changed: bool) {
	shape := ""
	if kind == .Insert {
		shapes := cat.view(active_catalog(p)).shapes
		if p.shape_index < 0 || p.shape_index >= len(shapes) {return false, false}
		shape = shapes[p.shape_index].id
	}
	before, tool := probe_of(p), p.ctrl.tool
	status := input.controller_set_tool(&p.ctrl, kind, shape)
	after := probe_of(p)
	return status == .Ok, after != before || p.ctrl.tool != tool
}

// Runs one key plan of diagram_tools. Saving is not a feature of the pane.
run :: proc(p: ^Pane, plan: tools.Key_Plan) -> (ok, changed: bool) {
	if .Controller not_in p.up {return}
	switch plan.kind {
	case .None, .Save:
	case .Command:
		return event(p, input.Key_Event{cmd = plan.cmd})
	case .Text:
		return event(p, input.Text_Input{text = plan.text})
	case .Tool:
		return set_tool(p, plan.tool)
	case .Cycle:
		count := len(cat.view(active_catalog(p)).shapes)
		if count == 0 {return}
		p.shape_index = tools.cycle_shape(p.shape_index, plan.delta, count)
		if p.ctrl.tool != .Insert {return true, false}
		applied, _ := set_tool(p, .Insert)
		return applied, applied
	}
	return
}

// One action of the tool band.
activate :: proc(p: ^Pane, a: tools.Action) -> (ok, changed: bool) {
	if .Controller not_in p.up {return}
	index := p.shape_index
	if a.kind == .Shape {p.shape_index = a.shape}
	ok, changed = run(p, tools.action_plan(a))
	return ok, changed || (p.shape_index != index && p.ctrl.tool == .Insert)
}

facts :: proc(p: ^Pane) -> tools.Facts {
	if .Controller not_in p.up {return {}}
	f := tools.Facts{tool = p.ctrl.tool}
	info := edit.history_info(&p.session, false)
	f.can_undo, f.can_redo = info.can_undo, info.can_redo
	shapes := cat.view(active_catalog(p)).shapes
	if p.shape_index >= 0 && p.shape_index < len(shapes) {f.shape = shapes[p.shape_index].id}
	return f
}

drafting :: proc(p: ^Pane) -> bool {
	return .Controller in p.up && p.ctrl.draft.active
}

// The overlay is borrowed by the bundle until view_prepare returns.
assemble :: proc(p: ^Pane, fr: ^input.Frame, body, clip: gpu.Rect, target: paths.Target, bundle: ^present.Bundle) -> bool {
	if !layout(p, {body.width, body.height}) {return false}
	if input.frame_build(&p.ctrl, fr, p.allocator) != .Ok {return false}
	src := present.Source{session = &p.session, catalog = active_catalog(p), session_epoch = p.epoch, catalog_epoch = p.catalog_epoch}
	params := present.Frame_Params{
		camera = fr.camera, origin = {body.x, body.y}, size = {body.width, body.height},
		clip = clip, target = target, overlay = &fr.overlay, overlay_revision = fr.revision,
	}
	return present.presenter_assemble(&p.presenters[p.slot], src, params, bundle) == .Ok
}

prepare :: proc(p: ^Pane, body, clip: gpu.Rect, target: paths.Target) -> bool {
	if .View not_in p.up {return false}
	fr: input.Frame
	defer input.frame_destroy(&fr)
	bundle: present.Bundle
	if !assemble(p, &fr, body, clip, target, &bundle) {return false}
	return view.view_prepare(&p.view, &bundle.prepare) == .None
}
