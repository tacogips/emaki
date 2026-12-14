// project.odin: the lossless projection of a full document onto odin/diagram's borrowed model.
//
// For every revision, geometry record i of each kind corresponds by index and ID to full record
// i of the same kind. Shared fields (adjustments, waypoints, heads, presence bits) are copied by
// value or alias the full revision's immutable bytes; the geometry arrays are allocated from the
// allocator given. A projection alone cannot reconstruct a document (labels, extras, names and
// most style fields stay in the full view).
package emaki_diagram_edit

import dg "../diagram"
import "core:mem"

to_dg_ep :: proc(ep: Endpoint) -> dg.Endpoint {
	switch v in ep {
	case Attached_Ep:
		return dg.Attached_Endpoint{el = v.el, port = v.port, pos = v.pos}
	case Free_Ep:
		return dg.Free_Endpoint{pt = v.pt}
	}
	return nil
}

@(private = "file")
to_dg_style :: proc(m: Maybe(Visual_Style)) -> Maybe(dg.Visual_Style) {
	if s, has := m.?; has {return dg.Visual_Style{stroke_width = s.stroke_width}}
	return nil
}

project_slices :: proc(
	a: mem.Allocator,
	styles: []Style_Class,
	scenes: []Scene,
	elements: []Element,
	connectors: []Connector,
) -> (
	out: dg.Diagram_Doc,
	ok: bool,
) {
	if len(styles) > 0 {
		arr, err := make([]dg.Style_Class, len(styles), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(styles) {
			arr[i] = dg.Style_Class {
				id      = styles[i].id,
				extends = styles[i].extends,
				style   = dg.Visual_Style{stroke_width = styles[i].style.stroke_width},
			}
		}
		out.styles = arr
	}
	if len(scenes) > 0 {
		arr, err := make([]dg.Scene, len(scenes), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(scenes) {
			arr[i] = dg.Scene {
				id = scenes[i].id,
			}
		}
		out.scenes = arr
	}
	if len(elements) > 0 {
		arr, err := make([]dg.Element, len(elements), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(elements) {
			e := &elements[i]
			arr[i] = dg.Element {
				id     = e.id,
				scene  = e.scene,
				shape  = e.shape,
				x      = e.x,
				y      = e.y,
				w      = e.w,
				h      = e.h,
				rot    = e.rot,
				flip_x = e.flip_x,
				flip_y = e.flip_y,
				z      = e.z,
				adj    = e.adj,
				class  = e.class,
				style  = to_dg_style(e.style),
				hidden = e.hidden,
				locked = e.locked,
			}
		}
		out.elements = arr
	}
	if len(connectors) > 0 {
		arr, err := make([]dg.Connector, len(connectors), a)
		if err != nil {return {}, false}
		for i in 0 ..< len(connectors) {
			c := &connectors[i]
			arr[i] = dg.Connector {
				id           = c.id,
				scene        = c.scene,
				from         = to_dg_ep(c.from),
				to           = to_dg_ep(c.to),
				routing      = c.routing,
				axis         = c.axis,
				bend         = c.bend,
				lane         = c.lane,
				avoid        = c.avoid,
				waypoints    = c.waypoints,
				heads        = c.heads,
				label_pos    = c.label_pos,
				label_offset = c.label_offset,
				z            = c.z,
				class        = c.class,
				style        = to_dg_style(c.style),
			}
		}
		out.connectors = arr
	}
	return out, true
}

project_doc :: proc(a: mem.Allocator, d: ^Doc) -> (dg.Diagram_Doc, bool) {
	return project_slices(a, d.styles, d.scenes, d.elements, d.connectors)
}
