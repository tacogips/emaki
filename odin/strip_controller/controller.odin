package emaki_strip_controller

import "base:runtime"
import "base:intrinsics"
import "core:mem"
import "core:strings"
import strip "../strip"
import layout "../strip_layout"
import gest "../strip_gesture"

@(private)
Entry :: struct {
	id:   Pane_Id,
	kind: Pane_Kind,
	off:  int,
	len:  int,
}

@(private)
Divider_Meta :: struct {
	above, below: Pane_Id,
}

@(private)
Divider_Drag :: struct {
	active:       bool,
	above, below: Pane_Id,
	last_y:       f64,
}

@(private)
Header_Drag :: struct {
	active: bool,
	first:  Pane_Id, // stable first-pane ID of the dragged column
	x:      f32,
}

Controller :: struct {
	owner:         ^Controller, // self when live
	instance:      u64, // survives release so reopened slots get fresh tokens
	allocator:     runtime.Allocator,
	limits:        Limits,
	cfg:           Config, // triggers slice is not retained; see `triggers`
	s:             strip.Strip,
	l:             layout.Layout,

	// Registry: entries and weights are parallel and sorted by ascending ID
	// (IDs are issued in increasing order, so insertion appends).
	entries:       []Entry,
	weights:       []layout.Id_Weight,
	n:             int,
	titles:        []u8,
	title_used:    int,
	next_id:       u64,
	ids_done:      bool,
	triggers:      []gest.Pan_Trigger,
	ntrig:         int,
	w_in, w_out:   []f64,

	// Hits from the last successful frame.
	pane_hits:     []gest.Pane_Rect,
	npane_hits:    int,
	chrome:        []gest.Rect, // headers then dividers
	nheaders:      int,
	ndividers:     int,
	hdr_col:       []u64,
	div_meta:      []Divider_Meta,
	hits_dirty:    bool,
	frame_gen:     u64,

	// Measurement.
	origin:        gest.Pos,
	clip:          Maybe(gest.Rect),
	vp:            u64,
	height:        f64,
	measured:      bool,
	total:         u64,
	total_valid:   bool,

	// Motion.
	cam:           layout.Camera,
	ov:            layout.Position,
	clock:         u64,
	has_clock:     bool,
	last_frame:    u64, // layout clock: advanced by every successful frame
	has_frame:     bool,
	glide_last:    u64, // glide clock: set at release, then at each glide step
	layout_changed: bool,
	trans_ms:      f64,
	trans_live:    bool,
	anim_live:     bool,
	visible_dirty: bool,
	epoch:         u64,

	// Wheel.
	wheel_pending:  bool,
	wheel_serial:   u64,
	wheel_deadline: u64,

	// Pointer.
	drag:          gest.Drag_Pan,
	up:            gest.Up_Ownership,
	buttons:       u8,
	left_down:     bool,
	stored_down:   Pointer,
	has_stored:    bool,
	press:         gest.Placement_Snapshot,
	press_pos:     gest.Pos,
	press_cam:     layout.Position,
	press_vp:      u64,
	press_clip:    Maybe(gest.Rect),
	has_press:     bool,
	moved:         bool,
	pan_start_ms:  u64,
	pinch:         f64,
	divider:       Divider_Drag,
	header_drag:   Header_Drag,
	header_down:   Header_Drag,
	suppress_click: bool,
	capture_sent:  bool, // last capture state reported to the host
}

@(private)
valid :: #force_inline proc "contextless" (c: ^Controller) -> bool {
	return c != nil && c.owner == c
}

// ---------------------------------------------------------------------------
// Status mapping

