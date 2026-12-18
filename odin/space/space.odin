package space

// Portable spatial scenes: explicit camera projection, plane mapping,
// one-stack paint ordering, picking and CPU connector clipping.
// Headless Odin base/core only. See design.md (frozen) and implementation.md.

import "core:math"
import "core:mem"

PI :: 3.14159265358979323846
COORD_LIMIT :: 1e9
MIN_DIM :: 1e-6

Vec2 :: struct {
	x, y: f64,
}

Vec3 :: struct {
	x, y, z: f64,
}

Quat :: struct {
	x, y, z, w: f64,
}

Handle :: distinct u64

Status :: enum u8 {
	Ok,
	Invalid,
	Duplicate,
	Stale,
	Hidden,
	Busy,
	Wrong_Pointer,
	Full,
	Exhausted,
	Out_Of_Memory,
	Miss,
}

Projection_Kind :: enum u8 {
	Perspective,
	Orthographic,
}

Camera :: struct {
	projection: Projection_Kind,
	target:     Vec3,
	yaw_deg:    f64,
	pitch_deg:  f64,
	distance:   f64,
	fov_deg:    f64,
	near:       f64,
	far:        f64,
}

Viewport :: struct {
	origin: Vec2,
	width:  f64,
	height: f64,
}

// Plane is a rectangle in local coordinates [0,width] x [0,height].
// Billboard planes face the camera (axes R,U); fixed planes rotate +X,+Y by
// the unit quaternion (normalised on entry, stored xyzw). Billboard planes
// ignore orientation and store the identity quaternion.
Plane :: struct {
	centre:      Vec3,
	orientation: Quat,
	width:       f64,
	height:      f64,
	scale:       f64,
	visible:     bool,
	billboard:   bool,
}

Anchor_Kind :: enum u8 {
	World,
	Element,
}

Anchor :: struct {
	kind:   Anchor_Kind,
	world:  Vec3,
	handle: Handle,
	u:      f64,
	v:      f64,
}

Connector_Kind :: enum u8 {
	Straight,
	Cubic,
}

Connector :: struct {
	id:           u64,
	from:         Anchor,
	to:           Anchor,
	kind:         Connector_Kind,
	tangent0:     Vec3,
	tangent1:     Vec3,
	stroke_width: f64,
	color:        [4]f64,
}

world_anchor :: proc "contextless" (p: Vec3) -> Anchor {
	return Anchor{kind = .World, world = p}
}

element_anchor :: proc "contextless" (h: Handle, u := 0.5, v := 0.5) -> Anchor {
	return Anchor{kind = .Element, handle = h, u = u, v = v}
}

Interaction :: struct {
	focus:   Handle,
	owner:   Handle,
	pointer: u64,
}

default_camera :: proc "contextless" () -> Camera {
	return Camera {
		projection = .Perspective,
		target = {},
		yaw_deg = 0,
		pitch_deg = 0,
		distance = 1200,
		fov_deg = 45,
		near = 10,
		far = 100000,
	}
}

// ---------------------------------------------------------------------------
// Owners. Scene, Scratch and Snapshot are noncopyable single-threaded
// owners: keep each at a stable address, initialise once, destroy once
// (destroy is idempotent). A shallow copy is rejected by every operation.

SCENE_MAGIC :: u64(0x535041434553434e)
SCRATCH_MAGIC :: u64(0x5350414345534352)
SNAPSHOT_MAGIC :: u64(0x535041434553534e)

Slot :: struct {
	occupied: bool,
	serial:   u64,
	plane:    Plane,
}

Scene :: struct {
	allocator:    mem.Allocator,
	slots:        []Slot,
	links:        []Connector,
	link_count:   int,
	camera:       Camera,
	viewport:     Viewport,
	issued:       u64,
	focus_handle: Handle,
	owner_handle: Handle,
	pointer_id:   u64,
	magic:        u64,
	self:         ^Scene,
}

Snapshot_Plane :: struct {
	serial: u64,
	plane:  Plane,
}

Snapshot :: struct {
	version:    u32,
	camera:     Camera,
	issued:     u64,
	planes:     []Snapshot_Plane,
	connectors: []Connector,
	allocator:  mem.Allocator,
	magic:      u64,
}

// ---------------------------------------------------------------------------
// Small numeric helpers (package-private).

