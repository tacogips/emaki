#+build darwin
// Package space_editor binds live space planes to real rich_editor panels:
// one displayed stack, foremost-first routing, captured drags outside the
// plane, IME/caret rectangles mapped back to client space, camera gestures
// and flight, and version-1 snapshot save/load. Camera math, picking,
// shaping, composition and undo stay in odin/space, odin/rich_layout and
// odin/rich_editor; this package adds only the binding and routing layer.
// See design.md (frozen) and implementation.md.
//
// Ownership: Host is a noncopyable shell pointing at one heap Storage that
// holds the scene, scratch and every panel in place. All operations are
// serial on one owner thread and reject reentry with Busy. Text borrows
// returned by queries expire on the next host mutation or close. Style
// backing data (for example a named font) must outlive the host.
package space_editor

import "core:math"
import "core:mem"
import "core:unicode/utf8"
import space "../space"
import re "../rich_editor"
import rc "../rich_commands"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

Status :: enum u8 {
	Ok,
	Closed,
	Busy,
	Invalid,
	Stale,
	Hidden,
	Stale_Frame,
	Unfocused,
	Read_Only,
	Wrong_Pointer,
	Miss,
	Duplicate,
	Full,
	Exhausted,
	Out_Of_Memory,
	Panel_Error,
}

// Key names one plane for one host epoch. Only a successful load advances
// the epoch, so every key issued before a load is stale afterwards.
Key :: struct {
	epoch:  u64,
	serial: u64,
}

// Anchor is the host-level connector endpoint: element anchors carry a
// host Key (epoch plus serial), never a raw space.Handle, so a key from
// before a load cannot validate against a same-serial plane after it.
Anchor :: struct {
	kind:  space.Anchor_Kind,
	world: space.Vec3,
	key:   Key,
	u:     f64,
	v:     f64,
}

host_world_anchor :: proc "contextless" (p: space.Vec3) -> Anchor {
	return Anchor{kind = .World, world = p}
}

host_element_anchor :: proc "contextless" (key: Key, u := 0.5, v := 0.5) -> Anchor {
	return Anchor{kind = .Element, key = key, u = u, v = v}
}

// Connector is the host-level connector list element accepted by
// set_connectors; it is validated through lookup and converted to a
// space.Connector only after every element Key is current.
Connector :: struct {
	id:           u64,
	from:         Anchor,
	to:           Anchor,
	kind:         space.Connector_Kind,
	tangent0:     space.Vec3,
	tangent1:     space.Vec3,
	stroke_width: f64,
	color:        [4]f64,
}

// Body is the panel-local inset rectangle inside a plane, in plane-local
// units: left/top/right/bottom are nonnegative insets and units (b) is the
// uniform number of local units per panel point.
Body :: struct {
	left, top, right, bottom: f64,
	units:                    f64,
}

Token :: struct {
	epoch:    u64,
	revision: u64,
}

Capacities :: struct {
	planes: int,
	links:  int,
	spans:  int,
}

Flight :: struct {
	active:      bool,
	from:        space.Camera,
	to:          space.Camera,
	duration_ms: f64,
	elapsed_ms:  f64,
}

Bg_Kind :: enum u8 {
	Orbit,
	Pan,
	Pan_Anywhere,
}

Bg_Gesture :: struct {
	active: bool,
	kind:   Bg_Kind,
	pointer: u64,
	start:  space.Vec2,
	last:   space.Vec2,
}

Touch_State :: struct {
	ids:       [2]u64,
	pos:       [2]space.Vec2,
	count:     int,
	pinch:     bool,
	survivor:  u64, // consuming touch id after its partner lifts; 0 = none
	sep:       f64,
	mid:       space.Vec2,
	mode_editor: bool,
}

Binding :: struct {
	occupied:    bool,
	serial:      u64,
	handle:      space.Handle,
	body:        Body,
	panel:       re.Panel,
	read_only:   bool,
	last_gen:    u64,
	last_change: u64,
	focus_rev:   u64,
}

Storage :: struct {
	allocator:  mem.Allocator,
	scene:      space.Scene,
	scratch:    space.Scratch,
	bindings:   []Binding,
	// connector_scratch holds the space-level conversion of the last
	// validated host connector list; bounded by capacities.links and
	// allocated once at init/load, never grown.
	connector_scratch: []space.Connector,
	style:      re.Style,
	capacities: Capacities,
	epoch:      u64,
	revision:   u64,
	focus_rev:  u64,
	flight:     Flight,
	bg:         Bg_Gesture,
	touch:      Touch_State,
	panel_err:  re.Error,
}

