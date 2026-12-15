#+test
package emaki_strip

// Test helpers: a fault-injecting counting allocator and an independent
// reference model. The model restates design.md literally with u128
// arithmetic, plain linear scans and no shared code with the package, so a
// shared mistake is unlikely to survive the differential tests.

import "base:runtime"
import "core:testing"

// ---------------------------------------------------------------------------
// Fault allocator. Passes through to the test runner's tracking allocator (so
// leaks, double frees and invalid frees fail the test) and fails the
// allocation numbered fail_at (0-based among allocations since reset).

Fault :: struct {
	backing: runtime.Allocator,
	fail_at: int, // -1 never fails
	calls:   int, // allocation attempts since reset
	allocs:  int, // successful allocations since reset
	frees:   int, // frees since reset
	live:    int, // successful allocations minus frees, never reset
}

fault_make :: proc(f: ^Fault) -> runtime.Allocator {
	f^ = Fault {
		backing = context.allocator,
		fail_at = -1,
	}
	return runtime.Allocator{procedure = fault_proc, data = f}
}

fault_reset :: proc(f: ^Fault, fail_at: int) {
	f.fail_at = fail_at
	f.calls = 0
	f.allocs = 0
	f.frees = 0
}

fault_proc :: proc(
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
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		n := f.calls
		f.calls += 1
		if n == f.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			f.allocs += 1
			f.live += 1
		}
		return out, err
	case .Free:
		if old_memory != nil {
			f.live -= 1
			f.frees += 1
		}
		return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		// The package never resizes in place; make any use fail loudly.
		return nil, .Mode_Not_Implemented
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Fault total calls (allocation attempts and frees) since reset, for
// "no allocator traffic" assertions.
fault_traffic :: proc(f: ^Fault) -> int {
	return f.calls + f.frees
}

// ---------------------------------------------------------------------------
// Observation through the public queries only.

V_Col :: struct {
	ids:    [dynamic]u64,
	active: u64,
	width:  Width_Spec,
	max:    bool,
}

View :: struct {
	snap: Snapshot,
	cols: [dynamic]V_Col,
}

view_of :: proc(s: ^Strip) -> (v: View, ok: bool) {
	v.snap = snapshot(s) or_return
	v.cols = make([dynamic]V_Col, context.temp_allocator)
	for i in 0 ..< v.snap.columns {
		info, cok := column_at(s, i)
		if !cok {
			return v, false
		}
		c := V_Col {
			ids    = make([dynamic]u64, context.temp_allocator),
			active = info.active,
			width  = info.width,
			max    = info.maximized,
		}
		for j in 0 ..< info.panes {
			id, pok := pane_at(s, i, j)
			if !pok {
				return v, false
			}
			append(&c.ids, id)
		}
		append(&v.cols, c)
	}
	return v, true
}

// Structural invariants read through the queries.
check_invariants :: proc(t: ^testing.T, s: ^Strip, loc := #caller_location) {
	v, ok := view_of(s)
	testing.expect(t, ok, "view", loc = loc)
	if !ok {
		return
	}
	n := len(v.cols)
	testing.expect(t, v.snap.min_width > 0, "min_width", loc = loc)
	if n == 0 {
		testing.expect_value(t, v.snap.focus_column, 0, loc)
		testing.expect(t, !v.snap.has_focus_pane, "empty focus", loc = loc)
		testing.expect_value(t, v.snap.camera_x, 0, loc)
	} else {
		testing.expect(t, v.snap.focus_column < u64(n), "focus bound", loc = loc)
		testing.expect(t, v.snap.has_focus_pane, "focus pane", loc = loc)
		fc := v.cols[v.snap.focus_column]
		testing.expect_value(t, v.snap.focus_pane, fc.ids[fc.active], loc)
	}
	switch v.snap.mode.kind {
	case .Normal:
		testing.expect_value(t, v.snap.mode.zoom_pct, 0, loc)
	case .Overview:
		testing.expect(t, v.snap.mode.zoom_pct >= 20 && v.snap.mode.zoom_pct <= 100, "zoom", loc = loc)
	}
	for c, i in v.cols {
		testing.expect(t, len(c.ids) > 0, "empty stack", loc = loc)
		testing.expect(t, c.active < u64(len(c.ids)), "active bound", loc = loc)
		testing.expect(t, uint(c.width.kind) <= 1, "spec kind", loc = loc)
		for id, j in c.ids {
			loc_found, found := find_pane(s, id)
			testing.expect(t, found, "find", loc = loc)
			testing.expect_value(t, loc_found, Pane_Location{u64(i), u64(j)}, loc) // also proves uniqueness
		}
	}
	// Past-the-end queries report absence.
	_, past := column_at(s, u64(n))
	testing.expect(t, !past, "column past end", loc = loc)
	_, past2 := pane_at(s, u64(n), 0)
	testing.expect(t, !past2, "pane past end", loc = loc)
}