@(private = "package")
finite :: proc "contextless" (v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

@(private = "package")
bounded :: proc "contextless" (v: f64, limit: f64 = COORD_LIMIT) -> bool {
	return finite(v) && abs(v) <= limit
}

@(private = "package")
vec2_bounded :: proc "contextless" (v: Vec2) -> bool {
	return bounded(v.x) && bounded(v.y)
}

@(private = "package")
vec3_bounded :: proc "contextless" (v: Vec3) -> bool {
	return bounded(v.x) && bounded(v.y) && bounded(v.z)
}

@(private = "package")
clamp_f :: proc "contextless" (v, lo, hi: f64) -> f64 {
	return min(max(v, lo), hi)
}

@(private = "package")
wrap_yaw :: proc "contextless" (yaw: f64) -> f64 {
	r := math.mod(yaw, 360)
	if r <= -180 {
		r += 360
	}
	if r > 180 {
		r -= 360
	}
	if r >= 360 {
		r -= 360
	}
	if r < -360 {
		r += 360
	}
	return r
}

@(private = "package")
zero_allocator :: proc "contextless" (a: mem.Allocator) -> bool {
	return a.procedure == nil
}

@(private = "package")
valid_scene :: proc "contextless" (s: ^Scene) -> bool {
	return s != nil && s.magic == SCENE_MAGIC && s.self == s
}

// alloc_size_ok reports whether n elements of T fit in an int byte size.
// Callers check every buffer before the first allocation (design.md).
@(private = "package")
alloc_size_ok :: proc($T: typeid, n: int) -> bool {
	return n >= 0 && (n == 0 || size_of(T) <= max(int) / n)
}

@(private = "package")
alloc_checked :: proc($T: typeid, n: int, a: mem.Allocator) -> ([]T, Status) {
	if n < 0 {
		return nil, .Invalid
	}
	if n > 0 && size_of(T) > max(int) / n {
		return nil, .Exhausted
	}
	if n == 0 {
		return nil, .Ok
	}
	buf, err := make([]T, n, a)
	if err != nil {
		return nil, .Out_Of_Memory
	}
	return buf, .Ok
}

@(private = "package")
free_slice :: proc(buf: []$T, a: mem.Allocator) {
	if buf != nil && a.procedure != nil {
		delete(buf, a)
	}
}

// ---------------------------------------------------------------------------
// Validation. Normalisers return a canonical copy or .Invalid; callers
// publish nothing on failure (failed edits preserve all state).

@(private = "package")
normalize_camera :: proc(cam: Camera) -> (Camera, Status) {
	if cam.projection != .Perspective && cam.projection != .Orthographic {
		return {}, .Invalid
	}
	if !vec3_bounded(cam.target) || !bounded(cam.yaw_deg) || !bounded(cam.pitch_deg) {
		return {}, .Invalid
	}
	if !finite(cam.distance) || cam.distance < MIN_DIM || cam.distance > COORD_LIMIT {
		return {}, .Invalid
	}
	if !finite(cam.fov_deg) || cam.fov_deg < 1 || cam.fov_deg > 170 {
		return {}, .Invalid
	}
	if !finite(cam.near) || cam.near < MIN_DIM {
		return {}, .Invalid
	}
	if !finite(cam.far) || !(cam.far > cam.near) || cam.far > COORD_LIMIT {
		return {}, .Invalid
	}
	out := cam
	out.yaw_deg = wrap_yaw(cam.yaw_deg)
	out.pitch_deg = clamp_f(cam.pitch_deg, -89, 89)
	return out, .Ok
}

@(private = "package")
validate_viewport :: proc(vp: Viewport) -> Status {
	if !vec2_bounded(vp.origin) {
		return .Invalid
	}
	if !finite(vp.width) || vp.width < MIN_DIM || vp.width > COORD_LIMIT {
		return .Invalid
	}
	if !finite(vp.height) || vp.height < MIN_DIM || vp.height > COORD_LIMIT {
		return .Invalid
	}
	return .Ok
}

@(private = "package")
normalize_plane :: proc(p: Plane) -> (Plane, Status) {
	if !vec3_bounded(p.centre) {
		return {}, .Invalid
	}
	if !finite(p.width) || p.width < MIN_DIM || p.width > COORD_LIMIT {
		return {}, .Invalid
	}
	if !finite(p.height) || p.height < MIN_DIM || p.height > COORD_LIMIT {
		return {}, .Invalid
	}
	if !finite(p.scale) || p.scale < MIN_DIM || p.scale > COORD_LIMIT {
		return {}, .Invalid
	}
	sw := p.width * p.scale
	sh := p.height * p.scale
	if !finite(sw) || sw < MIN_DIM || sw > COORD_LIMIT {
		return {}, .Invalid
	}
	if !finite(sh) || sh < MIN_DIM || sh > COORD_LIMIT {
		return {}, .Invalid
	}
	out := p
	if p.billboard {
		out.orientation = Quat{0, 0, 0, 1}
	} else {
		q := p.orientation
		if !bounded(q.x) || !bounded(q.y) || !bounded(q.z) || !bounded(q.w) {
			return {}, .Invalid
		}
		norm := math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
		if !finite(norm) || norm < 1e-12 {
			return {}, .Invalid
		}
		out.orientation = Quat{q.x / norm, q.y / norm, q.z / norm, q.w / norm}
	}
	return out, .Ok
}

@(private = "package")
validate_anchor_shape :: proc(a: Anchor) -> Status {
	if a.kind != .World && a.kind != .Element {
		return .Invalid
	}
	if a.kind == .World {
		if !vec3_bounded(a.world) {
			return .Invalid
		}
	} else {
		if !bounded(a.u) || !bounded(a.v) {
			return .Invalid
		}
	}
	return .Ok
}

@(private = "package")
validate_connector_shape :: proc(c: Connector) -> Status {
	if c.id == 0 {
		return .Invalid
	}
	if validate_anchor_shape(c.from) != .Ok || validate_anchor_shape(c.to) != .Ok {
		return .Invalid
	}
	if c.kind != .Straight && c.kind != .Cubic {
		return .Invalid
	}
	if !vec3_bounded(c.tangent0) || !vec3_bounded(c.tangent1) {
		return .Invalid
	}
	if !finite(c.stroke_width) || !(c.stroke_width > 0) || c.stroke_width > COORD_LIMIT {
		return .Invalid
	}
	for ch in c.color {
		if !finite(ch) || ch < 0 || ch > 1 {
			return .Invalid
		}
	}
	return .Ok
}

// ---------------------------------------------------------------------------
// Lifecycle.

init :: proc(s: ^Scene, allocator: mem.Allocator, plane_capacity, link_capacity: int, camera: Camera, viewport: Viewport) -> Status {
	if s == nil || s.magic != 0 {
		return .Invalid
	}
	if zero_allocator(allocator) {
		return .Invalid
	}
	if plane_capacity < 0 || link_capacity < 0 {
		return .Invalid
	}
	cam, cst := normalize_camera(camera)
	if cst != .Ok {
		return cst
	}
	if vst := validate_viewport(viewport); vst != .Ok {
		return vst
	}
	if !alloc_size_ok(Slot, plane_capacity) || !alloc_size_ok(Connector, link_capacity) {
		return .Exhausted
	}
	slots, ast := alloc_checked(Slot, plane_capacity, allocator)
	if ast != .Ok {
		return ast
	}
	links, lst := alloc_checked(Connector, link_capacity, allocator)
	if lst != .Ok {
		free_slice(slots, allocator)
		return lst
	}
	s^ = Scene {
		allocator = allocator,
		slots = slots,
		links = links,
		camera = cam,
		viewport = viewport,
		magic = SCENE_MAGIC,
		self = s,
	}
	return .Ok
}

destroy :: proc(s: ^Scene) {
	if s == nil {
		return
	}
	if s.magic == SCENE_MAGIC && s.self == s {
		free_slice(s.slots, s.allocator)
		free_slice(s.links, s.allocator)
	}
	s^ = {}
}

// ---------------------------------------------------------------------------
// Plane storage. Handles are insertion serials (starting at 1); slot reuse
// never revives a handle.

@(private = "package")
find_slot :: proc(s: ^Scene, h: Handle) -> int {
	if h == 0 {
		return -1
	}
	for slot, i in s.slots {
		if slot.occupied && slot.serial == u64(h) {
			return i
		}
	}
	return -1
}

add :: proc(s: ^Scene, plane: Plane) -> (Handle, Status) {
	if !valid_scene(s) {
		return 0, .Invalid
	}
	np, pst := normalize_plane(plane)
	if pst != .Ok {
		return 0, pst
	}
	free_idx := -1
	for slot, i in s.slots {
		if !slot.occupied {
			free_idx = i
			break
		}
	}
	if free_idx < 0 {
		return 0, .Full
	}
	if s.issued == max(u64) {
		return 0, .Exhausted
	}
	s.issued += 1
	s.slots[free_idx] = Slot{occupied = true, serial = s.issued, plane = np}
	return Handle(s.issued), .Ok
}

get :: proc(s: ^Scene, h: Handle) -> (Plane, Status) {
	if !valid_scene(s) {
		return {}, .Invalid
	}
	i := find_slot(s, h)
	if i < 0 {
		return {}, .Stale
	}
	return s.slots[i].plane, .Ok
}

update :: proc(s: ^Scene, h: Handle, geometry: Plane) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	i := find_slot(s, h)
	if i < 0 {
		return .Stale
	}
	np, pst := normalize_plane(geometry)
	if pst != .Ok {
		return pst
	}
	np.visible = s.slots[i].plane.visible
	s.slots[i].plane = np
	return .Ok
}