Host :: struct {
	st:   ^Storage,
	busy: int,
}

// Interaction reports focus/capture as host keys (zero key when absent).
Interaction :: struct {
	focus:   Key,
	owner:   Key,
	pointer: u64,
}

Doc_Info :: struct {
	committed:  string,
	active:     string,
	selection:  rc.UTF16_Range,
	marked:     rc.Optional_Range,
	scroll_y:   f64,
	generation: u64,
	focused:    bool,
	dragging:   bool,
	read_only:  bool,
	visible:    bool,
	dirty:      bool,
	current:    bool,
}

finite :: proc "contextless" (v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

finite32 :: proc "contextless" (v: f32) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

bounded :: proc "contextless" (v: f64, limit: f64 = 1e9) -> bool {
	return finite(v) && abs(v) <= limit
}

alloc_ok :: proc($T: typeid, n: int) -> bool {
	return n >= 0 && (n == 0 || size_of(T) <= max(int) / n)
}

style_ok_local :: proc(s: re.Style) -> bool {
	f := s.font
	return(
		finite32(f.size) && f.size > 0 &&
		finite32(f.line_height) && f.line_height > 0 &&
		finite32(f.weight) && finite32(f.tracking) &&
		finite32(s.foreground[0]) && finite32(s.foreground[1]) && finite32(s.foreground[2]) && finite32(s.foreground[3]) &&
		finite32(s.caret[0]) && finite32(s.caret[1]) && finite32(s.caret[2]) && finite32(s.caret[3]) &&
		finite32(s.composition[0]) && finite32(s.composition[1]) && finite32(s.composition[2]) && finite32(s.composition[3]) &&
		finite32(s.gutter.size) && finite32(s.gutter.line_height) \
	)
}

map_space :: proc(st: space.Status) -> Status {
	switch st {
	case .Ok:
		return .Ok
	case .Invalid:
		return .Invalid
	case .Duplicate:
		return .Duplicate
	case .Stale:
		return .Stale
	case .Hidden:
		return .Hidden
	case .Busy:
		return .Busy
	case .Wrong_Pointer:
		return .Wrong_Pointer
	case .Full:
		return .Full
	case .Exhausted:
		return .Exhausted
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Miss:
		return .Miss
	}
	return .Invalid
}

map_panel :: proc(host: ^Host, e: re.Error) -> Status {
	if e == .None {
		return .Ok
	}
	if host != nil && host.st != nil {
		host.st.panel_err = e
	}
	#partial switch e {
	case .None:
		return .Ok
	case .Closed:
		return .Closed
	case .Busy:
		return .Busy
	case .Invalid:
		return .Invalid
	case .Overflow:
		return .Exhausted
	case .Allocation:
		return .Out_Of_Memory
	case .Stale:
		return .Stale
	}
	return .Panel_Error
}

// panel_error reports the rich_editor cause behind the last Panel_Error.
panel_error :: proc(host: ^Host) -> (re.Error, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return .None, sts
	}
	return st.panel_err, .Ok
}

live :: proc(host: ^Host) -> (^Storage, Status) {
	if host == nil {
		return nil, .Invalid
	}
	if host.st == nil {
		return nil, .Closed
	}
	return host.st, .Ok
}

enter :: proc(host: ^Host) -> Status {
	if host == nil {
		return .Invalid
	}
	if host.st == nil {
		return .Closed
	}
	if host.busy != 0 {
		return .Busy
	}
	host.busy = 1
	return .Ok
}

leave :: proc(host: ^Host) {
	if host != nil {
		host.busy = 0
	}
}

rev_ok :: proc(st: ^Storage) -> bool {
	return st.revision < max(u64)
}

bump_rev :: proc(st: ^Storage) {
	if st.revision < max(u64) {
		st.revision += 1
		// Stamp panel damage at the revision of the edit that caused
		// it, not at the next frame: two panels damaged in sequence
		// between frames keep distinct descending priorities.
		for i in 0 ..< len(st.bindings) {
			b := &st.bindings[i]
			if b.occupied {
				gen := re.state(&b.panel).generation
				if gen != b.last_gen {
					b.last_gen = gen
					b.last_change = st.revision
				}
			}
		}
	}
}