// ---------------------------------------------------------------------------
// Reference model

M_MAX :: u128(max(u64))

m_sat :: proc(x: u128) -> u128 {
	return min(x, M_MAX)
}

M_Col :: struct {
	ids:  [dynamic]u64,
	act:  int,
	spec: Width_Spec,
	mx:   bool,
}

Model :: struct {
	cols:   [dynamic]M_Col,
	focus:  int,
	cam:    u64,
	center: Center_Mode,
	mode:   Strip_Mode,
	minw:   u64,
	gap:    u64,
}

model_make :: proc(minw, gap: u64, center: Center_Mode) -> Model {
	return Model{minw = minw, gap = gap, center = center}
}

model_destroy :: proc(m: ^Model) {
	for &c in m.cols {
		delete(c.ids)
	}
	delete(m.cols)
	m^ = {}
}

model_clone :: proc(m: ^Model) -> Model {
	out := m^
	out.cols = make([dynamic]M_Col, 0, len(m.cols))
	for c in m.cols {
		nc := c
		nc.ids = make([dynamic]u64, 0, len(c.ids))
		append(&nc.ids, ..c.ids[:])
		append(&out.cols, nc)
	}
	return out
}

m_cols_equal :: proc(a, b: []M_Col) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i].act != b[i].act || a[i].mx != b[i].mx || !spec_equal(a[i].spec, b[i].spec) {
			return false
		}
		if len(a[i].ids) != len(b[i].ids) {
			return false
		}
		for j in 0 ..< len(a[i].ids) {
			if a[i].ids[j] != b[i].ids[j] {
				return false
			}
		}
	}
	return true
}

m_focus_pane :: proc(m: ^Model) -> (u64, bool) {
	if len(m.cols) == 0 {
		return 0, false
	}
	c := m.cols[m.focus]
	return c.ids[c.act], true
}

m_resolve :: proc(spec: Width_Spec, v: u64, minw: u64) -> u128 {
	w: u128
	if spec.kind == .Fixed {
		w = u128(spec.fixed)
	} else if spec.den == 0 {
		w = u128(v)
	} else {
		w = m_sat(u128(v) * u128(spec.num) / u128(spec.den))
	}
	return max(w, u128(minw))
}

m_width :: proc(m: ^Model, i: int, v: u64) -> u128 {
	c := m.cols[i]
	if c.mx {
		return max(u128(v), u128(m.minw))
	}
	return m_resolve(c.spec, v, m.minw)
}

m_left :: proc(m: ^Model, i: int, v: u64) -> u128 {
	l: u128
	for j in 0 ..< min(i, len(m.cols)) {
		r := m_sat(l + m_width(m, j, v))
		l = m_sat(r + u128(m.gap))
	}
	return l
}

m_right :: proc(m: ^Model, i: int, v: u64) -> u128 {
	l := m_left(m, i, v)
	if i < len(m.cols) {
		return m_sat(l + m_width(m, i, v))
	}
	return l
}

m_total :: proc(m: ^Model, v: u64) -> u128 {
	return m_left(m, len(m.cols), v)
}

m_dsub :: proc(a, b: u128) -> u128 {
	return a - b if a > b else 0
}

m_target :: proc(mode: Center_Mode, l, r: u128, v: u64, x: u128) -> u128 {
	w := m_dsub(r, l)
	V := u128(v)
	if w >= V {
		return l
	}
	centered := m_dsub(l, (V - w) / 2)
	overflow := l < x || r > m_sat(x + V)
	switch mode {
	case .Always:
		return centered
	case .On_Overflow:
		return centered if overflow else x
	case .Never:
		if l < x {
			return l
		}
		if r > m_sat(x + V) {
			return m_dsub(r, V)
		}
		return x
	}
	return x
}