@(private)
from_strip :: proc "contextless" (s: strip.Status) -> Status {
	switch s {
	case .Ok:
		return .Ok
	case .Invalid_State:
		return .Invalid_State
	case .Invalid_Input, .Duplicate_Pane:
		return .Invalid_Input
	case .Capacity_Overflow:
		return .Insufficient_Capacity
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Input
}

@(private)
from_layout :: proc "contextless" (s: layout.Status) -> Status {
	switch s {
	case .Ok:
		return .Ok
	case .Invalid_Strip:
		return .Invalid_State
	case .Invalid_Input:
		return .Invalid_Input
	case .Insufficient_Capacity:
		return .Insufficient_Capacity
	case .Size_Overflow:
		return .Size_Overflow
	case .Unrepresentable:
		return .Unrepresentable
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Input
}

// ---------------------------------------------------------------------------
// Lifetime

@(private)
alloc_slice :: proc($T: typeid, n: int, a: runtime.Allocator) -> (s: []T, ok: bool) {
	if n == 0 {
		return nil, true
	}
	err: runtime.Allocator_Error
	s, err = make([]T, n, a)
	return s, err == nil
}

@(private)
free_slice :: proc(s: []$T, a: runtime.Allocator) {
	if len(s) > 0 {
		delete(s, a)
	}
}

@(private)
add_bytes :: proc "contextless" (acc: ^i128, n: int, size: int) {
	acc^ += i128(n) * i128(size)
}

// storage_bytes is the checked byte size init would allocate for the
// controller's own buffers plus the layout (the strip allocates lazily).
storage_bytes :: proc "contextless" (l: Limits) -> (bytes: int, status: Status) {
	if l.columns < 0 || l.panes < 0 || l.stack < 0 || l.title_bytes < 0 || l.triggers < 0 {
		return 0, .Invalid_Input
	}
	lb, ls := layout.storage_bytes(layout.Capacity{columns = l.columns, panes = l.panes, stack = l.stack, weights = l.panes})
	if ls != .Ok {
		return 0, from_layout(ls)
	}
	acc := i128(lb)
	add_bytes(&acc, l.panes, size_of(Entry))
	add_bytes(&acc, l.panes, size_of(layout.Id_Weight))
	add_bytes(&acc, l.title_bytes, 1)
	add_bytes(&acc, l.triggers, size_of(gest.Pan_Trigger))
	add_bytes(&acc, l.stack, 2 * size_of(f64))
	add_bytes(&acc, l.panes, size_of(gest.Pane_Rect))
	add_bytes(&acc, l.columns + l.panes, size_of(gest.Rect)) // may wrap for huge sums; compared below
	add_bytes(&acc, l.columns, size_of(u64))
	add_bytes(&acc, l.panes, size_of(Divider_Meta))
	if acc > i128(max(int)) || i128(l.columns) + i128(l.panes) > i128(max(int)) {
		return 0, .Size_Overflow
	}
	return int(acc), .Ok
}

// init prepares a zero or released slot. It validates before allocating and
// unwinds on failure, leaving the slot zero (releasable).
init :: proc(c: ^Controller, limits: Limits, cfg: Config, allocator := context.allocator) -> Status {
	if c == nil || c.owner != nil {
		return .Invalid_State
	}
	if _, st := storage_bytes(limits); st != .Ok {
		return st
	}
	if allocator.procedure == nil {
		return .Invalid_Input
	}
	features := mem.query_features(allocator)
	if features != {} && .Free not_in features {
		return .Invalid_Input
	}
	if u8(cfg.center) > u8(strip.Center_Mode.On_Overflow) ||
	   u8(cfg.wheel_snap) > u8(Wheel_Snap.Free) ||
	   u8(cfg.release) > u8(gest.Pan_Release.Snap_To_Column) {
		return .Invalid_Input
	}
	if cfg.default_triggers && len(cfg.triggers) > 0 {
		return .Invalid_Input
	}
	for t in cfg.triggers {
		if !gest.button_valid(t.button) {
			return .Invalid_Input
		}
	}
	want := DEFAULT_TRIGGER_COUNT if cfg.default_triggers else len(cfg.triggers)
	if want > limits.triggers {
		return .Insufficient_Capacity
	}

	instance := next_instance()
	if instance == 0 {
		return .Exhausted_Ids
	}
	cfg_copy := cfg
	cfg_copy.triggers = nil
	if cfg_copy.min_width == 0 {
		cfg_copy.min_width = 1
	}
	c^ = {}
	c.instance = instance
	c.allocator = allocator
	c.limits = limits
	c.cfg = cfg_copy
	c.owner = c

	if st := strip.init(&c.s, strip.Config{min_width = cfg_copy.min_width, gap = cfg_copy.gap, center = cfg_copy.center}, allocator);
	   st != .Ok {
		inst := c.instance
		c^ = {}
		c.instance = inst
		return from_strip(st)
	}
	c.s.limit_columns = limits.columns
	c.s.limit_stack = limits.stack

	ok := true
	good: bool
	c.entries, good = alloc_slice(Entry, limits.panes, allocator)
	ok &&= good
	c.weights, good = alloc_slice(layout.Id_Weight, limits.panes, allocator)
	ok &&= good
	c.titles, good = alloc_slice(u8, limits.title_bytes, allocator)
	ok &&= good
	c.triggers, good = alloc_slice(gest.Pan_Trigger, limits.triggers, allocator)
	ok &&= good
	c.w_in, good = alloc_slice(f64, limits.stack, allocator)
	ok &&= good
	c.w_out, good = alloc_slice(f64, limits.stack, allocator)
	ok &&= good
	c.pane_hits, good = alloc_slice(gest.Pane_Rect, limits.panes, allocator)
	ok &&= good
	c.chrome, good = alloc_slice(gest.Rect, limits.columns + limits.panes, allocator)
	ok &&= good
	c.hdr_col, good = alloc_slice(u64, limits.columns, allocator)
	ok &&= good
	c.div_meta, good = alloc_slice(Divider_Meta, limits.panes, allocator)
	ok &&= good
	if ok {
		ls := layout.layout_init(
			&c.l,
			layout.Capacity{columns = limits.columns, panes = limits.panes, stack = limits.stack, weights = limits.panes},
			allocator,
		)
		if ls != .Ok {
			release(c)
			return from_layout(ls)
		}
	} else {
		release(c)
		return .Out_Of_Memory
	}

	if cfg_copy.default_triggers {
		d := default_triggers()
		for i in 0 ..< DEFAULT_TRIGGER_COUNT {
			c.triggers[i] = d[i]
		}
		c.ntrig = DEFAULT_TRIGGER_COUNT
	} else {
		copy(c.triggers[:len(cfg.triggers)], cfg.triggers)
		c.ntrig = len(cfg.triggers)
	}
	gest.drag_init(&c.drag, cfg_copy.threshold)
	c.vp = 1
	c.pinch = 1
	c.cam = {}
	c.hits_dirty = true
	return .Ok
}

// release frees everything exactly once and clears the slot. Safe on nil,
// zero, failed-init and already released slots. Host work (timers, captures,
// deferred replays) must be discarded by the host: their tokens die here.
release :: proc(c: ^Controller) {
	if c == nil {
		return
	}
	inst := c.instance
	if c.owner == c {
		a := c.allocator
		layout.layout_destroy(&c.l)
		strip.release(&c.s)
		free_slice(c.entries, a)
		free_slice(c.weights, a)
		free_slice(c.titles, a)
		free_slice(c.triggers, a)
		free_slice(c.w_in, a)
		free_slice(c.w_out, a)
		free_slice(c.pane_hits, a)
		free_slice(c.chrome, a)
		free_slice(c.hdr_col, a)
		free_slice(c.div_meta, a)
	}
	c^ = {}
	c.instance = inst
}

// ---------------------------------------------------------------------------
// Clock

@(private)
clock_ok :: proc "contextless" (c: ^Controller, now: u64) -> bool {
	return !c.has_clock || now >= c.clock
}

@(private)
clock_set :: proc "contextless" (c: ^Controller, now: u64) {
	c.clock = now
	c.has_clock = true
}

// ---------------------------------------------------------------------------
// Registry

@(private)
find_entry :: proc "contextless" (c: ^Controller, id: Pane_Id) -> int {
	lo, hi := 0, c.n
	for lo < hi {
		mid := lo + (hi - lo) / 2
		v := c.entries[mid].id
		if v == id {
			return mid
		}
		if v < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return -1
}

@(private)
title_at :: proc(c: ^Controller, e: Entry) -> string {
	if e.len == 0 {
		return ""
	}
	return strings.string_from_ptr(&c.titles[e.off], e.len)
}

@(private)
registry_remove :: proc(c: ^Controller, id: Pane_Id) {
	i := find_entry(c, id)
	if i < 0 {
		return
	}
	e := c.entries[i]
	if e.len > 0 {
		copy(c.titles[e.off:], c.titles[e.off + e.len:c.title_used])
		c.title_used -= e.len
	}
	copy(c.entries[i:c.n - 1], c.entries[i + 1:c.n])
	copy(c.weights[i:c.n - 1], c.weights[i + 1:c.n])
	c.n -= 1
	for k in i ..< c.n {
		c.entries[k].off -= e.len
	}
	c.entries[c.n] = {}
	c.weights[c.n] = {}
	if c.divider.active && (c.divider.above == id || c.divider.below == id) {
		c.divider = {}
	}
	if c.header_drag.active && c.header_drag.first == id {
		c.header_drag = {}
	}
	if c.header_down.active && c.header_down.first == id {
		c.header_down = {}
	}
	// A stored down is only replayable against a live target; replay_valid
	// re-checks registration, so nothing else needs purging here.
}

// ---------------------------------------------------------------------------
// Queries (no allocation)

snapshot :: proc(c: ^Controller) -> (strip.Snapshot, bool) {
	if !valid(c) {
		return {}, false
	}
	return strip.snapshot(&c.s)
}

pane_count :: proc(c: ^Controller) -> int {
	return c.n if valid(c) else 0
}

get_limits :: proc(c: ^Controller) -> Limits {
	return c.limits if valid(c) else {}
}

// entry_info returns the kind, title view and weight of a live pane.
entry_info :: proc(c: ^Controller, id: Pane_Id) -> (info: Entry_Info, ok: bool) {
	if !valid(c) {
		return {}, false
	}
	i := find_entry(c, id)
	if i < 0 {
		return {}, false
	}
	e := c.entries[i]
	return Entry_Info{kind = e.kind, title = title_at(c, e), weight = c.weights[i].weight}, true
}

// pane_ids copies the IDs in strip order into out and returns the count.
pane_ids :: proc(c: ^Controller, out: []Pane_Id) -> (n: int, status: Status) {
	if !valid(c) {
		return 0, .Invalid_State
	}
	if c.n > len(out) {
		return 0, .Insufficient_Capacity
	}
	snap, _ := strip.snapshot(&c.s)
	for ci in 0 ..< snap.columns {
		info, _ := strip.column_at(&c.s, ci)
		for pi in 0 ..< info.panes {
			id, _ := strip.pane_at(&c.s, ci, pi)
			out[n] = id
			n += 1
		}
	}
	return n, .Ok
}

// ---------------------------------------------------------------------------
// Read-only observers. Consumers (the replay driver, host tests, a renderer)
// use these instead of reading Controller fields, so the struct layout stays
// private to the package. None allocates or mutates.

// instance_id is the process-unique identity that scopes timer tokens.
instance_id :: proc(c: ^Controller) -> u64 {
	return c.instance if valid(c) else 0
}

// camera_position is the spring camera's visual position (the overview offset
// is published separately in Frame.position).
camera_position :: proc(c: ^Controller) -> layout.Position {
	if !valid(c) {
		return {}
	}
	return visual_position(c)
}

// pan_phase is the pan state machine phase (Idle for an invalid controller).
pan_phase :: proc(c: ^Controller) -> gest.Phase {
	if !valid(c) {
		return .Idle
	}
	return gest.drag_phase(&c.drag)
}

// glide_state returns the live glide while one runs.
glide_state :: proc(c: ^Controller) -> (gest.Glide, bool) {
	if !valid(c) {
		return {}, false
	}
	return gest.drag_glide(&c.drag)
}

// release_owed reports whether a claimed physical release is still expected.
release_owed :: proc(c: ^Controller) -> bool {
	if !valid(c) {
		return false
	}
	_, owned := gest.up_owned(&c.up).?
	return owned
}

// capture_active reports whether the controller needs window-level capture.
capture_active :: proc(c: ^Controller) -> bool {
	return valid(c) && capture_held(c)
}

// pane_location returns the column and stack index of a live pane.
pane_location :: proc(c: ^Controller, id: Pane_Id) -> (strip.Pane_Location, bool) {
	if !valid(c) {
		return {}, false
	}
	return strip.find_pane(&c.s, id)
}

// column_pane returns the ID of the pane at (column, index).
column_pane :: proc(c: ^Controller, column, index: u64) -> (Pane_Id, bool) {
	if !valid(c) {
		return 0, false
	}
	return strip.pane_at(&c.s, column, index)
}

// column_panes is the stack height of a column.
column_panes :: proc(c: ^Controller, column: u64) -> (u64, bool) {
	if !valid(c) {
		return 0, false
	}
	info, ok := strip.column_at(&c.s, column)
	return info.panes, ok
}

// column_bounds returns the logical span of a column at the current viewport.
column_bounds :: proc(c: ^Controller, column: u64) -> (left, right: u64, ok: bool) {
	if !valid(c) {
		return 0, 0, false
	}
	return strip.column_bounds(&c.s, column, c.vp)
}

// focused_bounds returns the logical span of the focused column.
focused_bounds :: proc(c: ^Controller) -> (left, right: u64, ok: bool) {
	if !valid(c) {
		return 0, 0, false
	}
	return strip.focused_bounds(&c.s, c.vp)
}

// skip_ids advances the pane ID issuer to at least `next` (never backwards), so
// a host can reserve a range or test exhaustion without issuing billions of IDs.
skip_ids :: proc(c: ^Controller, next: u64) -> Status {
	if !valid(c) {
		return .Invalid_State
	}
	if c.ids_done {
		return .Exhausted_Ids
	}
	if next > c.next_id {
		c.next_id = next
	}
	return .Ok
}

@(private)
ascii_fold :: #force_inline proc "contextless" (b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' {
		return b + 32
	}
	return b
}

@(private)
title_equal :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if ascii_fold(a[i]) != ascii_fold(b[i]) {
			return false
		}
	}
	return true
}