// panel_coord_ok guards the f32 narrowing boundary in rich_layout:
// panel coordinates must be finite and strictly below 1e7 in
// magnitude before they are narrowed (design.md:89-90).
panel_coord_ok :: proc "contextless" (v: f64) -> bool {
	return finite(v) && abs(v) < 1e7
}

panel_point_ok :: proc "contextless" (p: space.Vec2) -> bool {
	return panel_coord_ok(p.x) && panel_coord_ok(p.y)
}

gen_ok :: proc(p: ^re.Panel) -> bool {
	return re.state(p).generation < max(u64) - 32
}

find_binding :: proc(st: ^Storage, serial: u64) -> int {
	if serial == 0 {
		return -1
	}
	for b, i in st.bindings {
		if b.occupied && b.serial == serial {
			return i
		}
	}
	return -1
}

lookup :: proc(host: ^Host, key: Key) -> (int, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return -1, sts
	}
	if key.serial == 0 || key.epoch != st.epoch {
		return -1, .Stale
	}
	i := find_binding(st, key.serial)
	if i < 0 {
		return -1, .Stale
	}
	return i, .Ok
}

key_of :: proc(st: ^Storage, handle: space.Handle) -> Key {
	if handle == 0 {
		return {}
	}
	for b in st.bindings {
		if b.occupied && b.handle == handle {
			return Key{epoch = st.epoch, serial = b.serial}
		}
	}
	return {}
}

validate_body :: proc(body: Body, plane: space.Plane) -> Status {
	// A pose quaternion must be well-formed at this boundary even on
	// a billboard: zero or non-finite components are Invalid rather
	// than silently replaced when space stores the identity. The
	// 1e-12 norm floor mirrors space.normalize_plane for fixed planes.
	q := plane.orientation
	if !bounded(q.x) || !bounded(q.y) || !bounded(q.z) || !bounded(q.w) {
		return .Invalid
	}
	qnorm := math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
	if !finite(qnorm) || qnorm < 1e-12 {
		return .Invalid
	}
	if !bounded(body.left) || !bounded(body.top) || !bounded(body.right) || !bounded(body.bottom) {
		return .Invalid
	}
	if body.left < 0 || body.top < 0 || body.right < 0 || body.bottom < 0 {
		return .Invalid
	}
	if !finite(body.units) || body.units < 1e-6 || body.units > 1e6 {
		return .Invalid
	}
	rw := plane.width - body.left - body.right
	rh := plane.height - body.top - body.bottom
	if !finite(rw) || !finite(rh) || rw <= 0 || rh <= 0 {
		return .Invalid
	}
	pw := rw / body.units
	ph := rh / body.units
	if !finite(pw) || !finite(ph) || pw < 1 || pw > 1e6 || ph < 1 || ph > 1e6 {
		return .Invalid
	}
	if pw >= 1e7 || ph >= 1e7 {
		return .Invalid
	}
	return .Ok
}

panel_size :: proc(body: Body, plane: space.Plane) -> (f64, f64) {
	return (plane.width - body.left - body.right) / body.units, (plane.height - body.top - body.bottom) / body.units
}

panel_viewport :: proc(w, h: f64, focused: bool) -> re.Viewport {
	pw := int(math.ceil(w))
	ph := int(math.ceil(h))
	if pw < 1 {
		pw = 1
	}
	if ph < 1 {
		ph = 1
	}
	box := gpu.Rect{0, 0, w, h}
	return re.Viewport {
		bounds = box,
		clip = box,
		metrics = window.Metrics{width = w, height = h, scale = 1, pixel_w = pw, pixel_h = ph, revision = 1},
		focused = focused,
	}
}

plain_style :: proc(style: re.Style) -> re.Style {
	s := style
	s.gutter.enabled = false
	return s
}