m_locate :: proc(m: ^Model, id: u64) -> (ci, j: int, found: bool) {
	for c, i in m.cols {
		for p, k in c.ids {
			if p == id {
				return i, k, true
			}
		}
	}
	return 0, 0, false
}

m_count :: proc(m: ^Model, id: u64) -> int {
	n := 0
	for c in m.cols {
		for p in c.ids {
			if p == id {
				n += 1
			}
		}
	}
	return n
}

m_insert :: proc(m: ^Model, id: u64, spec: Width_Spec) {
	pos := 0 if len(m.cols) == 0 else m.focus + 1
	c := M_Col {
		ids  = make([dynamic]u64),
		spec = spec_canonical(spec),
	}
	append(&c.ids, id)
	inject_at(&m.cols, pos, c)
	m.focus = pos
}

m_shift :: proc(i: int, d: i64, n: int) -> int {
	x := i128(i) + i128(d)
	return int(clamp(x, 0, i128(n - 1)))
}

// m_remove_at removes pane j of column ci with the successor-then-predecessor
// rule for both the stack's active index and the focus.
m_remove_at :: proc(m: ^Model, ci, j: int) {
	c := &m.cols[ci]
	if len(c.ids) == 1 {
		delete(c.ids)
		ordered_remove(&m.cols, ci)
		if len(m.cols) == 0 {
			m.focus = 0
		} else {
			f := m.focus - (1 if ci < m.focus else 0)
			m.focus = min(f, len(m.cols) - 1)
		}
		return
	}
	a := c.act - (1 if j < c.act else 0)
	ordered_remove(&c.ids, j)
	c.act = min(a, len(c.ids) - 1)
}

// model_apply restates the design table. Events come from comparing the
// before and after values.
model_apply :: proc(m: ^Model, c: Command, v: u64) -> (status: Status, events: [dynamic]Event) {
	events = make([dynamic]Event, context.temp_allocator)
	before := model_clone(m)
	defer model_destroy(&before)
	bfocus := before.focus
	bpane, bhas := m_focus_pane(&before)
	n := len(m.cols)
	removed := false

	switch c.kind {
	case .Insert_Column_After:
		if _, _, dup := m_locate(m, c.pane); dup {
			return .Duplicate_Pane, events
		}
		m_insert(m, c.pane, c.width)
	case .Close_Pane:
		if ci, j, found := m_locate(m, c.pane); found {
			m_remove_at(m, ci, j)
			removed = true
		}
	case .Focus_Step:
		if n > 0 {
			m.focus = m_shift(m.focus, c.step, n)
		}
	case .Focus_Column:
		if n > 0 {
			m.focus = int(min(u128(c.index), u128(n - 1)))
		}
	case .Focus_Pane_Step:
		if n > 0 {
			col := &m.cols[m.focus]
			col.act = m_shift(col.act, c.step, len(col.ids))
		}
	case .Swap_Columns:
		if n > 0 {
			o := m.focus + 1 if c.right else m.focus - 1
			if o >= 0 && o < n {
				m.cols[m.focus], m.cols[o] = m.cols[o], m.cols[m.focus]
				m.focus = o
			}
		}
	case .Cycle_Width_Preset:
		if n > 0 {
			col := &m.cols[m.focus]
			sp := col.spec
			next := proportion(1, 3)
			if sp.kind == .Proportion && sp.den != 0 {
				a, b := u128(sp.num), u128(sp.den)
				if a * 3 == b {
					next = proportion(1, 2)
				} else if a * 2 == b {
					next = proportion(2, 3)
				} else if a * 3 == b * 2 {
					next = proportion(1, 1)
				}
			}
			col.spec = next
			col.mx = false
		}
	case .Toggle_Maximize:
		if n > 0 {
			m.cols[m.focus].mx = !m.cols[m.focus].mx
		}
	case .Consume_Right_Into_Focused:
		if n > 0 && m.focus + 1 < n {
			donor := &m.cols[m.focus + 1]
			head := donor.ids[0]
			append(&m.cols[m.focus].ids, head)
			m.cols[m.focus].act = len(m.cols[m.focus].ids) - 1
			m_remove_at(m, m.focus + 1, 0)
		}
	case .Expel_Active_From_Focused:
		if n > 0 && len(m.cols[m.focus].ids) >= 2 {
			src := &m.cols[m.focus]
			p := src.ids[src.act]
			spec := src.spec
			a := src.act
			ordered_remove(&src.ids, a)
			src.act = min(a, len(src.ids) - 1)
			m_insert(m, p, spec)
		}
	case .Set_Center_Mode:
		m.center = c.center
	case .Toggle_Overview:
		if m.mode.kind == .Normal {
			m.mode = Strip_Mode{.Overview, clamp(c.zoom, 20, 100)}
		} else {
			m.mode = Strip_Mode{}
		}
	case .Set_Camera_X:
		limit := m_dsub(m_total(m, v), u128(v))
		m.cam = u64(min(u128(c.camera), limit))
	case .Open_Adjacent:
		if ci, j, found := m_locate(m, c.pane); found {
			m.focus = ci
			m.cols[ci].act = j
		} else {
			m_insert(m, c.pane, c.width)
		}
	}

	if len(m.cols) == 0 {
		m.cam = 0
	} else if c.kind != .Toggle_Overview && c.kind != .Set_Camera_X {
		l := m_left(m, m.focus, v)
		r := m_right(m, m.focus, v)
		m.cam = u64(m_target(m.center, l, r, v, u128(m.cam)))
	}

	if !m_cols_equal(before.cols[:], m.cols[:]) {
		append(&events, Event{kind = .Layout_Changed})
	}
	pane, has := m_focus_pane(m)
	if bfocus != m.focus || bpane != pane || bhas != has {
		append(&events, Event{kind = .Focus_Changed, column = u64(m.focus), has_pane = has, pane = pane})
	}
	if before.cam != m.cam {
		append(&events, Event{kind = .Camera_Target, camera_x = m.cam})
	}
	if before.mode != m.mode {
		append(&events, Event{kind = .Mode_Changed, mode = m.mode})
	}
	if removed {
		append(&events, Event{kind = .Pane_Removed, pane = c.pane})
	}
	return .Ok, events
}

