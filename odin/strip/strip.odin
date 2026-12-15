// Package emaki_strip is the headless carousel strip: ordered columns of
// stacked pane IDs, one focused column with one active pane, integer
// horizontal geometry and a reducer for the 14 strip commands with ordered,
// allocation-free events.
//
// Semantics follow crates/emaki-core/src/strip.rs with the deliberate
// corrections documented in design.md and implementation.md. No IO, window,
// gesture or GUI dependency.
//
// Ownership. The caller owns one Strip slot. strip.init acquires nothing; the
// first insertion allocates through the allocator given to init, which must
// support free and outlive the strip. A live slot has a single serialized
// owner: never copy it (a copy is detected and rejected as Invalid_State),
// never init over a live slot, and call release exactly when done. release is
// safe on a zero slot, after a failed init and when repeated.
//
// Every non-Ok apply status leaves the strip, every backing address and every
// cursor untouched and reports zero events. Results, snapshots and spans are
// plain values and never borrow strip storage. Column_Cursor values are
// borrowed: any successful apply or release expires them.
package emaki_strip

import "base:runtime"
import "core:mem"

#assert(size_of(int) == 8, "strip assumes 64-bit int")

Pane_Id :: u64

// ---------------------------------------------------------------------------
// Values

Width_Kind :: enum u8 {
	Proportion,
	Fixed,
}

// Width_Spec is a tagged width: Fixed uses `fixed`, Proportion uses num/den.
// Build it with fixed_width or proportion; unused fields are ignored.
Width_Spec :: struct {
	kind:  Width_Kind,
	num:   u32,
	den:   u32,
	fixed: u64,
}

fixed_width :: proc "contextless" (px: u64) -> Width_Spec {
	return Width_Spec{kind = .Fixed, fixed = px}
}

proportion :: proc "contextless" (num, den: u32) -> Width_Spec {
	return Width_Spec{kind = .Proportion, num = num, den = den}
}

spec_equal :: proc "contextless" (a, b: Width_Spec) -> bool {
	if a.kind != b.kind {
		return false
	}
	switch a.kind {
	case .Fixed:
		return a.fixed == b.fixed
	case .Proportion:
		return a.num == b.num && a.den == b.den
	}
	return false
}

@(private)
spec_valid :: proc "contextless" (a: Width_Spec) -> bool {
	return u8(a.kind) <= u8(Width_Kind.Fixed)
}

@(private)
spec_canonical :: proc "contextless" (a: Width_Spec) -> Width_Spec {
	if a.kind == .Fixed {
		return fixed_width(a.fixed)
	}
	return proportion(a.num, a.den)
}

Center_Mode :: enum u8 {
	Never,
	Always,
	On_Overflow,
}

Mode_Kind :: enum u8 {
	Normal,
	Overview,
}

// Strip_Mode: zoom_pct is zero in Normal and within [20, 100] in Overview.
Strip_Mode :: struct {
	kind:     Mode_Kind,
	zoom_pct: u32,
}

Status :: enum u8 {
	Ok, // includes successful no-ops
	Invalid_State, // zero, released or copied handle; init over a live slot
	Invalid_Input, // bad tag, width kind, center mode, configuration or interval
	Duplicate_Pane, // InsertColumnAfter with an ID already in the strip
	Capacity_Overflow, // a length or byte size would exceed native limits
	Out_Of_Memory, // the allocator failed
}

Config :: struct {
	min_width: u64, // must be positive
	gap:       u64,
	center:    Center_Mode,
}

// ---------------------------------------------------------------------------
// Commands and events

Command_Kind :: enum u8 {
	Insert_Column_After,
	Close_Pane,
	Focus_Step,
	Focus_Column,
	Focus_Pane_Step,
	Swap_Columns,
	Cycle_Width_Preset,
	Toggle_Maximize,
	Consume_Right_Into_Focused,
	Expel_Active_From_Focused,
	Set_Center_Mode,
	Toggle_Overview,
	Set_Camera_X,
	Open_Adjacent,
}