@(private = "package")
clear_owner_matches :: proc(s: ^Scene, h: Handle) {
	if s.focus_handle == h {
		s.focus_handle = 0
	}
	if s.owner_handle == h {
		s.owner_handle = 0
		s.pointer_id = 0
	}
}

set_visible :: proc(s: ^Scene, h: Handle, visible: bool) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	i := find_slot(s, h)
	if i < 0 {
		return .Stale
	}
	if s.slots[i].plane.visible == visible {
		return .Ok
	}
	s.slots[i].plane.visible = visible
	if !visible {
		clear_owner_matches(s, h)
	}
	return .Ok
}

remove :: proc(s: ^Scene, h: Handle) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	i := find_slot(s, h)
	if i < 0 {
		return .Stale
	}
	s.slots[i] = Slot{}
	clear_owner_matches(s, h)
	kept := 0
	for kept < s.link_count {
		c := s.links[kept]
		incident := (c.from.kind == .Element && c.from.handle == h) || (c.to.kind == .Element && c.to.handle == h)
		if incident {
			for j := kept; j + 1 < s.link_count; j += 1 {
				s.links[j] = s.links[j + 1]
			}
			s.link_count -= 1
			s.links[s.link_count] = Connector{}
		} else {
			kept += 1
		}
	}
	return .Ok
}