// Compares the production strip with the model through the public queries.
expect_matches :: proc(t: ^testing.T, s: ^Strip, m: ^Model, v: u64, label: string, loc := #caller_location) -> bool {
	view, ok := view_of(s)
	testing.expect(t, ok, label, loc = loc)
	if !ok {
		return false
	}
	good := true
	eq :: proc(t: ^testing.T, good: ^bool, got, want: $T, what, label: string, loc: runtime.Source_Code_Location) {
		if got != want {
			good^ = false
			testing.expectf(t, false, "%s: %s got %v want %v", label, what, got, want, loc = loc)
		}
	}
	eq(t, &good, view.snap.columns, u64(len(m.cols)), "columns", label, loc)
	eq(t, &good, view.snap.focus_column, u64(m.focus), "focus", label, loc)
	eq(t, &good, view.snap.camera_x, m.cam, "camera", label, loc)
	eq(t, &good, view.snap.center, m.center, "center", label, loc)
	eq(t, &good, view.snap.mode, m.mode, "mode", label, loc)
	eq(t, &good, view.snap.min_width, m.minw, "minw", label, loc)
	eq(t, &good, view.snap.gap, m.gap, "gap", label, loc)
	mp, mh := m_focus_pane(m)
	eq(t, &good, view.snap.has_focus_pane, mh, "has focus pane", label, loc)
	eq(t, &good, view.snap.focus_pane, mp, "focus pane", label, loc)
	if len(view.cols) == len(m.cols) {
		for c, i in view.cols {
			mc := m.cols[i]
			eq(t, &good, len(c.ids), len(mc.ids), "stack size", label, loc)
			eq(t, &good, c.active, u64(mc.act), "active", label, loc)
			eq(t, &good, c.max, mc.mx, "maximized", label, loc)
			eq(t, &good, spec_equal(c.width, mc.spec), true, "spec", label, loc)
			if len(c.ids) == len(mc.ids) {
				for id, j in c.ids {
					eq(t, &good, id, mc.ids[j], "id", label, loc)
				}
			}
		}
	}
	// Geometry and traversal against model scans.
	eq(t, &good, u128(strip_width(s, v)), m_total(m, v), "strip_width", label, loc)
	for i in 0 ..< len(m.cols) + 1 {
		eq(t, &good, u128(col_left(s, u64(i), v)), m_left(m, i, v), "col_left", label, loc)
		eq(t, &good, u128(col_right(s, u64(i), v)), m_right(m, i, v), "col_right", label, loc)
	}
	cur := scan_columns(s, v)
	k := 0
	for span in cursor_next(&cur) {
		if k >= len(m.cols) {
			break
		}
		eq(t, &good, span.index, u64(k), "scan index", label, loc)
		eq(t, &good, u128(span.left), m_left(m, k, v), "scan left", label, loc)
		eq(t, &good, u128(span.right), m_right(m, k, v), "scan right", label, loc)
		eq(t, &good, u128(span.width), m_width(m, k, v), "scan width", label, loc)
		k += 1
	}
	eq(t, &good, k, len(m.cols), "scan count", label, loc)
	eq(t, &good, cur.resolved, len(m.cols), "scan resolutions", label, loc)
	// Visible membership for the camera interval and a fixed set of others.
	spans := [4][2]u64{{m.cam, runtime_sat_add(m.cam, v)}, {0, v}, {v / 2, runtime_sat_add(v / 2, v)}, {m.cam, max(u64)}}
	for iv in spans {
		got := make([dynamic]u64, context.temp_allocator)
		vc, vok := visible_columns(s, v, iv[0], iv[1])
		eq(t, &good, vok, iv[0] < iv[1], "interval accepted", label, loc)
		for sp in cursor_next(&vc) {
			append(&got, sp.index)
		}
		want := make([dynamic]u64, context.temp_allocator)
		if iv[0] < iv[1] {
			for i in 0 ..< len(m.cols) {
				l, r := m_left(m, i, v), m_right(m, i, v)
				if l < r && l < u128(iv[1]) && u128(iv[0]) < r {
					append(&want, u64(i))
				}
			}
		}
		eq(t, &good, len(got), len(want), "visible count", label, loc)
		if len(got) == len(want) {
			for i in 0 ..< len(got) {
				eq(t, &good, got[i], want[i], "visible index", label, loc)
			}
		}
		testing.expect(t, vc.resolved <= len(m.cols), "visible resolutions", loc = loc)
	}
	return good
}