// column_of_title returns the first column in strip order holding a pane with
// the title (ASCII-only case folding), including nonactive stack members.
column_of_title :: proc(c: ^Controller, title: string) -> (column: u64, ok: bool) {
	if !valid(c) {
		return 0, false
	}
	snap, _ := strip.snapshot(&c.s)
	for ci in 0 ..< snap.columns {
		info, _ := strip.column_at(&c.s, ci)
		for pi in 0 ..< info.panes {
			id, _ := strip.pane_at(&c.s, ci, pi)
			i := find_entry(c, id)
			if i >= 0 && title_equal(title_at(c, c.entries[i]), title) {
				return ci, true
			}
		}
	}
	return 0, false
}

// column_title is the title of the first pane of a column (the header text).
column_title :: proc(c: ^Controller, column: u64) -> (string, bool) {
	if !valid(c) {
		return "", false
	}
	id, ok := strip.pane_at(&c.s, column, 0)
	if !ok {
		return "", false
	}
	i := find_entry(c, id)
	if i < 0 {
		return "", false
	}
	return title_at(c, c.entries[i]), true
}

total_width :: proc(c: ^Controller) -> u64 {
	if !valid(c) {
		return 0
	}
	return total_cached(c)
}

@(private)
total_cached :: proc(c: ^Controller) -> u64 {
	if !c.total_valid {
		c.total = strip.strip_width(&c.s, c.vp)
		c.total_valid = true
	}
	return c.total
}

