// execute.odin: command dispatch. `prepare` validates a command, builds every candidate (scene,
// response, camera) and publishes nothing; `commit` (session.odin) publishes. `execute` is
// prepare followed by commit; execute_json (wire.odin) inserts the production of the final wire
// bytes between the two, so a late encoding failure leaves the session untouched.
package emaki_diagram_command

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import "core:mem"

// Runs one typed command. `cmd` and everything it points at are borrowed for the call. `out` is
// overwritten (it must be zero or destroyed). `result_allocator` backs the owned result,
// `scratch_allocator` the temporary work of this call; the two may differ and either may fail
// independently. Nothing in the session changes unless out.status == .Ok.
execute :: proc(
	sess: ^Session,
	cmd: Command,
	out: ^Result,
	result_allocator: mem.Allocator,
	scratch_allocator := context.allocator,
) {
	result_begin(out, result_allocator)
	s := call_owned(sess)
	p: Pending
	prepare(&s, cmd, out, &p, scratch_allocator)
	if out.status != .Ok {
		pending_discard(&p)
		return
	}
	commit(&s, &p)
}

prepare :: proc(s: ^Call, cmd: Command, out: ^Result, p: ^Pending, scratch: mem.Allocator) {
	switch c in cmd {
	case Cmd_Apply_Ops:
		prepare_apply(s, c, out, p, scratch)
	case Cmd_Undo:
		prepare_history(s, true, out, p)
	case Cmd_Redo:
		prepare_history(s, false, out, p)
	case Cmd_Set_Camera:
		prepare_set_camera(c, out, p)
	case Cmd_Zoom_At:
		prepare_zoom_at(s, c, out, p)
	case Cmd_Fit_To_Content:
		prepare_fit(s, c, out, p)
	case Cmd_List_Shapes:
		prepare_list_shapes(s, c, out)
	case Cmd_Scene_Outline:
		prepare_outline(s, c, out, scratch)
	case Cmd_Get_Element:
		prepare_detail(s, c, out, scratch)
	case Cmd_Export_Svg:
		prepare_export_svg(s, c, out, scratch)
	case Cmd_Export_Jsonl:
		prepare_export_jsonl(s, out, scratch)
	case nil:
		result_fail(out, .Invalid_Value, nil, "command is not set")
	}
}

// ---------------------------------------------------------------------------------------
// apply_ops
// ---------------------------------------------------------------------------------------

// A nonempty batch runs once on a private edit session over a copy of the current document
// (same backing allocator, same generation and chunk size), because edit.apply_batch frees the
// redo chain on success and must not run on the live session before the scene and the reply
// exist. The live undo/redo chains are never cloned. Zero ops use the live no-op path.
prepare_apply :: proc(s: ^Call, c: Cmd_Apply_Ops, out: ^Result, p: ^Pending, scratch: mem.Allocator) {
	ed := call_ed(s)
	if len(c.ops) == 0 {
		out.response = Applied {
			can_undo = ed.undo_len > 0,
			can_redo = ed.redo_len > 0,
		}
		return
	}
	if ed.undo_len == max(int) {
		result_native(out, .Capacity)
		return
	}
	st := edit.session_init(&p.tmp, &ed.current.doc, ed.catalog, s.allocator)
	if st != .Ok {
		p.tmp = edit.Session{}
		result_native(out, map_edit_status(st))
		return
	}
	p.kind = .Apply
	p.tmp.generation = ed.generation
	p.tmp.chunk_size = ed.chunk_size

	br: edit.Batch_Result
	edit.apply_batch(&p.tmp, c.ops, &br, scratch)
	defer edit.batch_result_destroy(&br)
	if !br.ok {
		if br.failure == .Reducer {
			result_error(out, from_reducer(br.error))
		} else {
			result_native(out, map_failure(br.failure))
		}
		return
	}

	ra := edit.region_allocator(&out.region)
	created: []edit.Created
	if n := len(br.created); n > 0 {
		arr, err := make([]edit.Created, n, ra)
		if err != nil {
			result_native(out, .Out_Of_Memory)
			return
		}
		for i in 0 ..< n {
			name, ok1 := edit.cl_mstr(ra, br.created[i].ref_name)
			id, ok2 := edit.cl_str(ra, br.created[i].id)
			if !ok1 || !ok2 {
				result_native(out, .Out_Of_Memory)
				return
			}
			arr[i] = edit.Created{name, id}
		}
		created = arr
	}
	if sst := build_scene(&p.scene, p.tmp.current, cat.view(s.catalog), s.allocator); sst != .Ok {
		result_native(out, sst)
		return
	}
	p.has_scene = true
	out.response = Applied {
		created  = created,
		touched  = br.touched,
		can_undo = true,
		can_redo = false,
	}
}