// init starts epoch and revision at 1 and builds scene, scratch and the
// fixed binding array in one Storage. On failure it unwinds in reverse
// order and leaves the host zero, safe to close.
init :: proc(host: ^Host, allocator: mem.Allocator, capacities: Capacities, camera: space.Camera, viewport: space.Viewport, style: re.Style) -> Status {
	if host == nil {
		return .Invalid
	}
	if host.st != nil || host.busy != 0 {
		return .Busy
	}
	if allocator.procedure == nil {
		return .Invalid
	}
	if capacities.planes < 0 || capacities.links < 0 || capacities.spans < 0 {
		return .Invalid
	}
	if !alloc_ok(Storage, 1) || !alloc_ok(Binding, capacities.planes) || !alloc_ok(space.Connector, capacities.links) {
		return .Exhausted
	}
	if !style_ok_local(style) {
		return .Invalid
	}
	storage, aerr := new(Storage, allocator)
	if aerr != nil || storage == nil {
		return .Out_Of_Memory
	}
	storage.allocator = allocator
	storage.style = plain_style(style)
	storage.capacities = capacities
	storage.epoch = 1
	storage.revision = 1
	bindings, berr := make([]Binding, capacities.planes, allocator)
	if berr != nil {
		free(storage, allocator)
		return .Out_Of_Memory
	}
	storage.bindings = bindings
	conn_scratch, cerr := make([]space.Connector, capacities.links, allocator)
	if cerr != nil {
		delete(bindings, allocator)
		free(storage, allocator)
		return .Out_Of_Memory
	}
	storage.connector_scratch = conn_scratch
	if sst := space.init(&storage.scene, allocator, capacities.planes, capacities.links, camera, viewport); sst != .Ok {
		delete(conn_scratch, allocator)
		delete(bindings, allocator)
		free(storage, allocator)
		return map_space(sst)
	}
	if sst := space.scratch_init(&storage.scratch, allocator, capacities.planes, capacities.spans); sst != .Ok {
		space.destroy(&storage.scene)
		delete(conn_scratch, allocator)
		delete(bindings, allocator)
		free(storage, allocator)
		return map_space(sst)
	}
	host.st = storage
	host.busy = 0
	return .Ok
}

panels_quiet :: proc(st: ^Storage) -> bool {
	for b in st.bindings {
		if b.occupied && (b.panel.busy != 0 || b.panel.adapters != 0 || b.panel.media_attached) {
			return false
		}
	}
	return true
}

destroy_storage :: proc(st: ^Storage) {
	if st == nil {
		return
	}
	a := st.allocator
	for i in 0 ..< len(st.bindings) {
		if st.bindings[i].occupied {
			re.destroy(&st.bindings[i].panel)
		}
	}
	space.scratch_destroy(&st.scratch)
	space.destroy(&st.scene)
	if st.connector_scratch != nil {
		delete(st.connector_scratch, a)
	}
	if st.bindings != nil {
		delete(st.bindings, a)
	}
	free(st, a)
}

// close cancels gestures and flight and destroys every panel before
// scratch, scene and storage. Busy during active work leaves everything
// owned for retry. Zero after success; repeat closes return Ok.
close :: proc(host: ^Host) -> Status {
	if host == nil {
		return .Invalid
	}
	if host.st == nil {
		return .Ok
	}
	if host.busy != 0 {
		return .Busy
	}
	st := host.st
	if !panels_quiet(st) {
		return .Busy
	}
	st.flight = {}
	st.bg = {}
	st.touch = {}
	host.st = nil
	destroy_storage(st)
	return .Ok
}

current_epoch :: proc(host: ^Host) -> (u64, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return 0, sts
	}
	return st.epoch, .Ok
}

current_token :: proc(host: ^Host) -> (Token, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	return Token{epoch = st.epoch, revision = st.revision}, .Ok
}

capacities_of :: proc(host: ^Host) -> (Capacities, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	return st.capacities, .Ok
}

counts :: proc(host: ^Host) -> (live_count: int, capacity: int, st: Status) {
	s, sts := live(host)
	if sts != .Ok {
		return 0, 0, sts
	}
	n := 0
	for b in s.bindings {
		if b.occupied {
			n += 1
		}
	}
	return n, len(s.bindings), .Ok
}