// ---------------------------------------------------------------------------
// Queries by value.

issued_of :: proc(s: ^Scene) -> u64 {
	if !valid_scene(s) {
		return 0
	}
	return s.issued
}

counts :: proc(s: ^Scene) -> (live: int, capacity: int) {
	if !valid_scene(s) {
		return 0, 0
	}
	for slot in s.slots {
		if slot.occupied {
			live += 1
		}
	}
	return live, len(s.slots)
}

camera_of :: proc(s: ^Scene) -> Camera {
	if !valid_scene(s) {
		return {}
	}
	return s.camera
}

viewport_of :: proc(s: ^Scene) -> Viewport {
	if !valid_scene(s) {
		return {}
	}
	return s.viewport
}

slot_at :: proc(s: ^Scene, index: int) -> (Handle, Plane, bool) {
	if !valid_scene(s) || index < 0 || index >= len(s.slots) {
		return 0, {}, false
	}
	slot := s.slots[index]
	if !slot.occupied {
		return 0, {}, false
	}
	return Handle(slot.serial), slot.plane, true
}

connector_count :: proc(s: ^Scene) -> int {
	if !valid_scene(s) {
		return 0
	}
	return s.link_count
}

connector_at :: proc(s: ^Scene, index: int) -> (Connector, bool) {
	if !valid_scene(s) || index < 0 || index >= s.link_count {
		return {}, false
	}
	return s.links[index], true
}

interaction_of :: proc(s: ^Scene) -> Interaction {
	if !valid_scene(s) {
		return {}
	}
	return Interaction{focus = s.focus_handle, owner = s.owner_handle, pointer = s.pointer_id}
}

focus_of :: proc(s: ^Scene) -> Handle {
	return interaction_of(s).focus
}

owner_of :: proc(s: ^Scene) -> Handle {
	return interaction_of(s).owner
}

pointer_of :: proc(s: ^Scene) -> u64 {
	return interaction_of(s).pointer
}