// ---------------------------------------------------------------------------
// Result plumbing. Odin copies return values before deferred statements
// run. Public entry points publish effects explicitly after the mutation.

// Different windows can have identical wheel serials and deadlines. A
// process-wide identity also isolates a new host at a reused address.
@(private)
last_instance: u64

@(private)
next_instance :: proc() -> u64 {
	for {
		old := intrinsics.atomic_load(&last_instance)
		if old == max(u64) {
			return 0
		}
		if _, ok := intrinsics.atomic_compare_exchange_strong(&last_instance, old, old + 1); ok {
			return old + 1
		}
	}
}

// finish publishes the standing effect state at the end of every operation.
@(private)
finish :: proc(c: ^Controller, r: ^Result) {
	if !valid(c) {
		return
	}
	r.has_deadline = c.wheel_pending
	if c.wheel_pending {
		r.deadline_ms = c.wheel_deadline
		r.token = Timer_Token{c.instance, c.wheel_serial}
	}
	// Publish one edge per event, even when a press is cancelled and
	// reclaimed in that event. A physical up may still be owed after blur.
	held := capture_held(c)
	if held != c.capture_sent {
		r.capture = .Acquire if held else .Release
		c.capture_sent = held
	}
	r.redraw_next_frame = c.anim_live || gest.drag_phase(&c.drag) == .Gliding || !layout.camera_settled(c.cam)
	if c.visible_dirty {
		r.redraw_now = true
	}
}