// add stages a real panel (init, configure unfocused, layout) before the
// plane is published in the scene, then stores the returned serial without
// further fallible work. Any error destroys the staged panel only.
add :: proc(host: ^Host, plane: space.Plane, body: Body, text: string, read_only: bool) -> (Key, Status) {
	if sts := enter(host); sts != .Ok {
		return {}, sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return {}, .Exhausted
	}
	if !utf8.valid_string(text) {
		return {}, .Invalid
	}
	if bst := validate_body(body, plane); bst != .Ok {
		return {}, bst
	}
	slot := -1
	for b, i in st.bindings {
		if !b.occupied && slot < 0 {
			slot = i
		}
	}
	if slot < 0 {
		return {}, .Full
	}
	pw, ph := panel_size(body, plane)
	style := plain_style(st.style)
	b := &st.bindings[slot]
	b^ = {}
	if e := re.init(&b.panel, text, nil, style, st.allocator); e != .None {
		return {}, map_panel(host, e)
	}
	vp := panel_viewport(pw, ph, false)
	if r := re.configure(&b.panel, vp, style); r.err != .None {
		re.destroy(&b.panel)
		return {}, map_panel(host, r.err)
	}
	if e := re.layout(&b.panel); e != .None {
		re.destroy(&b.panel)
		return {}, map_panel(host, e)
	}
	handle, sst := space.add(&st.scene, plane)
	if sst != .Ok {
		re.destroy(&b.panel)
		b^ = {}
		return {}, map_space(sst)
	}
	b.occupied = true
	b.serial = u64(handle)
	b.handle = handle
	b.body = body
	b.read_only = read_only
	b.last_gen = re.state(&b.panel).generation
	bump_rev(st)
	return Key{epoch = st.epoch, serial = b.serial}, .Ok
}

// release_binding discards capture and provisional text for one panel in
// the design order: panel Up, space.cancel, Cancel while focused, then
// configure unfocused and space.blur. Dispatching Cancel before configure
// prevents configure's focus-loss path from accepting the preview.
release_binding :: proc(host: ^Host, st: ^Storage, idx: int) -> Status {
	b := &st.bindings[idx]
	first: Status = .Ok
	inter := space.interaction_of(&st.scene)
	if inter.owner == b.handle || b.panel.dragging {
		r := re.dispatch(&b.panel, re.Event{kind = .Up})
		if r.err != .None && first == .Ok {
			first = map_panel(host, r.err)
		}
		if inter.owner == b.handle {
			space.cancel(&st.scene)
		}
	}
	if b.panel.focused && b.panel.comp.active {
		r := re.dispatch(&b.panel, re.Event{kind = .Cancel})
		if r.err != .None && first == .Ok {
			first = map_panel(host, r.err)
		}
	}
	if b.panel.focused {
		plane, gst := space.get(&st.scene, b.handle)
		if gst == .Ok {
			pw, ph := panel_size(b.body, plane)
			r := re.configure(&b.panel, panel_viewport(pw, ph, false), plain_style(st.style))
			if r.err != .None && first == .Ok {
				first = map_panel(host, r.err)
			}
		}
	}
	if space.focus_of(&st.scene) == b.handle {
		space.blur(&st.scene)
	}
	return first
}

remove :: proc(host: ^Host, key: Key) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return lst
	}
	b := &st.bindings[idx]
	if b.panel.busy != 0 || b.panel.adapters != 0 || b.panel.media_attached {
		return .Busy
	}
	first := release_binding(host, st, idx)
	if sst := space.remove(&st.scene, b.handle); sst != .Ok {
		return map_space(sst)
	}
	re.destroy(&b.panel)
	b^ = {}
	bump_rev(st)
	return first
}

set_visible :: proc(host: ^Host, key: Key, visible: bool) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return lst
	}
	b := &st.bindings[idx]
	plane, gst := space.get(&st.scene, b.handle)
	if gst != .Ok {
		return map_space(gst)
	}
	if plane.visible == visible {
		return .Ok
	}
	first: Status = .Ok
	if !visible {
		// Hiding runs the multi-step release (Up, Cancel, configure)
		// on the panel: preflight its generation headroom before any
		// of that work starts, so exhaustion mutates nothing.
		if !gen_ok(&b.panel) {
			return .Exhausted
		}
		first = release_binding(host, st, idx)
	}
	if sst := space.set_visible(&st.scene, b.handle, visible); sst != .Ok {
		return first if first != .Ok else map_space(sst)
	}
	bump_rev(st)
	return first
}

// update changes a plane pose with dimensions fixed to the panel body.
update :: proc(host: ^Host, key: Key, plane: space.Plane) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return lst
	}
	b := &st.bindings[idx]
	cur, gst := space.get(&st.scene, b.handle)
	if gst != .Ok {
		return map_space(gst)
	}
	if plane.width != cur.width || plane.height != cur.height {
		return .Invalid
	}
	if bst := validate_body(b.body, plane); bst != .Ok {
		return bst
	}
	if sst := space.update(&st.scene, b.handle, plane); sst != .Ok {
		return map_space(sst)
	}
	bump_rev(st)
	return .Ok
}