// Command is a tagged value; only the fields named by the constructors
// matter for each kind. Build commands with the cmd_* procedures.
Command :: struct {
	kind:   Command_Kind,
	pane:   Pane_Id, // Insert_Column_After, Close_Pane, Open_Adjacent
	width:  Width_Spec, // Insert_Column_After, Open_Adjacent
	step:   i64, // Focus_Step, Focus_Pane_Step
	index:  u64, // Focus_Column (absolute, clamped to the last column)
	camera: u64, // Set_Camera_X
	zoom:   u32, // Toggle_Overview (clamped to [20, 100] on entry)
	center: Center_Mode, // Set_Center_Mode
	right:  bool, // Swap_Columns
}

cmd_insert_column_after :: proc "contextless" (pane: Pane_Id, width: Width_Spec) -> Command {
	return {kind = .Insert_Column_After, pane = pane, width = width}
}
cmd_close_pane :: proc "contextless" (pane: Pane_Id) -> Command {
	return {kind = .Close_Pane, pane = pane}
}
cmd_focus_step :: proc "contextless" (step: i64) -> Command {
	return {kind = .Focus_Step, step = step}
}
cmd_focus_column :: proc "contextless" (index: u64) -> Command {
	return {kind = .Focus_Column, index = index}
}
cmd_focus_pane_step :: proc "contextless" (step: i64) -> Command {
	return {kind = .Focus_Pane_Step, step = step}
}
cmd_swap_columns :: proc "contextless" (right: bool) -> Command {
	return {kind = .Swap_Columns, right = right}
}
cmd_cycle_width_preset :: proc "contextless" () -> Command {
	return {kind = .Cycle_Width_Preset}
}
cmd_toggle_maximize :: proc "contextless" () -> Command {
	return {kind = .Toggle_Maximize}
}
cmd_consume_right_into_focused :: proc "contextless" () -> Command {
	return {kind = .Consume_Right_Into_Focused}
}
cmd_expel_active_from_focused :: proc "contextless" () -> Command {
	return {kind = .Expel_Active_From_Focused}
}
cmd_set_center_mode :: proc "contextless" (mode: Center_Mode) -> Command {
	return {kind = .Set_Center_Mode, center = mode}
}
cmd_toggle_overview :: proc "contextless" (zoom: u32) -> Command {
	return {kind = .Toggle_Overview, zoom = zoom}
}
cmd_set_camera_x :: proc "contextless" (camera: u64) -> Command {
	return {kind = .Set_Camera_X, camera = camera}
}
cmd_open_adjacent :: proc "contextless" (pane: Pane_Id, width: Width_Spec) -> Command {
	return {kind = .Open_Adjacent, pane = pane, width = width}
}

// Event kinds appear in a result in exactly this order, each at most once.
Event_Kind :: enum u8 {
	Layout_Changed,
	Focus_Changed,
	Camera_Target,
	Mode_Changed,
	Pane_Removed,
}

// Event payload by kind: Focus_Changed uses column/has_pane/pane,
// Camera_Target camera_x, Mode_Changed mode, Pane_Removed pane. Unused fields
// are zero.
Event :: struct {
	kind:     Event_Kind,
	column:   u64,
	has_pane: bool,
	pane:     Pane_Id,
	camera_x: u64,
	mode:     Strip_Mode,
}

MAX_EVENTS :: 5

// Result holds the status and an inline event array; only events[:count] are
// meaningful. It borrows nothing.
Result :: struct {
	status: Status,
	count:  int,
	events: [MAX_EVENTS]Event,
}

result_events :: proc "contextless" (r: ^Result) -> []Event {
	return r.events[:r.count]
}

// ---------------------------------------------------------------------------
// Representation (private by convention; use the queries below)

@(private)
Stack :: struct {
	ids:       []u64, // len(ids) is the capacity
	count:     int,
	active:    int,
	width:     Width_Spec,
	maximized: bool,
}

Strip :: struct {
	cols:          []Stack, // len(cols) is the capacity
	ncols:         int,
	allocator:     runtime.Allocator,
	owner:         ^Strip, // self when live; detects copies and zero slots
	epoch:         u64, // bumped by each successful apply and by release
	min_width:     u64,
	gap:           u64,
	center:        Center_Mode,
	mode:          Strip_Mode,
	camera:        u64,
	focus:         int,
	// Resource limits; init sets the native maxima. Tests lower them to reach
	// capacity overflow without huge allocations.
	limit_columns: int,
	limit_stack:   int,
}

@(private)
valid :: #force_inline proc "contextless" (s: ^Strip) -> bool {
	return s != nil && s.owner == s
}