@(private)
chrome_active :: #force_inline proc "contextless" (c: ^Controller) -> bool {
	return c.divider.active || c.header_drag.active || c.header_down.active
}

@(private)
pan_capture :: proc "contextless" (c: ^Controller) -> bool {
	ph := gest.drag_phase(&c.drag)
	return ph == .Pending || ph == .Panning
}

// capture_held: the host must keep routing moves and ups to the controller
// while a pan is pending/panning or a chrome press is held.
@(private)
capture_held :: proc "contextless" (c: ^Controller) -> bool {
	return chrome_active(c) || pan_capture(c)
}

@(private)
push_events :: proc "contextless" (res: ^Result, r: ^strip.Result) {
	for i in 0 ..< r.count {
		res.events[res.count] = r.events[i]
		res.count += 1
	}
}

@(private)
bump_epoch :: proc "contextless" (c: ^Controller) {
	if c.epoch == max(u64) {
		// Saturate. This instance can no longer emit replay pairs, so
		// old generations cannot become valid after wraparound.
		c.has_press = false
		c.has_stored = false
		return
	}
	c.epoch += 1
}

@(private)
pos_of_f32 :: proc "contextless" (v: f32, hi: u64) -> layout.Position {
	p, ok := layout.pos_add({}, f64(v))
	if !ok {
		return {} if v < 0 else layout.pos_from_u64(hi)
	}
	return layout.pos_clamp(p, hi)
}

@(private)
visual_position :: proc "contextless" (c: ^Controller) -> layout.Position {
	p, ok := layout.camera_position(c.cam)
	if !ok {
		return {}
	}
	return p
}

@(private)
retarget :: proc(c: ^Controller) {
	snap, ok := strip.snapshot(&c.s)
	if !ok {
		return
	}
	t := layout.pos_from_u64(snap.camera_x)
	if layout.camera_retarget(&c.cam, t) != .Ok {
		layout.camera_set_position(&c.cam, t)
	}
}

@(private)
sat_sub :: #force_inline proc "contextless" (a, b: u64) -> u64 {
	return a - b if a > b else 0
}

// ---------------------------------------------------------------------------
// Command commit (internal: no interruption dispatch)

