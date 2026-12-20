#+build darwin
package workspace_diagram

import dec "../decision"
import "core:mem"
import cat "../../diagram_catalog"
import cmd "../../diagram_command"
import edit "../../diagram_edit"
import input "../../diagram_input"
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
	session: cmd.Session,
	ctrl: input.Controller,
	presenter: present.Presenter,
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
}
Resource :: enum {Catalog, Session, Controller, Presenter, Painter, View}

destroy :: proc(p: ^Pane) {
	if .View in p.up {view.view_destroy(&p.view)}
	if .Painter in p.up {paths.painter_destroy(&p.painter)}
	if .Presenter in p.up {present.presenter_destroy(&p.presenter)}
	if .Controller in p.up {input.controller_destroy(&p.ctrl)}
	if .Session in p.up {cmd.session_destroy(&p.session)}
	if .Catalog in p.up {cat.load_result_destroy(&p.catalog)}
	p^ = {}
}

init :: proc(p: ^Pane, batch: string, epoch: u64, allocator := context.allocator) -> (ok: bool) {
	if p == nil || p.up != {} || epoch == 0 || batch == "" {return false}
	defer if !ok {destroy(p)}
	p.allocator, p.epoch = allocator, epoch
	if !cat.load_builtin(&p.catalog, allocator) {return false}
	p.up += {.Catalog}
	doc: edit.Owned_Doc
	if !edit.doc_new(&doc, "workspace", "Diagram", allocator) {return false}
	defer edit.doc_destroy(&doc)
	if cmd.session_init(&p.session, &doc.doc, &p.catalog.catalog, allocator) != .Ok {return false}
	p.up += {.Session}
	result: cmd.Json_Result
	cmd.execute_json(&p.session, batch, &result, allocator)
	defer cmd.json_result_destroy(&result)
	if result.status != .Ok {return false}
	if input.controller_init(&p.ctrl, allocator) != .Ok {return false}
	p.up += {.Controller}
	binding := input.Binding{session = &p.session.ed, catalog = &p.catalog.catalog, session_epoch = epoch, catalog_epoch = epoch}
	if input.controller_bind(&p.ctrl, binding) != .Ok {return false}
	input.controller_set_editable(&p.ctrl, false)
	if present.presenter_init(&p.presenter, allocator) != .Ok {return false}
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
		case input.Wheel: if e.zoom {c.zoom += 1}
		case input.Key_Event:
			#partial switch e.cmd {
			case .Fit: c.fit += 1
			case .Space_Down: c.arm += 1
			case .Space_Up: c.disarm += 1
			}
		}
	}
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
	return status == .Ok, out.camera_changed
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

// The overlay is borrowed by the bundle until view_prepare returns.
assemble :: proc(p: ^Pane, fr: ^input.Frame, body, clip: gpu.Rect, target: paths.Target, bundle: ^present.Bundle) -> bool {
	if !layout(p, {body.width, body.height}) {return false}
	if input.frame_build(&p.ctrl, fr, p.allocator) != .Ok {return false}
	src := present.Source{session = &p.session.ed, catalog = &p.catalog.catalog, session_epoch = p.epoch, catalog_epoch = p.epoch}
	params := present.Frame_Params{
		camera = fr.camera, origin = {body.x, body.y}, size = {body.width, body.height},
		clip = clip, target = target, overlay = &fr.overlay, overlay_revision = fr.revision,
	}
	return present.presenter_assemble(&p.presenter, src, params, bundle) == .Ok
}

prepare :: proc(p: ^Pane, body, clip: gpu.Rect, target: paths.Target) -> bool {
	if .View not_in p.up {return false}
	fr: input.Frame
	defer input.frame_destroy(&fr)
	bundle: present.Bundle
	if !assemble(p, &fr, body, clip, target, &bundle) {return false}
	return view.view_prepare(&p.view, &bundle.prepare) == .None
}
