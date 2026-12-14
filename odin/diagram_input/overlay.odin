#+build darwin
// overlay.odin: the view.Overlay of the current input state, built in a caller-owned frame
// scope for diagram_presenter.Frame_Params.
//
// Lifetime. A Frame owns one region backed by the allocator given to frame_build. The overlay's
// slices and strings may borrow controller state, the live snapshot, the catalog and the
// region. The frame is valid until the earliest of frame_destroy, any controller call that
// changes input, any session mutation, a session or catalog swap, or controller destruction.
// Consume it synchronously (view_prepare) before any of those. A Frame must stay at one address
// between frame_build and frame_destroy. frame_build overwrites its target without releasing
// it: pass a zero Frame or one already released with frame_destroy (a rebuild over a live frame
// leaks its region).
//
// Presenter integration is structural:
//   params := presenter.Frame_Params{camera = frame.camera, overlay = &frame.overlay,
//       overlay_revision = frame.revision, ...}
package emaki_diagram_input

import dg "../diagram"
import edit "../diagram_edit"
import view "../diagram_view"
import "core:mem"

Frame :: struct {
	region:   edit.Region,
	overlay:  view.Overlay,
	revision: u64, // overlay revision: equal revisions imply equal overlay content
	camera:   dg.Diagram_Camera,
	key:      Key,
}

frame_destroy :: proc(f: ^Frame) {
	if f == nil {return}
	edit.region_free(&f.region)
	f^ = Frame{}
}

// Builds the overlay for the current input state after synchronizing with the live session,
// so stale previews are never displayed. On failure `f` is a zero value and the previously
// published frame is unaffected. A nil allocator is Invalid_Argument.
frame_build :: proc(c: ^Controller, f: ^Frame, allocator: mem.Allocator) -> Status {
	if f == nil {return .Invalid_Argument}
	f^ = Frame{}
	if allocator.procedure == nil {return .Invalid_Argument}
	live, st, _, _ := acquire(c)
	if c != nil && c.ready {finish(c)}
	if st != .Ok {return st}
	if c.exhausted {return .Revision_Exhausted}
	edit.region_init(&f.region, allocator, 8192)
	ra := edit.region_allocator(&f.region)
	if fst := fill_overlay(c, live, ra, &f.overlay); fst != .Ok {
		frame_destroy(f)
		return fst
	}
	f.revision = c.overlay_rev
	f.camera = c.camera
	f.key = current_key(c, live)
	return .Ok
}

fill_overlay :: proc(c: ^Controller, live: Live, ra: mem.Allocator, ov: ^view.Overlay) -> Status {
	geo := live.snap.geo
	if len(c.selected) > 0 {
		arr, st := make_slice(string, len(c.selected), ra)
		if st != .Ok {return st}
		copy(arr, c.selected[:])
		ov.selected_ids = arr
	}
	d := &c.drag
	#partial switch d.kind {
	case .Marquee:
		w, h := abs(d.cur.x - d.start.x), abs(d.cur.y - d.start.y)
		if !dg.is_finite(w) || !dg.is_finite(h) {return .Invalid_Input}
		ov.marquee_world = dg.rect_from_xywh(min(d.start.x, d.cur.x), min(d.start.y, d.cur.y), w, h)
	case .Insert:
		if def := dg.catalog_get(live.shapes, d.shape); def != nil {
			x, y, w, h, ok := insert_rect(d, def)
			if !ok {return .Invalid_Input}
			arr, st := make_slice(view.Preview_Element, 1, ra)
			if st != .Ok {return st}
			arr[0] = view.Preview_Element {
				element = dg.Element{shape = d.shape, x = x, y = y, w = w, h = h},
			}
			ov.preview_elements = arr
		}
	case .Move:
		n := 0
		for k in 0 ..< len(geo.elements) {
			if ids_has(d.ids[:], geo.elements[k].id) {n += 1}
		}
		if n > 0 {
			arr, st := make_slice(view.Preview_Element, n, ra)
			if st != .Ok {return st}
			i := 0
			for k in 0 ..< len(geo.elements) {
				if ids_has(d.ids[:], geo.elements[k].id) {
					el := geo.elements[k]
					el.x += d.cur.x
					el.y += d.cur.y
					if !dg.is_finite(el.x) || !dg.is_finite(el.y) {return .Invalid_Input}
					arr[i] = view.Preview_Element {
						id      = el.id,
						element = el,
					}
					i += 1
				}
			}
			ov.preview_elements = arr
		}
	case .Resize, .Rotate, .Adjust:
		if i := find_geo_element(geo, d.id); i >= 0 {
			el := geo.elements[i]
			#partial switch d.kind {
			case .Resize:
				el.x = d.rect[0]
				el.y = d.rect[1]
				el.w = d.rect[2]
				el.h = d.rect[3]
			case .Rotate:
				el.rot = d.rot
			case .Adjust:
				el.adj = d.adj
			}
			arr, st := make_slice(view.Preview_Element, 1, ra)
			if st != .Ok {return st}
			arr[0] = view.Preview_Element {
				id      = el.id,
				element = el,
			}
			ov.preview_elements = arr
		}
	case .Connect:
		ov.preview_connector = view.Preview_Connector {
			from    = d.from,
			to      = d.cur,
			routing = d.routing,
		}
		if d.target.has {
			ov.hovered_port = view.Port_Ref {
				element = d.target.el,
				port    = d.target.port,
			}
		}
	}
	if c.draft.active {
		ov.editing_label = view.Editing_Label {
			id   = c.draft.id,
			text = string(c.draft.text[:]),
		}
	}
	return .Ok
}

ids_has :: proc(ids: []string, id: string) -> bool {
	for s in ids {
		if s == id {return true}
	}
	return false
}