// commit_cmd applies one reducer command and performs every consequence:
// events, epoch, registry cleanup, wheel invalidation and camera retarget.
@(private)
commit_cmd :: proc(c: ^Controller, res: ^Result, cmd: strip.Command) -> Status {
	if res.count + strip.MAX_EVENTS > MAX_RESULT_EVENTS {
		return .Insufficient_Capacity
	}
	before, _ := strip.snapshot(&c.s)
	r := strip.apply(&c.s, cmd, c.vp)
	if r.status != .Ok {
		return from_strip(r.status)
	}
	push_events(res, &r)
	c.wheel_pending = false
	c.total_valid = false
	if r.count > 0 {
		bump_epoch(c)
		c.hits_dirty = true
		c.visible_dirty = true
	}
	for i in 0 ..< r.count {
		e := r.events[i]
		#partial switch e.kind {
		case .Layout_Changed:
			c.layout_changed = true
		case .Pane_Removed:
			registry_remove(c, e.pane)
		}
	}
	after, _ := strip.snapshot(&c.s)
	if before.mode.kind == .Normal && after.mode.kind == .Overview {
		pos, st := layout.overview_initial(&c.s, c.vp, after.mode.zoom_pct)
		if st == .Ok {
			c.ov = pos
		}
	}
	retarget(c)
	return .Ok
}

// ---------------------------------------------------------------------------
// Pan outcomes

@(private)
pan_limit :: proc(c: ^Controller) -> (limit: u64, overview: bool, zoom: u32) {
	snap, _ := strip.snapshot(&c.s)
	if snap.mode.kind == .Overview {
		l, _ := layout.overview_limit(&c.s, c.vp, snap.mode.zoom_pct)
		return l, true, snap.mode.zoom_pct
	}
	return sat_sub(total_cached(c), c.vp), false, 0
}

@(private)
apply_outcome :: proc(c: ^Controller, res: ^Result, o: gest.Outcome) -> Status {
	limit, in_ov, _ := pan_limit(c)
	#partial switch o.kind {
	case .Set_Visual:
		p := pos_of_f32(o.value, limit)
		if in_ov {
			c.ov = p
		} else {
			layout.camera_set_position(&c.cam, p)
		}
		c.visible_dirty = true
	case .Start_Glide:
		if g, ok := gest.drag_glide(&c.drag); ok {
			p := pos_of_f32(g.pos, limit)
			if in_ov {
				c.ov = p
			} else {
				layout.camera_set_position(&c.cam, p)
			}
			c.visible_dirty = true
		}
	case .Settle:
		p := pos_of_f32(o.value, limit)
		if in_ov {
			c.ov = p
			c.visible_dirty = true
			return .Ok
		}
		layout.camera_set_position(&c.cam, p)
		c.visible_dirty = true
		return commit_cmd(c, res, strip.cmd_set_camera_x(layout.free_commit_camera(p)))
	case .Commit_Snap:
		if in_ov {
			return .Ok
		}
		shown := pos_of_f32(gest.drag_camera(&c.drag), limit)
		layout.camera_set_position(&c.cam, shown)
		c.visible_dirty = true
		rest := pos_of_f32(o.value, limit)
		idx, st := layout.snap_target(&c.s, c.vp, rest)
		if st != .Ok {
			return from_layout(st)
		}
		return commit_cmd(c, res, strip.cmd_focus_column(idx))
	}
	return .Ok
}

// interrupt cancels a panning or gliding gesture, committing its settlement in
// the old mode before an external command runs.
@(private)
interrupt :: proc(c: ^Controller, res: ^Result) -> Status {
	ph := gest.drag_phase(&c.drag)
	if ph == .Panning || ph == .Gliding {
		return apply_outcome(c, res, gest.cancel(&c.drag))
	}
	return .Ok
}

// ---------------------------------------------------------------------------
// Direct commands

@(private)
preflight :: proc(c: ^Controller, cmd: strip.Command) -> Status {
	snap, _ := strip.snapshot(&c.s)
	#partial switch cmd.kind {
	case .Consume_Right_Into_Focused:
		if snap.columns > 0 && snap.focus_column + 1 < snap.columns {
			info, _ := strip.column_at(&c.s, snap.focus_column)
			if info.panes + 1 > u64(c.limits.stack) {
				return .Insufficient_Capacity
			}
		}
	case .Expel_Active_From_Focused:
		if snap.columns > 0 {
			info, _ := strip.column_at(&c.s, snap.focus_column)
			if info.panes >= 2 && snap.columns + 1 > u64(c.limits.columns) {
				return .Insufficient_Capacity
			}
		}
	}
	return .Ok
}