// ---------------------------------------------------------------------------------------
// undo / redo
// ---------------------------------------------------------------------------------------

// Inspects the target top without unlinking it and prepares its scene with the current
// catalog. An unavailable step changes nothing and builds nothing. edit.undo / edit.redo run in
// `commit` and only transfer existing nodes after the generation check made here.
prepare_history :: proc(s: ^Call, is_undo: bool, out: ^Result, p: ^Pending) {
	ed := call_ed(s)
	target := ed.undo_top if is_undo else ed.redo_top
	if target == nil {
		out.response = History {
			changed  = false,
			can_undo = ed.undo_len > 0,
			can_redo = ed.redo_len > 0,
		}
		return
	}
	if ed.generation == max(u64) {
		result_native(out, .Generation_Exhausted)
		return
	}
	// the opposite stack grows by one entry: its depth counter must not overflow
	if (is_undo && ed.redo_len == max(int)) || (!is_undo && ed.undo_len == max(int)) {
		result_native(out, .Capacity)
		return
	}
	if sst := build_scene(&p.scene, target, cat.view(s.catalog), s.allocator); sst != .Ok {
		result_native(out, sst)
		return
	}
	p.has_scene = true
	if is_undo {
		p.kind = .Undo
		out.response = History{changed = true, can_undo = ed.undo_len > 1, can_redo = true}
	} else {
		p.kind = .Redo
		out.response = History{changed = true, can_undo = true, can_redo = ed.redo_len > 1}
	}
}

// ---------------------------------------------------------------------------------------
// camera
// ---------------------------------------------------------------------------------------

all_finite :: proc(vals: ..f64) -> bool {
	for v in vals {
		if !dg.is_finite(v) {return false}
	}
	return true
}

camera_view :: proc(c: dg.Diagram_Camera) -> Camera_View {
	return Camera_View{pan_x = f64(c.pan_x) / 100.0, pan_y = f64(c.pan_y) / 100.0, zoom = dg.camera_zoom_f64(c)}
}

@(private = "file")
camera_publish :: proc(out: ^Result, p: ^Pending, cam: dg.Diagram_Camera) {
	p.kind = .Camera
	p.camera = cam
	out.response = camera_view(cam)
}

prepare_set_camera :: proc(c: Cmd_Set_Camera, out: ^Result, p: ^Pending) {
	if !all_finite(c.pan_x, c.pan_y, c.zoom) {
		result_fail(out, .Invalid_Value, nil, "values must be finite")
		return
	}
	if c.zoom <= 0.0 {
		result_fail(out, .Invalid_Value, "zoom", "zoom must be positive")
		return
	}
	camera_publish(out, p, dg.camera_from_f64(c.pan_x, c.pan_y, c.zoom))
}

prepare_zoom_at :: proc(s: ^Call, c: Cmd_Zoom_At, out: ^Result, p: ^Pending) {
	if !all_finite(c.screen_x, c.screen_y, c.zoom) {
		result_fail(out, .Invalid_Value, nil, "values must be finite")
		return
	}
	if c.zoom <= 0.0 {
		result_fail(out, .Invalid_Value, "zoom", "zoom must be positive")
		return
	}
	pt := dg.Fp_Pt{dg.fp100(c.screen_x), dg.fp100(c.screen_y)}
	z := dg.sat_u32(dg.round_half_away(c.zoom * f64(dg.ZOOM_SCALE)))
	camera_publish(out, p, dg.camera_zoom_at(s.camera^, pt, z))
}

prepare_fit :: proc(s: ^Call, c: Cmd_Fit_To_Content, out: ^Result, p: ^Pending) {
	m := c.margin.? or_else 16.0
	if !all_finite(c.viewport_w, c.viewport_h, m) {
		result_fail(out, .Invalid_Value, nil, "values must be finite")
		return
	}
	if c.viewport_w <= 0.0 || c.viewport_h <= 0.0 || m < 0.0 {
		result_fail(out, .Invalid_Value, nil, "invalid viewport or margin")
		return
	}
	cam := dg.camera_default()
	if b, has := dg.index_content_bounds(&s.scene.index); has {
		rect := dg.Fp_Rect {
			min_x = dg.fp100(b.min_x),
			min_y = dg.fp100(b.min_y),
			max_x = dg.fp100(b.max_x),
			max_y = dg.fp100(b.max_y),
		}
		cam = dg.camera_fit_to_bounds(rect, dg.fp100(c.viewport_w), dg.fp100(c.viewport_h), dg.fp100(m))
	}
	camera_publish(out, p, cam)
}
