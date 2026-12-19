#+build darwin
package main

// Production Quint replay driver for odin/rich_layout/boundary_layout/mapping.qnt.
//
// Only `op` and `failAlloc` drive the production rich_layout workspace. Every
// observable is read directly from real workspace/cache/probe/plan state and
// compared against the ITF trace without copying expected values into state.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import NS "core:sys/darwin/Foundation"
import rl "../.."
import rc "../../../rich_commands"
import t "../../../typography"
import q "../../../../vendor/raven/quint-odin"

FIXTURE_TEXT :: "a😀b"

Boundary_Alloc :: struct {
	backing:    runtime.Allocator,
	probe:      ^u64,
	arm_target: u64,
	armed:      bool,
}

boundary_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	a := (^Boundary_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if a.armed && a.probe != nil && a.probe^ >= a.arm_target {
			a.armed = false
			return nil, .Out_Of_Memory
		}
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

Piece_Snapshot :: struct {
	display:    rl.R,
	origin:     rl.Point,
	style:      rl.Style,
	rtl:        bool,
	glyphs_ptr: rawptr,
	glyphs:     []rl.Glyph,
}

Plan_Snapshot :: struct {
	live:           bool,
	text_ptr:       rawptr,
	text_copy:      string,
	rows_ptr:       rawptr,
	rows_len:       int,
	faces_ptr:      rawptr,
	faces:          []rl.Face,
	heights_ptr:    rawptr,
	heights:        []f32,
	pos_ptr:        rawptr,
	positions:      []rl.Position,
	pieces_ptr:     rawptr,
	pieces:         []Piece_Snapshot,
	ime_stops_ptr:  rawptr,
	ime_stops:      []rl.Ime_Stop,
	ime_glyphs_ptr: rawptr,
	ime_glyphs:     []rl.Ime_Glyph,
	selection_ptr:  rawptr,
	selection:      []rl.Rect,
	marked_ptr:     rawptr,
	marked:         []rl.Rect,
	segment:        rl.R,
	display:        rl.R,
	y, height:      f32,
	baseline:       f32,
	origin_x:       f32,
	caret:          type_of(rl.Row{}.caret),
}

snapshot_take :: proc(p: ^rl.Plan) -> Plan_Snapshot {
	snap := Plan_Snapshot{live = p.live}
	if !p.live {
		return snap
	}
	v := rl.view(p)
	snap.text_ptr = raw_data(v.text)
	if len(v.text) > 0 {
		buf := make([]u8, len(v.text))
		copy(buf, v.text)
		snap.text_copy = string(buf)
	}
	snap.rows_ptr = raw_data(v.rows)
	snap.rows_len = len(v.rows)
	snap.faces_ptr = raw_data(v.faces)
	if len(v.faces) > 0 {
		snap.faces = make([]rl.Face, len(v.faces))
		for face, i in v.faces {
			name_buf := make([]u8, len(face.postscript_name))
			copy(name_buf, face.postscript_name)
			snap.faces[i] = rl.Face{postscript_name = string(name_buf), size = face.size}
		}
	}
	snap.heights_ptr = raw_data(v.heights)
	if len(v.heights) > 0 {
		snap.heights = make([]f32, len(v.heights))
		copy(snap.heights, v.heights)
	}
	if len(v.rows) > 0 {
		row := v.rows[0]
		snap.segment = row.segment
		snap.display = row.display
		snap.y = row.y
		snap.height = row.height
		snap.baseline = row.baseline
		snap.origin_x = row.origin_x
		snap.caret = row.caret
		snap.pos_ptr = raw_data(row.positions)
		if len(row.positions) > 0 {
			snap.positions = make([]rl.Position, len(row.positions))
			copy(snap.positions, row.positions)
		}
		snap.pieces_ptr = raw_data(row.pieces)
		if len(row.pieces) > 0 {
			snap.pieces = make([]Piece_Snapshot, len(row.pieces))
			for piece, i in row.pieces {
				ps := Piece_Snapshot{
					display    = piece.display,
					origin     = piece.origin,
					style      = piece.style,
					rtl        = piece.rtl,
					glyphs_ptr = raw_data(piece.glyphs),
				}
				if len(piece.glyphs) > 0 {
					ps.glyphs = make([]rl.Glyph, len(piece.glyphs))
					copy(ps.glyphs, piece.glyphs)
				}
				snap.pieces[i] = ps
			}
		}
		snap.ime_stops_ptr = raw_data(row.ime.stops)
		if len(row.ime.stops) > 0 {
			snap.ime_stops = make([]rl.Ime_Stop, len(row.ime.stops))
			copy(snap.ime_stops, row.ime.stops)
		}
		snap.ime_glyphs_ptr = raw_data(row.ime.glyphs)
		if len(row.ime.glyphs) > 0 {
			snap.ime_glyphs = make([]rl.Ime_Glyph, len(row.ime.glyphs))
			copy(snap.ime_glyphs, row.ime.glyphs)
		}
		snap.selection_ptr = raw_data(row.selection)
		if len(row.selection) > 0 {
			snap.selection = make([]rl.Rect, len(row.selection))
			copy(snap.selection, row.selection)
		}
		snap.marked_ptr = raw_data(row.marked)
		if len(row.marked) > 0 {
			snap.marked = make([]rl.Rect, len(row.marked))
			copy(snap.marked, row.marked)
		}
	}
	return snap
}

snapshot_destroy :: proc(snap: ^Plan_Snapshot) {
	if len(snap.text_copy) > 0 {
		delete(snap.text_copy)
	}
	for face in snap.faces {
		delete(face.postscript_name)
	}
	delete(snap.faces)
	delete(snap.heights)
	delete(snap.positions)
	for ps in snap.pieces {
		delete(ps.glyphs)
	}
	delete(snap.pieces)
	delete(snap.ime_stops)
	delete(snap.ime_glyphs)
	delete(snap.selection)
	delete(snap.marked)
	snap^ = {}
}

slices_equal :: proc(a, b: []$T) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

snapshot_matches :: proc(snap: ^Plan_Snapshot, p: ^rl.Plan) -> bool {
	if snap.live != p.live {
		return false
	}
	if !snap.live {
		return true
	}
	v := rl.view(p)
	if raw_data(v.text) != snap.text_ptr || v.text != snap.text_copy {
		return false
	}
	if raw_data(v.rows) != snap.rows_ptr || len(v.rows) != snap.rows_len {
		return false
	}
	if raw_data(v.faces) != snap.faces_ptr || len(v.faces) != len(snap.faces) {
		return false
	}
	for i in 0 ..< len(v.faces) {
		if v.faces[i] != snap.faces[i] {
			return false
		}
	}
	if raw_data(v.heights) != snap.heights_ptr || !slices_equal(v.heights, snap.heights) {
		return false
	}
	if len(v.rows) > 0 {
		row := v.rows[0]
		if row.segment != snap.segment || row.display != snap.display ||
		   row.y != snap.y || row.height != snap.height ||
		   row.baseline != snap.baseline || row.origin_x != snap.origin_x ||
		   row.caret != snap.caret {
			return false
		}
		if raw_data(row.positions) != snap.pos_ptr || !slices_equal(row.positions, snap.positions) {
			return false
		}
		if raw_data(row.pieces) != snap.pieces_ptr || len(row.pieces) != len(snap.pieces) {
			return false
		}
		for piece, i in row.pieces {
			ps := snap.pieces[i]
			if piece.display != ps.display || piece.origin != ps.origin ||
			   piece.style != ps.style || piece.rtl != ps.rtl ||
			   raw_data(piece.glyphs) != ps.glyphs_ptr || !slices_equal(piece.glyphs, ps.glyphs) {
				return false
			}
		}
		if raw_data(row.ime.stops) != snap.ime_stops_ptr || !slices_equal(row.ime.stops, snap.ime_stops) {
			return false
		}
		if raw_data(row.ime.glyphs) != snap.ime_glyphs_ptr || !slices_equal(row.ime.glyphs, snap.ime_glyphs) {
			return false
		}
		if raw_data(row.selection) != snap.selection_ptr || !slices_equal(row.selection, snap.selection) {
			return false
		}
		if raw_data(row.marked) != snap.marked_ptr || !slices_equal(row.marked, snap.marked) {
			return false
		}
	}
	return true
}

State :: struct {
	alloc:                Boundary_Alloc,
	w:                    rl.Workspace,
	plan:                 rl.Plan,
	editor:               rc.Rich_Commands,
	options:              rl.Options,
	ready:                bool,
	op:                   string,
	fail_alloc:           bool,
	err:                  rl.Error,
	hit:                  bool,
	calls:                int,
	lines:                int,
	released:             int,
	prior_plan_preserved: bool,
	fixture_valid:        bool,
}

Action :: struct {
	op:         string,
	fail_alloc: bool,
}

Expected :: struct {
	op:         string,
	fail_alloc: bool,
	cached:     bool,
	plan_bytes: []int,
	error:      string,
	hit:        bool,
	calls:      int,
	lines:      int,
	released:   int,
}

VARS := []string{
	"op", "failAlloc", "cached", "planBytes", "error", "hit", "calls", "lines", "released",
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	_ = a
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.fail_alloc = q.expect_bool(q.field_value(row, "failAlloc")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.fail_alloc = q.expect_bool(q.field_value(row, "failAlloc")) or_return
	r.cached = q.expect_bool(q.field_value(row, "cached")) or_return
	r.error = q.expect_string(q.field_value(row, "error")) or_return
	r.hit = q.expect_bool(q.field_value(row, "hit")) or_return
	r.calls = q.expect_int(q.field_value(row, "calls"), int) or_return
	r.lines = q.expect_int(q.field_value(row, "lines"), int) or_return
	r.released = q.expect_int(q.field_value(row, "released"), int) or_return

	items := q.expect_list(q.field_value(row, "planBytes")) or_return
	r.plan_bytes = q.alloc_slice(int, len(items), a) or_return
	for item, i in items {
		r.plan_bytes[i] = q.expect_int(item, int) or_return
	}
	return r, nil
}

error_name :: proc(e: rl.Error) -> string {
	switch e {
	case .None:
		return "None"
	case .Invalid_Utf8:
		return "Invalid_Utf8"
	case .Invalid_Data:
		return "Invalid_Data"
	case .Overflow:
		return "Overflow"
	case .Out_Of_Memory:
		return "Out_Of_Memory"
	case .Native:
		return "Native"
	}
	return "Unknown"
}

validate_fixture_plan :: proc(p: ^rl.Plan) -> bool {
	if !p.live {
		return false
	}
	v := rl.view(p)
	if v.text != FIXTURE_TEXT || len(v.rows) != 1 {
		return false
	}
	units := make([dynamic]uint, 0, len(v.rows[0].positions), context.temp_allocator)
	for pos in v.rows[0].positions {
		if !pos.secondary {
			append(&units, pos.units)
		}
	}
	slice.sort(units[:])
	want := [4]uint{0, 1, 3, 4}
	if len(units) != len(want) {
		return false
	}
	for i in 0 ..< len(want) {
		if units[i] != want[i] {
			return false
		}
	}
	return true
}

apply_init :: proc(s: ^State, action: Action) -> bool {
	if action.op != "init" || action.fail_alloc {
		return false
	}
	s^ = {}
	s.alloc = Boundary_Alloc{backing = context.allocator}
	scratch := runtime.Allocator{boundary_alloc_proc, &s.alloc}
	if rl.workspace_init_with_cache(&s.w, scratch, context.allocator, 16 << 20) != .None {
		return false
	}
	s.alloc.probe = &s.w.seg.probe.caret_boundaries
	if rc.init(&s.editor, FIXTURE_TEXT) != .None {
		rl.workspace_destroy(&s.w)
		return false
	}
	s.options = rl.Options{
		inputs = rl.Inputs{viewport = rl.IRect{0, 0, 400, 100}, wrap_width = 400, wrap = false},
		font = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
		foreground = rl.Color{0, 0, 0, 1},
	}
	s.ready = true
	s.op = "init"
	s.fail_alloc = false
	s.err = .None
	s.hit = false
	s.calls = 0
	s.lines = 0
	s.released = 0
	s.prior_plan_preserved = true
	s.fixture_valid = true
	return true
}

apply_step :: proc(s: ^State, action: Action) -> bool {
	NS.scoped_autoreleasepool()
	if !s.ready {
		return false
	}
	s.prior_plan_preserved = true
	s.fixture_valid = true
	switch action.op {
	case "invalidate":
		if action.fail_alloc {
			return false
		}
		snap := snapshot_take(&s.plan)
		defer snapshot_destroy(&snap)
		s.err = rl.workspace_cache_clear(&s.w)
		s.prior_plan_preserved = snapshot_matches(&snap, &s.plan)
		s.op = "invalidate"
		s.fail_alloc = false
		s.hit = false
		s.calls = 0
		s.lines = 0
		s.released = 0
		return true
	case "build":
		snap := snapshot_take(&s.plan)
		defer snapshot_destroy(&snap)
		before_hits := rl.workspace_cache_stats(&s.w).shape_hits
		before_calls := s.w.seg.probe.caret_boundaries
		before_lines := s.w.seg.probe.line_init
		before_released := s.w.seg.probe.boundaries_freed

		s.alloc.probe = &s.w.seg.probe.caret_boundaries
		s.alloc.arm_target = before_calls + 1
		s.alloc.armed = action.fail_alloc
		err := rl.build_commands(&s.plan, &s.w, &s.editor, s.options)
		s.alloc.armed = false

		after_hits := rl.workspace_cache_stats(&s.w).shape_hits
		s.op = "build"
		s.fail_alloc = action.fail_alloc
		s.err = err
		s.hit = after_hits > before_hits
		s.calls = int(s.w.seg.probe.caret_boundaries - before_calls)
		s.lines = int(s.w.seg.probe.line_init - before_lines)
		s.released = int(s.w.seg.probe.boundaries_freed - before_released)
		if err != .None {
			s.prior_plan_preserved = snapshot_matches(&snap, &s.plan)
		} else {
			s.fixture_valid = validate_fixture_plan(&s.plan)
		}
		return true
	}
	return false
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "failAlloc", e.fail_alloc, s.fail_alloc) && ok
	cached := rl.workspace_cache_stats(&s.w).visible > 0
	ok = q.check_field(diffs, "cached", e.cached, cached) && ok
	ok = q.check_field(diffs, "error", e.error, error_name(s.err)) && ok
	ok = q.check_field(diffs, "hit", e.hit, s.hit) && ok
	ok = q.check_field(diffs, "calls", e.calls, s.calls) && ok
	ok = q.check_field(diffs, "lines", e.lines, s.lines) && ok
	ok = q.check_field(diffs, "released", e.released, s.released) && ok
	ok = q.check_field(diffs, "prior_plan_preserved", true, s.prior_plan_preserved) && ok
	ok = q.check_field(diffs, "fixture_valid", true, s.fixture_valid) && ok

	actual_bytes := make([dynamic]int, 0, 8, context.temp_allocator)
	if s.plan.live {
		v := rl.view(&s.plan)
		if len(v.rows) > 0 {
			for pos in v.rows[0].positions {
				if !pos.secondary {
					append(&actual_bytes, int(pos.offset))
				}
			}
			slice.sort(actual_bytes[:])
		}
	}
	ok = q.check_list(diffs, "planBytes", e.plan_bytes, actual_bytes[:]) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	s.alloc.armed = false
	rl.plan_destroy(&s.plan)
	if s.ready {
		rc.destroy(&s.editor)
		rl.workspace_destroy(&s.w)
	}
	s^ = {}
}

run_replay :: proc() -> int {
	if len(os.args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", os.args[0])
		return 2
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	driver := q.Driver(State, Expected, Action){
		name            = "boundary_layout",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	passed := 0
	code := 0
	for path in os.args[1:] {
		f: q.Failure
		if q.replay_file(driver, path, &f) {
			passed += 1
			continue
		}
		q.print_failure(f, os.args[0])
		q.destroy_failure(&f)
		code = 1
		break
	}
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		for _, entry in track.allocation_map {
			fmt.eprintfln("  leak %d bytes at %v", entry.size, entry.location)
		}
		return 3
	}
	if code == 0 {
		fmt.printfln("Replayed %d traces", passed)
	}
	return code
}

main :: proc() {
	os.exit(run_replay())
}