// dispatch is the public command path: preflight, interrupt, stage weights,
// commit.
@(private)
dispatch :: proc(c: ^Controller, res: ^Result, cmd: strip.Command) -> Status {
	if st := preflight(c, cmd); st != .Ok {
		return st
	}
	// Stage the join weight for consume over the pre-edit destination.
	donor: Pane_Id
	join: f64
	stage_join := false
	if cmd.kind == .Consume_Right_Into_Focused {
		snap, _ := strip.snapshot(&c.s)
		if snap.columns > 0 && snap.focus_column + 1 < snap.columns {
			info, _ := strip.column_at(&c.s, snap.focus_column)
			for i in 0 ..< info.panes {
				id, _ := strip.pane_at(&c.s, snap.focus_column, i)
				k := find_entry(c, id)
				c.w_in[i] = c.weights[k].weight if k >= 0 else 1
			}
			w, ls := layout.join_weight(c.w_in[:info.panes])
			if ls != .Ok {
				return from_layout(ls)
			}
			join = w
			donor, _ = strip.pane_at(&c.s, snap.focus_column + 1, 0)
			stage_join = true
		}
	}
	if st := interrupt(c, res); st != .Ok {
		return st
	}
	n0 := res.count
	if st := commit_cmd(c, res, cmd); st != .Ok {
		return st
	}
	if stage_join {
		for i in n0 ..< res.count {
			if res.events[i].kind == .Layout_Changed {
				if k := find_entry(c, donor); k >= 0 {
					c.weights[k].weight = join
				}
				break
			}
		}
	}
	return .Ok
}

// command applies a direct reducer command. Insert, close and open commands are
// refused: they bypass registration; use add_pane, close_pane and open_pane.
command :: proc(c: ^Controller, cmd: strip.Command) -> (res: Result) {
	res = command_impl(c, cmd)
	finish(c, &res)
	return
}

@(private)
command_impl :: proc(c: ^Controller, cmd: strip.Command) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	#partial switch cmd.kind {
	case .Insert_Column_After, .Close_Pane, .Open_Adjacent:
		res.status = .Invalid_Input
		return
	}
	if u8(cmd.kind) > u8(strip.Command_Kind.Open_Adjacent) {
		res.status = .Invalid_Input
		return
	}
	// Reject every malformed tag before dispatch interrupts a running gesture.
	if cmd.kind == .Set_Center_Mode && u8(cmd.center) > u8(strip.Center_Mode.On_Overflow) {
		res.status = .Invalid_Input
		return
	}
	res.status = dispatch(c, &res, cmd)
	res.consumed = res.status == .Ok
	return
}

// action runs one named command action.
action :: proc(c: ^Controller, a: Command_Action) -> (res: Result) {
	if valid(c) && u8(a) > u8(Command_Action.Toggle_Overview) {
		// Refused before any gesture or wheel burst is touched.
		res.status = .Invalid_Input
		finish(c, &res)
		return
	}
	return command(c, action_command(a))
}

// key routes a chord in the host's CarouselStrip context. Unmatched chords and
// other contexts pass (consumed false).
key :: proc(c: ^Controller, ch: Chord, in_context: bool) -> (res: Result) {
	res = key_impl(c, ch, in_context)
	finish(c, &res)
	return
}

@(private)
key_impl :: proc(c: ^Controller, ch: Chord, in_context: bool) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if !in_context || u8(ch.key) > u8(Key.Right) {
		return
	}
	a, ok := chord_action(ch)
	if !ok {
		return
	}
	res.status = dispatch(c, &res, action_command(a))
	res.consumed = res.status == .Ok
	return
}

// ---------------------------------------------------------------------------
// Panes

@(private)
issue_id :: proc "contextless" (c: ^Controller) -> (Pane_Id, bool) {
	if c.ids_done {
		return 0, false
	}
	return c.next_id, true
}

// add_pane registers a fresh pane (title, kind, weight 1) and inserts it after
// the focused column, focusing it. The title is copied.
add_pane :: proc(c: ^Controller, kind: Pane_Kind, title: string, width: strip.Width_Spec) -> (res: Result) {
	res = add_pane_impl(c, kind, title, width)
	finish(c, &res)
	return
}

@(private)
add_pane_impl :: proc(c: ^Controller, kind: Pane_Kind, title: string, width: strip.Width_Spec) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if u8(kind) > u8(Pane_Kind.Custom) || u8(width.kind) > u8(strip.Width_Kind.Fixed) {
		res.status = .Invalid_Input
		return
	}
	id, ok := issue_id(c)
	if !ok {
		res.status = .Exhausted_Ids
		return
	}
	snap, _ := strip.snapshot(&c.s)
	if c.n + 1 > c.limits.panes ||
	   snap.columns + 1 > u64(c.limits.columns) ||
	   c.limits.stack < 1 ||
	   len(title) > c.limits.title_bytes - c.title_used {
		res.status = .Insufficient_Capacity
		return
	}
	// Stage the registry slot past the live count; publication is infallible.
	off := c.title_used
	copy(c.titles[off:off + len(title)], title)
	c.entries[c.n] = Entry{id = id, kind = kind, off = off, len = len(title)}
	c.weights[c.n] = layout.Id_Weight{id = id, weight = 1}
	if st := interrupt(c, &res); st != .Ok {
		res.status = st
		c.entries[c.n] = {}
		c.weights[c.n] = {}
		return
	}
	if st := commit_cmd(c, &res, strip.cmd_insert_column_after(id, width)); st != .Ok {
		c.entries[c.n] = {}
		c.weights[c.n] = {}
		res.status = st
		return
	}
	c.n += 1
	c.title_used += len(title)
	if id == max(u64) {
		c.ids_done = true
	} else {
		c.next_id = id + 1
	}
	res.has_id = true
	res.id = id
	res.consumed = true
	return
}