// ---------------------------------------------------------------------------
// Lifetime

// init makes an empty Normal strip with camera and focus zero. It allocates
// nothing and rejects, without acquiring ownership, a non-zero live slot, a
// zero minimum width, an unknown center mode, or an allocator that is absent
// or reports it cannot free.
init :: proc(s: ^Strip, config: Config, allocator := context.allocator) -> Status {
	if s == nil || s.owner != nil {
		return .Invalid_State
	}
	if config.min_width == 0 || u8(config.center) > u8(Center_Mode.On_Overflow) || allocator.procedure == nil {
		return .Invalid_Input
	}
	features := mem.query_features(allocator)
	if features != {} && .Free not_in features {
		return .Invalid_Input
	}
	epoch := s.epoch + 1
	s^ = Strip {
		allocator     = allocator,
		owner         = s,
		epoch         = epoch,
		min_width     = config.min_width,
		gap           = config.gap,
		center        = config.center,
		limit_columns = max(int) / size_of(Stack),
		limit_stack   = max(int) / size_of(u64),
	}
	return .Ok
}

// release frees every owned buffer with the original allocator and clears the
// slot. Safe on nil, zero, failed-init and already released slots. Releasing
// a shallow copy only clears the copy.
release :: proc(s: ^Strip) {
	if s == nil {
		return
	}
	epoch := s.epoch + 1
	if s.owner == s {
		for i in 0 ..< s.ncols {
			if len(s.cols[i].ids) > 0 {
				delete(s.cols[i].ids, s.allocator)
			}
		}
		if len(s.cols) > 0 {
			delete(s.cols, s.allocator)
		}
	}
	s^ = {}
	s.epoch = epoch
}

// ---------------------------------------------------------------------------
// Read-only queries (no allocation)

Snapshot :: struct {
	min_width:      u64,
	gap:            u64,
	center:         Center_Mode,
	mode:           Strip_Mode,
	camera_x:       u64,
	columns:        u64,
	focus_column:   u64,
	has_focus_pane: bool,
	focus_pane:     Pane_Id,
}

snapshot :: proc(s: ^Strip) -> (r: Snapshot, ok: bool) {
	if !valid(s) {
		return {}, false
	}
	r = Snapshot {
		min_width    = s.min_width,
		gap          = s.gap,
		center       = s.center,
		mode         = s.mode,
		camera_x     = s.camera,
		columns      = u64(s.ncols),
		focus_column = u64(s.focus),
	}
	r.focus_pane, r.has_focus_pane = focused_pane(s)
	return r, true
}

Column_Info :: struct {
	width:     Width_Spec, // stored specification
	maximized: bool,
	active:    u64,
	panes:     u64,
}

column_at :: proc(s: ^Strip, i: u64) -> (info: Column_Info, ok: bool) {
	if !valid(s) || i >= u64(s.ncols) {
		return {}, false
	}
	st := &s.cols[i]
	return Column_Info{width = st.width, maximized = st.maximized, active = u64(st.active), panes = u64(st.count)}, true
}

pane_at :: proc(s: ^Strip, col, index: u64) -> (id: Pane_Id, ok: bool) {
	if !valid(s) || col >= u64(s.ncols) {
		return 0, false
	}
	st := &s.cols[col]
	if index >= u64(st.count) {
		return 0, false
	}
	return st.ids[index], true
}

Pane_Location :: struct {
	column: u64,
	index:  u64,
}

find_pane :: proc(s: ^Strip, id: Pane_Id) -> (loc: Pane_Location, ok: bool) {
	if !valid(s) {
		return {}, false
	}
	c, i, found := locate(s, id)
	if !found {
		return {}, false
	}
	return Pane_Location{u64(c), u64(i)}, true
}

@(private)
locate :: proc "contextless" (s: ^Strip, id: Pane_Id) -> (col, idx: int, found: bool) {
	for c in 0 ..< s.ncols {
		st := &s.cols[c]
		for i in 0 ..< st.count {
			if st.ids[i] == id {
				return c, i, true
			}
		}
	}
	return 0, 0, false
}

@(private)
focused_pane :: proc "contextless" (s: ^Strip) -> (id: Pane_Id, ok: bool) {
	if s.ncols == 0 {
		return 0, false
	}
	st := &s.cols[s.focus]
	return st.ids[st.active], true
}

