#+build darwin
#+test
package workspace_diagram

import "core:testing"
import dg "../../diagram"
import edit "../../diagram_edit"
import input "../../diagram_input"
import present "../../diagram_presenter"

BATCH :: #load("../consumer/flowchart.json", string)

@(test)
flowchart :: proc(t: ^testing.T) {
	p: Pane
	defer destroy(&p)
	if !testing.expect(t, init(&p, BATCH, 1)) {return}
	s := edit.snapshot(&p.session)
	if !testing.expect(t, len(s.geo.elements) == 6 && len(s.geo.connectors) == 6) {return}
	ids := [6]string{"start","input","valid","process","save","done"}
	labels := [6]string{"Start","Read Input","Valid?","Process","Save DB","Done"}
	shapes := [6]string{"flowchart/rounded-rect","flowchart/parallelogram","flowchart/diamond","flowchart/rect","flowchart/cylinder","flowchart/ellipse"}
	for el, i in s.doc.elements {
		testing.expect(t, el.id == ids[i] && el.shape == shapes[i])
		testing.expect(t, len(el.labels) == 1 && el.labels[0].key == "main" && el.labels[0].value == labels[i])
	}
	adj := s.geo.elements[0].adj
	testing.expect(t, len(adj) == 1 && adj[0].name == "adj" && adj[0].value == 25000)
	starts, ends := [6]int{0,1,2,2,3,4}, [6]int{1,2,3,5,4,5}
	for link, i in s.geo.connectors {
		from, a := link.from.(dg.Attached_Endpoint)
		to, b := link.to.(dg.Attached_Endpoint)
		vertical := i == 3 || i == 4
		testing.expect(t, a && b && from.el == ids[starts[i]] && to.el == ids[ends[i]])
		testing.expect(t, from.port == ("s" if vertical else "w" if i == 5 else "e"))
		testing.expect(t, to.port == ("n" if vertical else "e" if i == 5 else "w"))
		testing.expect(t, link.routing == (.Orthogonal if i == 2 || i == 4 else .Straight))
		label, _ := s.doc.connectors[i].label.?
		testing.expect(t, label == ("Yes" if i == 2 else "No" if i == 3 else ""))
	}
	fr: input.Frame
	defer input.frame_destroy(&fr)
	bundle: present.Bundle
	testing.expect(t, assemble(&p, &fr, {280,48,520,410}, {320,48,480,410}, {logical={900,540},pixels={1800,1080}}, &bundle))
	testing.expect(t, bundle.snapshot.generation == s.generation && bundle.snapshot.doc == s.doc)
}

@(test)
navigation :: proc(t: ^testing.T) {
	p: Pane
	defer destroy(&p)
	if !testing.expect(t, init(&p, BATCH, 2) && layout(&p, {520,410})) {return}
	fit := input.controller_camera(&p.ctrl)
	x, y := dg.camera_screen_to_world_f64(fit, 82, 90)
	ok, changed := event(&p, input.Wheel{pos={82,90}, delta={0,32}, zoom=true})
	zoom := input.controller_camera(&p.ctrl)
	x1, y1 := dg.camera_world_to_screen_f64(zoom, x, y)
	testing.expect(t, ok && changed && zoom.zoom != fit.zoom && abs(x1-82) < 0.05 && abs(y1-90) < 0.05)
	event(&p, input.Key_Event{cmd=.Space_Down})
	event(&p, input.Pointer_Down{pos={42,70}, button=.Left})
	token := input.controller_token(&p.ctrl)
	ok, changed = event(&p, input.Pointer_Move{pos={72,80},token=token})
	testing.expect(t, ok && changed && input.controller_camera(&p.ctrl) != zoom)
	event(&p, input.Pointer_Up{button=.Left,token=token})
	event(&p, input.Key_Event{cmd=.Space_Up})
	event(&p, input.Key_Event{cmd=.Fit})
	testing.expect(t, input.controller_camera(&p.ctrl) == fit)
}

@(test)
rollback :: proc(t: ^testing.T) {
	p: Pane
	defer destroy(&p)
	testing.expect(t, !init(&p, "{", 1) && p.up == {})
	testing.expect(t, init(&p, BATCH, 2))
}

@(test)
overview_then_normal_tracks_fit_until_navigation :: proc(t: ^testing.T) {
	p,reference: Pane
	defer destroy(&p)
	defer destroy(&reference)
	if !testing.expect(t,init(&p,BATCH,1) && init(&reference,BATCH,2)) {return}
	small,full := [2]f64{220,400},[2]f64{490,520}
	testing.expect(t,layout(&p,small) && layout(&reference,full))
	overview,normal := input.controller_camera(&p.ctrl),input.controller_camera(&reference.ctrl)
	testing.expect(t,overview.zoom < normal.zoom)
	testing.expect(t,layout(&p,full) && input.controller_camera(&p.ctrl) == normal)
	ok,changed := event(&p,input.Wheel{pos={82,90},delta={0,32},zoom=true})
	manual := input.controller_camera(&p.ctrl)
	testing.expect(t,ok && changed && manual != normal)
	testing.expect(t,layout(&p,small) && input.controller_camera(&p.ctrl) == manual)
	ok,_ = event(&p,input.Key_Event{cmd=.Fit})
	testing.expect(t,ok && input.controller_camera(&p.ctrl) == overview)
	testing.expect(t,layout(&p,full) && input.controller_camera(&p.ctrl) == normal)
}

@(test)
edits_undo_and_redo :: proc(t: ^testing.T) {
	p: Pane
	defer destroy(&p)
	if !testing.expect(t, init(&p, BATCH, 3) && layout(&p, {520, 410})) {return}
	elements :: proc(p: ^Pane) -> int {return len(edit.snapshot(&p.session).doc.elements)}
	testing.expect_value(t, elements(&p), 6)
	ok, _ := activate(&p, {.Shape, p.shape_index})
	testing.expect(t, ok)
	ok, _ = event(&p, input.Pointer_Down{button = .Left, pos = {20, 20}})
	token := input.controller_token(&p.ctrl)
	event(&p, input.Pointer_Move{pos = {90, 80}, token = token})
	event(&p, input.Pointer_Up{button = .Left, pos = [2]f64{90, 80}, token = token})
	testing.expect_value(t, elements(&p), 7)
	event(&p, input.Key_Event{cmd = .Undo})
	testing.expect_value(t, elements(&p), 6)
	event(&p, input.Key_Event{cmd = .Redo})
	testing.expect_value(t, elements(&p), 7)
}

@(test)
seed_is_not_undoable :: proc(t: ^testing.T) {
	p: Pane
	defer destroy(&p)
	if !testing.expect(t, init(&p, BATCH, 4) && layout(&p, {520, 410})) {return}
	testing.expect_value(t, edit.history_info(&p.session, false).undo_depth, 0)
	event(&p, input.Key_Event{cmd = .Undo})
	testing.expect_value(t, len(edit.snapshot(&p.session).doc.elements), 6)
}

@(test)
damage_only_on_change :: proc(t: ^testing.T) {
	p: Pane
	defer destroy(&p)
	if !testing.expect(t, init(&p, BATCH, 5) && layout(&p, {520, 410})) {return}
	// An Undo with an empty history and a move without a gesture change nothing.
	_, changed := event(&p, input.Key_Event{cmd = .Undo})
	testing.expect(t, !changed)
	_, changed = event(&p, input.Pointer_Move{pos = {30, 30}})
	testing.expect(t, !changed)
	_, changed = event(&p, input.Wheel{pos = {82, 90}, delta = {0, 32}, zoom = true})
	testing.expect(t, changed)
}