// host_anchor_shape mirrors the space anchor shape gate for a host
// anchor whose element Key has already been validated by lookup.
host_anchor_shape_ok :: proc "contextless" (a: Anchor) -> bool {
	if a.kind == .World {
		return bounded(a.world.x) && bounded(a.world.y) && bounded(a.world.z)
	}
	return bounded(a.u) && bounded(a.v)
}

host_connector_shape_ok :: proc "contextless" (c: Connector) -> bool {
	if c.id == 0 {
		return false
	}
	if !host_anchor_shape_ok(c.from) || !host_anchor_shape_ok(c.to) {
		return false
	}
	if c.kind != .Straight && c.kind != .Cubic {
		return false
	}
	if !bounded(c.tangent0.x) || !bounded(c.tangent0.y) || !bounded(c.tangent0.z) ||
	   !bounded(c.tangent1.x) || !bounded(c.tangent1.y) || !bounded(c.tangent1.z) {
		return false
	}
	if !finite(c.stroke_width) || !(c.stroke_width > 0) || c.stroke_width > 1e9 {
		return false
	}
	for ch in c.color {
		if !finite(ch) || ch < 0 || ch > 1 {
			return false
		}
	}
	return true
}

convert_anchor :: proc(st: ^Storage, a: Anchor) -> space.Anchor {
	if a.kind == .World {
		return space.world_anchor(a.world)
	}
	idx := find_binding(st, a.key.serial)
	return space.element_anchor(st.bindings[idx].handle, a.u, a.v)
}

set_connectors :: proc(host: ^Host, list: []Connector) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return .Exhausted
	}
	// Every element anchor carries a host Key: validate both epoch
	// and serial through lookup before converting. A pre-load key
	// whose serial happens to be live again in the new epoch is
	// Stale here, because lookup checks the epoch field too. Per
	// item, shape is Invalid, then keys are Stale, then duplicate
	// ids are Duplicate; an over-capacity list is Full only after
	// every item passes those checks, and the scene re-validates
	// the converted list as a whole before publishing.
	for c, i in list {
		if !host_connector_shape_ok(c) {
			return .Invalid
		}
		for a in ([2]Anchor{c.from, c.to}) {
			if a.kind != .World && a.kind != .Element {
				return .Invalid
			}
			if a.kind == .Element {
				if _, lst := lookup(host, a.key); lst != .Ok {
					return lst
				}
			}
		}
		for j in 0 ..< i {
			if list[j].id == c.id {
				return .Duplicate
			}
		}
	}
	if len(list) > st.capacities.links {
		return .Full
	}
	for c, i in list {
		st.connector_scratch[i] = space.Connector {
			id = c.id,
			from = convert_anchor(st, c.from),
			to = convert_anchor(st, c.to),
			kind = c.kind,
			tangent0 = c.tangent0,
			tangent1 = c.tangent1,
			stroke_width = c.stroke_width,
			color = c.color,
		}
	}
	if sst := space.set_connectors(&st.scene, st.connector_scratch[:len(list)]); sst != .Ok {
		return map_space(sst)
	}
	bump_rev(st)
	return .Ok
}

get_plane :: proc(host: ^Host, key: Key) -> (space.Plane, Status) {
	_, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return {}, lst
	}
	st := host.st
	plane, gst := space.get(&st.scene, st.bindings[idx].handle)
	return plane, map_space(gst)
}

body_of :: proc(host: ^Host, key: Key) -> (Body, Status) {
	if _, sts := live(host); sts != .Ok {
		return {}, sts
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return {}, lst
	}
	return host.st.bindings[idx].body, .Ok
}

enumerate :: proc(host: ^Host, out: []Key) -> (int, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return 0, sts
	}
	// Collect live serials in ascending order by repeated minimum scan;
	// capacities are fixed at init, so no allocation is needed here.
	live_n := 0
	for b in st.bindings {
		if b.occupied {
			live_n += 1
		}
	}
	prev: u64 = 0
	written := 0
	for written < live_n {
		best: u64 = max(u64)
		for b in st.bindings {
			if b.occupied && b.serial > prev && b.serial < best {
				best = b.serial
			}
		}
		if best == max(u64) {
			break
		}
		if written < len(out) {
			out[written] = Key{epoch = st.epoch, serial = best}
		}
		prev = best
		written += 1
	}
	if written > len(out) {
		return len(out), .Full
	}
	return written, .Ok
}