// focused_bounds returns the focused column's clipped span in one pass.
focused_bounds :: proc(s: ^Strip, viewport: u64) -> (left, right: u64, ok: bool) {
	if !valid(s) || s.ncols == 0 {
		return 0, 0, false
	}
	return column_bounds(s, u64(s.focus), viewport)
}

// ---------------------------------------------------------------------------
// Storage helpers

@(private)
next_capacity :: proc "contextless" (capacity, need, limit: int) -> (int, bool) {
	if need > limit {
		return 0, false
	}
	n := limit if capacity > limit / 2 else capacity * 2
	n = max(n, 4)
	n = min(n, limit)
	n = max(n, need)
	return n, true
}

// Stage holds fresh buffers for an insertion until commit. cols is nil when
// the existing outer buffer has room.
@(private)
Stage :: struct {
	cols: []Stack,
	ids:  []u64,
}

@(private)
stage_abort :: proc(s: ^Strip, st: ^Stage) {
	if len(st.ids) > 0 {
		delete(st.ids, s.allocator)
	}
	if len(st.cols) > 0 {
		delete(st.cols, s.allocator)
	}
	st^ = {}
}

// stage_insert acquires everything a new singleton column needs. It changes
// no live state; on failure it frees what it allocated.
@(private)
stage_insert :: proc(s: ^Strip) -> (st: Stage, status: Status) {
	if s.ncols >= s.limit_columns {
		return {}, .Capacity_Overflow
	}
	need := s.ncols + 1 // ncols < limit_columns, so ncols < max(int): no wrap
	ncap := 0
	grow := s.ncols == len(s.cols)
	if grow {
		c, ok := next_capacity(len(s.cols), need, s.limit_columns)
		if !ok {
			return {}, .Capacity_Overflow
		}
		ncap = c
	}
	ids, err := make([]u64, 1, s.allocator)
	if err != nil {
		return {}, .Out_Of_Memory
	}
	st.ids = ids
	if grow {
		cols, err2 := make([]Stack, ncap, s.allocator)
		if err2 != nil {
			stage_abort(s, &st)
			return {}, .Out_Of_Memory
		}
		st.cols = cols
	}
	return st, .Ok
}

// commit_insert cannot fail. Staged stacks copy descriptors only; the old
// outer buffer is freed without touching the stacks it described.
@(private)
commit_insert :: proc(s: ^Strip, st: Stage, pos: int, id: Pane_Id, width: Width_Spec) {
	if len(st.cols) > 0 {
		copy(st.cols[:pos], s.cols[:pos])
		copy(st.cols[pos + 1:s.ncols + 1], s.cols[pos:s.ncols])
		old := s.cols
		s.cols = st.cols
		if len(old) > 0 {
			delete(old, s.allocator)
		}
	} else {
		copy(s.cols[pos + 1:s.ncols + 1], s.cols[pos:s.ncols]) // overlapping move
	}
	st.ids[0] = id
	s.cols[pos] = Stack {
		ids    = st.ids,
		count  = 1,
		active = 0,
		width  = spec_canonical(width),
	}
	s.ncols += 1
}

// remove_column retires the stack at ci exactly once and closes the gap.
@(private)
remove_column :: proc(s: ^Strip, ci: int) {
	if len(s.cols[ci].ids) > 0 {
		delete(s.cols[ci].ids, s.allocator)
	}
	copy(s.cols[ci:s.ncols - 1], s.cols[ci + 1:s.ncols])
	s.cols[s.ncols - 1] = {}
	s.ncols -= 1
}

// remove_pane_at removes position j of column ci, repairing the stack's
// active index (successor, then predecessor) or removing the emptied column
// and repairing focus. Allocation-free.
@(private)
remove_pane_at :: proc(s: ^Strip, ci, j: int) {
	st := &s.cols[ci]
	if st.count == 1 {
		remove_column(s, ci)
		if s.ncols == 0 {
			s.focus = 0
		} else {
			f := s.focus
			if ci < f {
				f -= 1
			}
			s.focus = min(f, s.ncols - 1)
		}
		return
	}
	a := st.active
	copy(st.ids[j:st.count - 1], st.ids[j + 1:st.count])
	st.count -= 1
	st.ids[st.count] = 0
	if j < a {
		a -= 1
	}
	st.active = min(a, st.count - 1)
}