// ---------------------------------------------------------------------------
// Connectors: complete-list replacement, validated before publishing.

set_connectors :: proc(s: ^Scene, list: []Connector) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	for c, i in list {
		if st := validate_connector_shape(c); st != .Ok {
			return st
		}
		for j in 0 ..< i {
			if list[j].id == c.id {
				return .Duplicate
			}
		}
	}
	for c in list {
		for a in ([2]Anchor{c.from, c.to}) {
			if a.kind == .Element && find_slot(s, a.handle) < 0 {
				return .Stale
			}
		}
	}
	if len(list) > len(s.links) {
		return .Full
	}
	for c, i in list {
		s.links[i] = c
	}
	s.link_count = len(list)
	return .Ok
}

// ---------------------------------------------------------------------------
// Camera edits. orbit angles are degrees; pan deltas are client pixels.

set_camera :: proc(s: ^Scene, camera: Camera) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	nc, st := normalize_camera(camera)
	if st != .Ok {
		return st
	}
	s.camera = nc
	return .Ok
}

resize :: proc(s: ^Scene, viewport: Viewport) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	if st := validate_viewport(viewport); st != .Ok {
		return st
	}
	s.viewport = viewport
	return .Ok
}

orbit :: proc(s: ^Scene, dyaw_deg, dpitch_deg: f64) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	if !bounded(dyaw_deg) || !bounded(dpitch_deg) {
		return .Invalid
	}
	s.camera.yaw_deg = wrap_yaw(s.camera.yaw_deg + dyaw_deg)
	s.camera.pitch_deg = clamp_f(s.camera.pitch_deg + dpitch_deg, -89, 89)
	return .Ok
}

zoom :: proc(s: ^Scene, factor: f64) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	if !finite(factor) || factor < MIN_DIM || factor > COORD_LIMIT {
		return .Invalid
	}
	s.camera.distance = clamp_f(s.camera.distance * factor, MIN_DIM, COORD_LIMIT)
	return .Ok
}

// pan is defined in geometry.odin (needs the camera basis).

// ---------------------------------------------------------------------------
// Interaction: one capture. Precedence for down is Stale, then Hidden, then
// Busy, then a zero pointer (.Invalid). Positive pointer IDs only: up
// rejects pointer zero with .Invalid before any state check; an unmatched
// nonzero up (including while idle) is .Wrong_Pointer.

focus :: proc(s: ^Scene, h: Handle) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	i := find_slot(s, h)
	if i < 0 {
		return .Stale
	}
	if !s.slots[i].plane.visible {
		return .Hidden
	}
	s.focus_handle = h
	return .Ok
}

blur :: proc(s: ^Scene) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	s.focus_handle = 0
	return .Ok
}

down :: proc(s: ^Scene, h: Handle, pointer: u64) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	i := find_slot(s, h)
	if i < 0 {
		return .Stale
	}
	if !s.slots[i].plane.visible {
		return .Hidden
	}
	if s.pointer_id != 0 {
		return .Busy
	}
	if pointer == 0 {
		return .Invalid
	}
	s.owner_handle = h
	s.pointer_id = pointer
	s.focus_handle = h
	return .Ok
}

up :: proc(s: ^Scene, pointer: u64) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	if pointer == 0 {
		return .Invalid
	}
	if s.pointer_id != 0 && pointer == s.pointer_id {
		s.owner_handle = 0
		s.pointer_id = 0
		return .Ok
	}
	return .Wrong_Pointer
}

cancel :: proc(s: ^Scene) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	s.owner_handle = 0
	s.pointer_id = 0
	return .Ok
}

// ---------------------------------------------------------------------------
// Snapshot (version 1) and restore into a fresh owner. Focus, capture and
// viewport are transient/host-owned and are not restored.