issued :: proc(host: ^Host) -> (u64, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return 0, sts
	}
	return space.issued_of(&st.scene), .Ok
}

camera :: proc(host: ^Host) -> (space.Camera, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	return space.camera_of(&st.scene), .Ok
}

viewport :: proc(host: ^Host) -> (space.Viewport, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	return space.viewport_of(&st.scene), .Ok
}

connector_count :: proc(host: ^Host) -> (int, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return 0, sts
	}
	return space.connector_count(&st.scene), .Ok
}

connector_at :: proc(host: ^Host, index: int) -> (space.Connector, bool) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, false
	}
	return space.connector_at(&st.scene, index)
}

interaction :: proc(host: ^Host) -> (Interaction, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	inter := space.interaction_of(&st.scene)
	return Interaction{focus = key_of(st, inter.focus), owner = key_of(st, inter.owner), pointer = inter.pointer}, .Ok
}

focus_revision :: proc(host: ^Host, key: Key) -> (u64, Status) {
	if _, sts := live(host); sts != .Ok {
		return 0, sts
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return 0, lst
	}
	return host.st.bindings[idx].focus_rev, .Ok
}

document :: proc(host: ^Host, key: Key) -> (Doc_Info, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return {}, lst
	}
	b := &st.bindings[idx]
	plane, _ := space.get(&st.scene, b.handle)
	pst := re.state(&b.panel)
	active := rc.text(&b.panel.cmds)
	if b.panel.comp.active {
		active = rc.text(&b.panel.preview)
	}
	return Doc_Info {
		committed = rc.text(&b.panel.cmds),
		active = active,
		selection = re.selected_range(&b.panel),
		marked = re.marked_range(&b.panel),
		scroll_y = f64(pst.scroll_y),
		generation = pst.generation,
		focused = pst.focused,
		dragging = pst.dragging,
		read_only = b.read_only,
		visible = plane.visible,
		dirty = pst.dirty,
		current = pst.current,
	}, .Ok
}

committed_text :: proc(host: ^Host, key: Key) -> (string, Status) {
	d, sts := document(host, key)
	if sts != .Ok {
		return "", sts
	}
	return d.committed, .Ok
}

active_text :: proc(host: ^Host, key: Key) -> (string, Status) {
	d, sts := document(host, key)
	if sts != .Ok {
		return "", sts
	}
	return d.active, .Ok
}

// panel_point converts client space (including the viewport origin) to
// panel points: space.to_local, then subtract insets and divide by units.
panel_point :: proc(host: ^Host, key: Key, client: space.Vec2) -> (space.Vec2, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return {}, lst
	}
	b := &st.bindings[idx]
	local, sst := space.to_local(&st.scene, b.handle, client)
	if sst != .Ok {
		return {}, map_space(sst)
	}
	p := space.Vec2{(local.x - b.body.left) / b.body.units, (local.y - b.body.top) / b.body.units}
	if !panel_point_ok(p) {
		return {}, .Miss
	}
	return p, .Ok
}

// client_point applies the inverse body transform, then space.to_client.
client_point :: proc(host: ^Host, key: Key, panel: space.Vec2) -> (space.Vec2, Status) {
	st, sts := live(host)
	if sts != .Ok {
		return {}, sts
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return {}, lst
	}
	b := &st.bindings[idx]
	if !panel_point_ok(panel) {
		return {}, .Invalid
	}
	local_x := panel.x * b.body.units + b.body.left
	local_y := panel.y * b.body.units + b.body.top
	client, sst := space.to_client(&st.scene, b.handle, space.Vec2{local_x, local_y})
	if sst != .Ok {
		return {}, map_space(sst)
	}
	return client, .Ok
}

in_body :: proc(body: Body, plane: space.Plane, local: space.Vec2) -> bool {
	rw := plane.width - body.left - body.right
	rh := plane.height - body.top - body.bottom
	return local.x >= body.left && local.x < body.left + rw && local.y >= body.top && local.y < body.top + rh
}

panel_from_local :: proc(body: Body, local: space.Vec2) -> space.Vec2 {
	return space.Vec2{(local.x - body.left) / body.units, (local.y - body.top) / body.units}
}

local_from_panel :: proc(body: Body, panel: space.Vec2) -> space.Vec2 {
	return space.Vec2{panel.x * body.units + body.left, panel.y * body.units + body.top}
}