@(private)
shifted :: proc "contextless" (index: int, delta: i64, count: int) -> int {
	v := i128(index) + i128(delta)
	hi := i128(count - 1)
	if v < 0 {
		v = 0
	}
	if v > hi {
		v = hi
	}
	return int(v)
}

@(private)
next_preset :: proc "contextless" (spec: Width_Spec) -> Width_Spec {
	if spec.kind == .Proportion && spec.den != 0 {
		n := u64(spec.num)
		d := u64(spec.den)
		switch {
		case n * 3 == d:
			return proportion(1, 2)
		case n * 2 == d:
			return proportion(2, 3)
		case n * 3 == d * 2:
			return proportion(1, 1)
		}
	}
	return proportion(1, 3)
}

@(private)
command_valid :: proc "contextless" (c: Command) -> bool {
	if u8(c.kind) > u8(Command_Kind.Open_Adjacent) {
		return false
	}
	#partial switch c.kind {
	case .Insert_Column_After, .Open_Adjacent:
		return spec_valid(c.width)
	case .Set_Center_Mode:
		return u8(c.center) <= u8(Center_Mode.On_Overflow)
	}
	return true
}

@(private)
push_event :: proc "contextless" (r: ^Result, e: Event) {
	r.events[r.count] = e
	r.count += 1
}

// ---------------------------------------------------------------------------
// Reducer

// apply runs one command against the viewport width. Phases: validate, local
// effect, camera rule, then events derived from the committed difference.
// A non-Ok status means nothing changed and no events were produced.
apply :: proc(s: ^Strip, c: Command, viewport: u64) -> (r: Result) {
	if !valid(s) {
		r.status = .Invalid_State
		return
	}
	if !command_valid(c) {
		r.status = .Invalid_Input
		return
	}

	old_focus := s.focus
	old_pane, old_has := focused_pane(s)
	old_camera := s.camera
	old_mode := s.mode
	layout := false
	removed := false

	switch c.kind {
	case .Insert_Column_After:
		if _, _, dup := locate(s, c.pane); dup {
			r.status = .Duplicate_Pane
			return
		}
		if st := insert_fresh(s, c.pane, c.width); st != .Ok {
			r.status = st
			return
		}
		layout = true

	case .Open_Adjacent:
		if ci, j, found := locate(s, c.pane); found {
			st := &s.cols[ci]
			layout = st.active != j
			st.active = j
			s.focus = ci
		} else {
			if st := insert_fresh(s, c.pane, c.width); st != .Ok {
				r.status = st
				return
			}
			layout = true
		}

	case .Close_Pane:
		if ci, j, found := locate(s, c.pane); found {
			remove_pane_at(s, ci, j)
			layout = true
			removed = true
		}

	case .Focus_Step:
		if s.ncols > 0 {
			s.focus = shifted(s.focus, c.step, s.ncols)
		}

	case .Focus_Column:
		if s.ncols > 0 {
			s.focus = int(min(c.index, u64(s.ncols - 1)))
		}

	case .Focus_Pane_Step:
		if s.ncols > 0 {
			st := &s.cols[s.focus]
			a := shifted(st.active, c.step, st.count)
			layout = a != st.active
			st.active = a
		}

	case .Swap_Columns:
		if s.ncols > 0 {
			other := -1
			if c.right {
				if s.focus + 1 < s.ncols {
					other = s.focus + 1
				}
			} else if s.focus > 0 {
				other = s.focus - 1
			}
			if other >= 0 {
				s.cols[s.focus], s.cols[other] = s.cols[other], s.cols[s.focus]
				s.focus = other
				layout = true
			}
		}

	case .Cycle_Width_Preset:
		if s.ncols > 0 {
			st := &s.cols[s.focus]
			old_width, old_max := st.width, st.maximized
			st.width = next_preset(st.width)
			st.maximized = false
			layout = old_max || !spec_equal(old_width, st.width)
		}

	case .Toggle_Maximize:
		if s.ncols > 0 {
			st := &s.cols[s.focus]
			st.maximized = !st.maximized
			layout = true
		}

	case .Consume_Right_Into_Focused:
		if s.ncols > 0 && s.focus + 1 < s.ncols {
			if st := consume_right(s); st != .Ok {
				r.status = st
				return
			}
			layout = true
		}

	case .Expel_Active_From_Focused:
		if s.ncols > 0 && s.cols[s.focus].count >= 2 {
			if st := expel_active(s); st != .Ok {
				r.status = st
				return
			}
			layout = true
		}

	case .Set_Center_Mode:
		s.center = c.center

	case .Toggle_Overview:
		if s.mode.kind == .Normal {
			s.mode = Strip_Mode{.Overview, clamp(c.zoom, OVERVIEW_ZOOM_MIN, OVERVIEW_ZOOM_MAX)}
		} else {
			s.mode = Strip_Mode{}
		}

	case .Set_Camera_X:
		s.camera = min(c.camera, sat_sub(strip_width(s, viewport), viewport))
	}

	// Camera rule: every successful command except overview and manual pan
	// retargets from post-edit geometry; an empty strip always resets to zero.
	if s.ncols == 0 {
		s.camera = 0
	} else if c.kind != .Toggle_Overview && c.kind != .Set_Camera_X {
		left, right, _ := column_bounds(s, u64(s.focus), viewport)
		s.camera = target_camera_x(s.center, left, right, viewport, s.camera)
	}

	s.epoch += 1
	r.status = .Ok
	if layout {
		push_event(&r, Event{kind = .Layout_Changed})
	}
	new_pane, new_has := focused_pane(s)
	if old_focus != s.focus || old_has != new_has || old_pane != new_pane {
		push_event(&r, Event{kind = .Focus_Changed, column = u64(s.focus), has_pane = new_has, pane = new_pane})
	}
	if old_camera != s.camera {
		push_event(&r, Event{kind = .Camera_Target, camera_x = s.camera})
	}
	if old_mode != s.mode {
		push_event(&r, Event{kind = .Mode_Changed, mode = s.mode})
	}
	if removed {
		push_event(&r, Event{kind = .Pane_Removed, pane = c.pane})
	}
	return
}