snapshot :: proc(s: ^Scene, allocator: mem.Allocator) -> (Snapshot, Status) {
	if !valid_scene(s) {
		return {}, .Invalid
	}
	if zero_allocator(allocator) {
		return {}, .Invalid
	}
	live, _ := counts(s)
	planes, pst := alloc_checked(Snapshot_Plane, live, allocator)
	if pst != .Ok {
		return {}, pst
	}
	n := 0
	for slot in s.slots {
		if slot.occupied {
			planes[n] = Snapshot_Plane{serial = slot.serial, plane = slot.plane}
			n += 1
		}
	}
	// Serial order (insertion sort; slot order can differ after reuse).
	for i in 1 ..< n {
		key := planes[i]
		j := i
		for j > 0 && planes[j - 1].serial > key.serial {
			planes[j] = planes[j - 1]
			j -= 1
		}
		planes[j] = key
	}
	links, lst := alloc_checked(Connector, s.link_count, allocator)
	if lst != .Ok {
		free_slice(planes, allocator)
		return {}, lst
	}
	for i in 0 ..< s.link_count {
		links[i] = s.links[i]
	}
	return Snapshot {
		version = 1,
		camera = s.camera,
		issued = s.issued,
		planes = planes,
		connectors = links,
		allocator = allocator,
		magic = SNAPSHOT_MAGIC,
	}, .Ok
}

snapshot_destroy :: proc(snap: ^Snapshot) {
	if snap == nil {
		return
	}
	if snap.magic == SNAPSHOT_MAGIC {
		free_slice(snap.planes, snap.allocator)
		free_slice(snap.connectors, snap.allocator)
	}
	snap^ = {}
}

restore :: proc(snap: ^Snapshot, out: ^Scene, allocator: mem.Allocator, plane_capacity, link_capacity: int, viewport: Viewport) -> Status {
	if out == nil || out.magic != 0 {
		return .Invalid
	}
	if snap == nil || snap.magic != SNAPSHOT_MAGIC {
		return .Invalid
	}
	if zero_allocator(allocator) || plane_capacity < 0 || link_capacity < 0 {
		return .Invalid
	}
	if snap.version != 1 {
		return .Invalid
	}
	cam, cst := normalize_camera(snap.camera)
	if cst != .Ok {
		return cst
	}
	if vst := validate_viewport(viewport); vst != .Ok {
		return vst
	}
	// Validate planes and serial uniqueness before publishing anything.
	for sp, i in snap.planes {
		if sp.serial == 0 || sp.serial > snap.issued {
			return .Invalid
		}
		if _, pst := normalize_plane(sp.plane); pst != .Ok {
			return pst
		}
		for j in 0 ..< i {
			if snap.planes[j].serial == sp.serial {
				return .Invalid
			}
		}
	}
	for c, i in snap.connectors {
		if st := validate_connector_shape(c); st != .Ok {
			return st
		}
		for j in 0 ..< i {
			if snap.connectors[j].id == c.id {
				return .Duplicate
			}
		}
	}
	for c in snap.connectors {
		for a in ([2]Anchor{c.from, c.to}) {
			if a.kind == .Element {
				found := false
				for sp in snap.planes {
					if sp.serial == u64(a.handle) {
						found = true
						break
					}
				}
				if !found {
					return .Stale
				}
			}
		}
	}
	if len(snap.planes) > plane_capacity || len(snap.connectors) > link_capacity {
		return .Full
	}
	if !alloc_size_ok(Slot, plane_capacity) || !alloc_size_ok(Connector, link_capacity) {
		return .Exhausted
	}
	slots, ast := alloc_checked(Slot, plane_capacity, allocator)
	if ast != .Ok {
		return ast
	}
	links, lst := alloc_checked(Connector, link_capacity, allocator)
	if lst != .Ok {
		free_slice(slots, allocator)
		return lst
	}
	// Rebuild slots in serial order: repeatedly take the smallest unused.
	slot_i := 0
	for placed in 0 ..< len(snap.planes) {
		best := -1
		for sp, i in snap.planes {
			already := false
			for k in 0 ..< placed {
				if slots[k].occupied && slots[k].serial == sp.serial {
					already = true
					break
				}
			}
			if already {
				continue
			}
			if best < 0 || sp.serial < snap.planes[best].serial {
				best = i
			}
		}
		np, _ := normalize_plane(snap.planes[best].plane)
		slots[slot_i] = Slot{occupied = true, serial = snap.planes[best].serial, plane = np}
		slot_i += 1
	}
	for c, i in snap.connectors {
		links[i] = c
	}
	out^ = Scene {
		allocator = allocator,
		slots = slots,
		links = links,
		link_count = len(snap.connectors),
		camera = cam,
		viewport = viewport,
		issued = snap.issued,
		magic = SCENE_MAGIC,
		self = out,
	}
	return .Ok
}