runtime_sat_add :: proc(a, b: u64) -> u64 {
	return u64(min(u128(a) + u128(b), M_MAX))
}

expect_events :: proc(t: ^testing.T, r: Result, want: []Event, label: string, loc := #caller_location) {
	testing.expectf(t, r.count == len(want), "%s: event count %d want %d (%v)", label, r.count, len(want), r.events, loc = loc)
	if r.count == len(want) {
		for i in 0 ..< r.count {
			testing.expectf(t, r.events[i] == want[i], "%s: event %d got %v want %v", label, i, r.events[i], want[i], loc = loc)
		}
	}
}

// Event shorthands.
ev_layout :: proc() -> Event {
	return Event{kind = .Layout_Changed}
}
ev_focus :: proc(col: u64, has: bool, pane: u64) -> Event {
	return Event{kind = .Focus_Changed, column = col, has_pane = has, pane = pane}
}
ev_camera :: proc(x: u64) -> Event {
	return Event{kind = .Camera_Target, camera_x = x}
}
ev_mode :: proc(m: Strip_Mode) -> Event {
	return Event{kind = .Mode_Changed, mode = m}
}
ev_removed :: proc(p: u64) -> Event {
	return Event{kind = .Pane_Removed, pane = p}
}

new_strip :: proc(s: ^Strip, f: ^Fault, minw: u64 = 1, gap: u64 = 0, center: Center_Mode = .Never) {
	st := init(s, Config{min_width = minw, gap = gap, center = center}, fault_make(f))
	assert(st == .Ok)
}

must :: proc(t: ^testing.T, s: ^Strip, c: Command, v: u64, loc := #caller_location) -> Result {
	r := apply(s, c, v)
	testing.expect_value(t, r.status, Status.Ok, loc)
	return r
}