// open_pane activates a registered pane without replacing its data. An
// unregistered or stale ID is refused so it cannot bypass registration.
open_pane :: proc(c: ^Controller, id: Pane_Id) -> (res: Result) {
	res = open_pane_impl(c, id)
	finish(c, &res)
	return
}

@(private)
open_pane_impl :: proc(c: ^Controller, id: Pane_Id) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if find_entry(c, id) < 0 {
		res.status = .Invalid_Input
		return
	}
	if _, found := strip.find_pane(&c.s, id); !found {
		res.status = .Invalid_State
		return
	}
	if st := interrupt(c, &res); st != .Ok {
		res.status = st
		return
	}
	res.status = commit_cmd(c, &res, strip.cmd_open_adjacent(id, strip.proportion(1, 3)))
	res.has_id = true
	res.id = id
	res.consumed = res.status == .Ok
	return
}

// close_pane removes a pane and its metadata through the Pane_Removed event.
// A missing ID follows the reducer's no-op/recenter semantics.
close_pane :: proc(c: ^Controller, id: Pane_Id) -> (res: Result) {
	res = close_pane_impl(c, id)
	finish(c, &res)
	return
}

@(private)
close_pane_impl :: proc(c: ^Controller, id: Pane_Id) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if st := interrupt(c, &res); st != .Ok {
		res.status = st
		return
	}
	res.status = commit_cmd(c, &res, strip.cmd_close_pane(id))
	res.has_id = true
	res.id = id
	res.consumed = res.status == .Ok
	return
}

// ---------------------------------------------------------------------------
// Measurement

// measure supplies the logical screen origin, integer viewport width (at least
// 1), finite nonnegative height and an optional host clip.
measure :: proc(c: ^Controller, origin: gest.Pos, width: u64, height: f64, clip: Maybe(gest.Rect)) -> (res: Result) {
	res = measure_impl(c, origin, width, height, clip)
	finish(c, &res)
	return
}

@(private)
measure_impl :: proc(c: ^Controller, origin: gest.Pos, width: u64, height: f64, clip: Maybe(gest.Rect)) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if width < 1 || !layout.is_finite(height) || height < 0 || !coord_ok(origin.x) || !coord_ok(origin.y) {
		res.status = .Invalid_Input
		return
	}
	if cl, has := clip.?; has {
		// A clip is a real rectangle: finite with nonnegative extent.
		if !(coord_ok(cl.x) && coord_ok(cl.y) && coord_ok(cl.w) && coord_ok(cl.h) && cl.w >= 0 && cl.h >= 0) {
			res.status = .Invalid_Input
			return
		}
	}
	width_changed := !c.measured || width != c.vp
	geometry_changed := width_changed || height != c.height || origin != c.origin || clip != c.clip
	if !geometry_changed {
		return
	}
	// Chrome presses hold rectangles of the old geometry: end them.
	c.divider = {}
	c.header_drag = {}
	c.header_down = {}
	c.suppress_click = false
	// Cancel incompatible captures before changing their basis.
	if width_changed {
		if st := interrupt(c, &res); st != .Ok {
			res.status = st
			return
		}
	}
	first := !c.measured
	c.origin = origin
	c.clip = clip
	c.height = height
	c.measured = true
	c.hits_dirty = true
	c.visible_dirty = true
	bump_epoch(c)
	if width_changed {
		c.vp = width
		c.total_valid = false
		c.wheel_pending = false
		snap, _ := strip.snapshot(&c.s)
		if snap.columns > 0 {
			cap := sat_sub(sat_sub(strip.strip_width(&c.s, c.vp), c.s.gap), c.vp)
			if !first && snap.camera_x > cap {
				if st := commit_cmd(c, &res, strip.cmd_set_camera_x(cap)); st != .Ok {
					res.status = st
					return
				}
			}
			if st := commit_cmd(c, &res, strip.cmd_focus_column(snap.focus_column)); st != .Ok {
				res.status = st
				return
			}
			if first {
				after, _ := strip.snapshot(&c.s)
				layout.camera_set_position(&c.cam, layout.pos_from_u64(after.camera_x))
			}
		}
		if c.s.mode.kind == .Overview {
			if p, st := layout.overview_clamp(&c.s, c.vp, c.s.mode.zoom_pct, c.ov); st == .Ok {
				c.ov = p
			}
		}
	}
	note_motion(c)
	return
}