// insert_fresh adds a singleton column after the focus (or at zero) and
// focuses it. Callers have already rejected duplicates.
@(private)
insert_fresh :: proc(s: ^Strip, pane: Pane_Id, width: Width_Spec) -> Status {
	stage, status := stage_insert(s)
	if status != .Ok {
		return status
	}
	pos := 0 if s.ncols == 0 else s.focus + 1
	commit_insert(s, stage, pos, pane, width)
	s.focus = pos
	return .Ok
}

// consume_right moves the first pane of the right neighbor to the focused
// tail and activates it. Destination growth is staged before the donor is
// touched.
@(private)
consume_right :: proc(s: ^Strip) -> Status {
	dest := &s.cols[s.focus]
	if dest.count >= s.limit_stack {
		return .Capacity_Overflow
	}
	fresh: []u64
	if dest.count == len(dest.ids) {
		ncap, ok := next_capacity(len(dest.ids), dest.count + 1, s.limit_stack)
		if !ok {
			return .Capacity_Overflow
		}
		buf, err := make([]u64, ncap, s.allocator)
		if err != nil {
			return .Out_Of_Memory
		}
		fresh = buf
	}
	ci := s.focus + 1
	pane := s.cols[ci].ids[0]
	if len(fresh) > 0 {
		copy(fresh[:dest.count], dest.ids[:dest.count])
		delete(dest.ids, s.allocator)
		dest.ids = fresh
	}
	dest.ids[dest.count] = pane
	dest.active = dest.count
	dest.count += 1
	remove_pane_at(s, ci, 0) // donor repair; ci > focus so focus is unchanged
	return .Ok
}

// expel_active moves the focused stack's active pane (stack has >= 2 panes)
// into a new singleton column on its right carrying the source's stored
// width, unmaximized, and focuses it. Staging precedes the source edit.
@(private)
expel_active :: proc(s: ^Strip) -> Status {
	stage, status := stage_insert(s)
	if status != .Ok {
		return status
	}
	src := &s.cols[s.focus]
	width := src.width
	pane := src.ids[src.active]
	// The source keeps its maximize bit; its active index repairs to the
	// successor, then the predecessor.
	a := src.active
	copy(src.ids[a:src.count - 1], src.ids[a + 1:src.count])
	src.count -= 1
	src.ids[src.count] = 0
	src.active = min(a, src.count - 1)
	pos := s.focus + 1
	commit_insert(s, stage, pos, pane, width)
	s.focus = pos
	return .Ok
}
