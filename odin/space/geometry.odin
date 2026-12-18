package space

import "core:math"
import "core:mem"

// Camera basis helpers, projection, plane mapping, frame ordering and pick.
// All scratch storage is caller-owned: frame/pick/edits allocate nothing.

CLIP_CAP :: 16

// Classification precedence: Hidden, then Depth_Rejected (any corner
// outside [near, far]), then Degenerate (projected area <= 1e-6), then
// Side_Culled (bounding box wholly outside the viewport), else Displayed.
Plane_Classification :: enum u8 {
	Hidden,
	Depth_Rejected,
	Degenerate,
	Side_Culled,
	Displayed,
}

Plane_Record :: struct {
	handle:       Handle,
	plane:        Plane,
	classification: Plane_Classification,
	corners_client: [4]Vec2,
	corners_world:  [4]Vec3,
	depths:       [4]f64,
	centre_depth: f64,
	raster_scale: f64,
}

Connector_Span :: struct {
	connector_id: u64,
	from_world:   Vec3,
	to_world:     Vec3,
	from_client:  Vec2,
	to_client:    Vec2,
}

Frame :: struct {
	records: []Plane_Record,
	paint:   []Handle,
	spans:   []Connector_Span,
}

Pick_Result :: struct {
	handle:   Handle,
	local:    Vec2,
	world:    Vec3,
	distance: f64,
}

Ray :: struct {
	origin: Vec3,
	dir:    Vec3,
}

Scratch :: struct {
	allocator:   mem.Allocator,
	records:     []Plane_Record,
	paint:       []Handle,
	order:       []int,
	counts:      []int,
	graph:       []bool,
	polys_a:     []Vec2,
	polys_b:     []Vec2,
	breakpoints: []f64,
	cover_enter: []f64,
	cover_exit:  []f64,
	cover_ok:    []bool,
	normals:     []Vec3,
	biases:      []f64,
	spans:       []Connector_Span,
	magic:       u64,
	self:        ^Scratch,
}

@(private = "package")
valid_scratch :: proc "contextless" (s: ^Scratch) -> bool {
	return s != nil && s.magic == SCRATCH_MAGIC && s.self == s
}

scratch_init :: proc(s: ^Scratch, allocator: mem.Allocator, plane_capacity, span_capacity: int) -> Status {
	if s == nil || s.magic != 0 {
		return .Invalid
	}
	if zero_allocator(allocator) {
		return .Invalid
	}
	if plane_capacity < 0 || span_capacity < 0 {
		return .Invalid
	}
	if plane_capacity > 0 && plane_capacity > max(int) / plane_capacity {
		return .Exhausted
	}
	if plane_capacity > (max(int) - 2) / 3 {
		return .Exhausted
	}
	// Every buffer size is validated before the first allocation.
	if !alloc_size_ok(Plane_Record, plane_capacity) ||
	   !alloc_size_ok(Handle, plane_capacity) ||
	   !alloc_size_ok(int, plane_capacity) ||
	   !alloc_size_ok(bool, plane_capacity * plane_capacity) ||
	   !alloc_size_ok(Vec2, CLIP_CAP) ||
	   !alloc_size_ok(f64, 3 * plane_capacity + 2) ||
	   !alloc_size_ok(Vec3, plane_capacity) ||
	   !alloc_size_ok(Connector_Span, span_capacity) {
		return .Exhausted
	}
	records, st1 := alloc_checked(Plane_Record, plane_capacity, allocator)
	if st1 != .Ok {
		return st1
	}
	paint, st2 := alloc_checked(Handle, plane_capacity, allocator)
	if st2 != .Ok {
		free_slice(records, allocator)
		return st2
	}
	order, st3 := alloc_checked(int, plane_capacity, allocator)
	if st3 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		return st3
	}
	counts_, st4 := alloc_checked(int, plane_capacity, allocator)
	if st4 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		return st4
	}
	graph, st5 := alloc_checked(bool, plane_capacity * plane_capacity, allocator)
	if st5 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		return st5
	}
	polys_a, st6 := alloc_checked(Vec2, CLIP_CAP, allocator)
	if st6 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		return st6
	}
	polys_b, st7 := alloc_checked(Vec2, CLIP_CAP, allocator)
	if st7 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		free_slice(polys_a, allocator)
		return st7
	}
	breakpoints, st8 := alloc_checked(f64, 3 * plane_capacity + 2, allocator)
	if st8 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		free_slice(polys_a, allocator)
		free_slice(polys_b, allocator)
		return st8
	}
	cover_enter, st9 := alloc_checked(f64, plane_capacity, allocator)
	if st9 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		free_slice(polys_a, allocator)
		free_slice(polys_b, allocator)
		free_slice(breakpoints, allocator)
		return st9
	}
	cover_exit, st10 := alloc_checked(f64, plane_capacity, allocator)
	if st10 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		free_slice(polys_a, allocator)
		free_slice(polys_b, allocator)
		free_slice(breakpoints, allocator)
		free_slice(cover_enter, allocator)
		return st10
	}
	cover_ok, st11 := alloc_checked(bool, plane_capacity, allocator)
	if st11 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		free_slice(polys_a, allocator)
		free_slice(polys_b, allocator)
		free_slice(breakpoints, allocator)
		free_slice(cover_enter, allocator)
		free_slice(cover_exit, allocator)
		return st11
	}
	normals, st12 := alloc_checked(Vec3, plane_capacity, allocator)
	if st12 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		free_slice(polys_a, allocator)
		free_slice(polys_b, allocator)
		free_slice(breakpoints, allocator)
		free_slice(cover_enter, allocator)
		free_slice(cover_exit, allocator)
		free_slice(cover_ok, allocator)
		return st12
	}
	biases, st13 := alloc_checked(f64, plane_capacity, allocator)
	if st13 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		free_slice(polys_a, allocator)
		free_slice(polys_b, allocator)
		free_slice(breakpoints, allocator)
		free_slice(cover_enter, allocator)
		free_slice(cover_exit, allocator)
		free_slice(cover_ok, allocator)
		free_slice(normals, allocator)
		return st13
	}
	spans, st14 := alloc_checked(Connector_Span, span_capacity, allocator)
	if st14 != .Ok {
		free_slice(records, allocator)
		free_slice(paint, allocator)
		free_slice(order, allocator)
		free_slice(counts_, allocator)
		free_slice(graph, allocator)
		free_slice(polys_a, allocator)
		free_slice(polys_b, allocator)
		free_slice(breakpoints, allocator)
		free_slice(cover_enter, allocator)
		free_slice(cover_exit, allocator)
		free_slice(cover_ok, allocator)
		free_slice(normals, allocator)
		free_slice(biases, allocator)
		return st14
	}
	s^ = Scratch {
		allocator = allocator,
		records = records,
		paint = paint,
		order = order,
		counts = counts_,
		graph = graph,
		polys_a = polys_a,
		polys_b = polys_b,
		breakpoints = breakpoints,
		cover_enter = cover_enter,
		cover_exit = cover_exit,
		cover_ok = cover_ok,
		normals = normals,
		biases = biases,
		spans = spans,
		magic = SCRATCH_MAGIC,
		self = s,
	}
	return .Ok
}

scratch_destroy :: proc(s: ^Scratch) {
	if s == nil {
		return
	}
	if s.magic == SCRATCH_MAGIC && s.self == s {
		a := s.allocator
		free_slice(s.records, a)
		free_slice(s.paint, a)
		free_slice(s.order, a)
		free_slice(s.counts, a)
		free_slice(s.graph, a)
		free_slice(s.polys_a, a)
		free_slice(s.polys_b, a)
		free_slice(s.breakpoints, a)
		free_slice(s.cover_enter, a)
		free_slice(s.cover_exit, a)
		free_slice(s.cover_ok, a)
		free_slice(s.normals, a)
		free_slice(s.biases, a)
		free_slice(s.spans, a)
	}
	s^ = {}
}

// ---------------------------------------------------------------------------
// Vector math (f64 throughout).

@(private = "package")
vadd :: proc "contextless" (a, b: Vec3) -> Vec3 {
	return {a.x + b.x, a.y + b.y, a.z + b.z}
}

@(private = "package")
vsub :: proc "contextless" (a, b: Vec3) -> Vec3 {
	return {a.x - b.x, a.y - b.y, a.z - b.z}
}

@(private = "package")
vscale :: proc "contextless" (a: Vec3, k: f64) -> Vec3 {
	return {a.x * k, a.y * k, a.z * k}
}

@(private = "package")
vdot :: proc "contextless" (a, b: Vec3) -> f64 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

@(private = "package")
vcross :: proc "contextless" (a, b: Vec3) -> Vec3 {
	return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

@(private = "package")
vlen :: proc "contextless" (a: Vec3) -> f64 {
	return math.sqrt(vdot(a, a))
}

@(private = "package")
vunit :: proc(v: Vec3) -> (Vec3, bool) {
	n := vlen(v)
	if !finite(n) || n <= 1e-12 {
		return {}, false
	}
	return vscale(v, 1 / n), true
}

@(private = "package")
vfinite :: proc "contextless" (v: Vec3) -> bool {
	return finite(v.x) && finite(v.y) && finite(v.z)
}

Basis :: struct {
	eye:       Vec3,
	b:         Vec3,
	r:         Vec3,
	u:         Vec3,
	focal:     f64,
	midpoint:  Vec2,
}

@(private = "package")
compute_basis :: proc(cam: Camera, vp: Viewport) -> (Basis, bool) {
	yaw := cam.yaw_deg * PI / 180
	pitch := cam.pitch_deg * PI / 180
	cp := math.cos(pitch)
	b := Vec3{cp * math.sin(yaw), math.sin(pitch), cp * math.cos(yaw)}
	if !vfinite(b) {
		return {}, false
	}
	world_up := Vec3{0, 1, 0}
	r, rok := vunit(vcross(world_up, b))
	if !rok {
		return {}, false
	}
	u := vcross(b, r)
	eye := vadd(cam.target, vscale(b, cam.distance))
	focal := vp.height / (2 * math.tan(cam.fov_deg * PI / 180 / 2))
	mid := Vec2{vp.origin.x + vp.width / 2, vp.origin.y + vp.height / 2}
	if !vfinite(eye) || !vfinite(u) || !finite(focal) || focal <= 0 {
		return {}, false
	}
	return Basis{eye = eye, b = b, r = r, u = u, focal = focal, midpoint = mid}, true
}

// cam_coords returns the client point, view depth D and whether D is inside
// [near, far] (inclusive). Perspective divides by D; orthographic by distance.
@(private = "package")
cam_coords :: proc(basis: Basis, cam: Camera, world: Vec3) -> (Vec2, f64, bool) {
	v := vsub(world, basis.eye)
	x := vdot(v, basis.r)
	y := vdot(v, basis.u)
	d := vdot(v, vscale(basis.b, -1))
	l := cam.distance if cam.projection == .Orthographic else d
	if l == 0 || !finite(x) || !finite(y) || !finite(d) || !finite(l) {
		return {}, d, false
	}
	client := Vec2{basis.midpoint.x + basis.focal * x / l, basis.midpoint.y - basis.focal * y / l}
	if !finite(client.x) || !finite(client.y) {
		return {}, d, false
	}
	in_range := d >= cam.near && d <= cam.far
	return client, d, in_range
}

@(private = "package")
client_of :: proc(basis: Basis, cam: Camera, world: Vec3) -> Vec2 {
	client, _, _ := cam_coords(basis, cam, world)
	return client
}

@(private = "package")
depth_of :: proc(basis: Basis, world: Vec3) -> f64 {
	return vdot(vsub(world, basis.eye), vscale(basis.b, -1))
}

@(private = "package")
ray_from_client :: proc(basis: Basis, cam: Camera, client: Vec2) -> (Ray, bool) {
	dx := client.x - basis.midpoint.x
	dy := client.y - basis.midpoint.y
	q := vscale(vsub(vscale(basis.r, dx), vscale(basis.u, dy)), 1 / basis.focal)
	if cam.projection == .Orthographic {
		origin := vadd(vsub(basis.eye, vscale(basis.b, cam.near)), vscale(q, cam.distance))
		if !vfinite(origin) {
			return {}, false
		}
		return Ray{origin = origin, dir = vscale(basis.b, -1)}, true
	}
	dir, ok := vunit(vsub(q, basis.b))
	if !ok {
		return {}, false
	}
	return Ray{origin = basis.eye, dir = dir}, true
}

@(private = "package")
quat_rotate :: proc(q: Quat, v: Vec3) -> Vec3 {
	u := Vec3{q.x, q.y, q.z}
	t := vscale(vcross(u, v), 2)
	return vadd(vadd(v, vscale(t, q.w)), vcross(u, t))
}

@(private = "package")
plane_axes :: proc(basis: Basis, plane: Plane) -> (Vec3, Vec3, bool) {
	if plane.billboard {
		return basis.r, basis.u, true
	}
	a := quat_rotate(plane.orientation, Vec3{1, 0, 0})
	c := quat_rotate(plane.orientation, Vec3{0, 1, 0})
	if !vfinite(a) || !vfinite(c) {
		return {}, {}, false
	}
	return a, c, true
}

@(private = "package")
local_to_world :: proc(plane: Plane, a, c: Vec3, local: Vec2) -> Vec3 {
	return vadd(plane.centre, vscale(vadd(vscale(a, local.x - plane.width / 2), vscale(c, plane.height / 2 - local.y)), plane.scale))
}

@(private = "package")
world_to_local :: proc(plane: Plane, a, c: Vec3, world: Vec3) -> Vec2 {
	d := vsub(world, plane.centre)
	return Vec2{x = vdot(d, a) / plane.scale + plane.width / 2, y = plane.height / 2 - vdot(d, c) / plane.scale}
}

@(private = "package")
intersect_plane :: proc(basis: Basis, cam: Camera, plane: Plane, a, c: Vec3, ray: Ray) -> (hit: Vec3, local: Vec2, t: f64, ok: bool) {
	n := vcross(a, c)
	denom := vdot(ray.dir, n)
	if !finite(denom) || abs(denom) <= 1e-12 {
		return {}, {}, 0, false
	}
	t = vdot(vsub(plane.centre, ray.origin), n) / denom
	if !finite(t) || t < 0 {
		return {}, {}, 0, false
	}
	hit = vadd(ray.origin, vscale(ray.dir, t))
	if !vfinite(hit) {
		return {}, {}, 0, false
	}
	d := depth_of(basis, hit)
	if d < cam.near || d > cam.far {
		return {}, {}, 0, false
	}
	local = world_to_local(plane, a, c, hit)
	if !finite(local.x) || !finite(local.y) {
		return {}, {}, 0, false
	}
	return hit, local, t, true
}

@(private = "package")
raster_of_ratio :: proc(v: f64) -> f64 {
	if !finite(v) || !(v > 0) {
		return 0
	}
	k := math.floor(4 * math.log2(v) + 0.5)
	r := math.pow(2, k / 4)
	return clamp_f(r, 0.25, 4)
}

@(private = "package")
raster_scale_of :: proc(basis: Basis, cam: Camera, plane: Plane, min_depth: f64) -> f64 {
	denom := cam.distance if cam.projection == .Orthographic else min_depth
	if !(denom > 0) || !finite(denom) {
		return 0
	}
	return raster_of_ratio(basis.focal * plane.scale / denom)
}

// classify_plane fills rec (handle/plane preset by the caller via the
// arguments) with projected corners and depths in perimeter order and
// returns the classification in design.md precedence order: Hidden first,
// then Depth_Rejected (any corner outside [near, far]), then Degenerate
// (edge-on projected area <= 1e-6), then Side_Culled (bounding box wholly
// outside the viewport), else Displayed. Corners are still recorded on a
// best-effort basis for non-displayed planes; raster_scale is set for the
// mapper-permitted classes (Side_Culled, Displayed).
@(private = "package")
classify_plane :: proc(basis: Basis, cam: Camera, vp: Viewport, plane: Plane, handle: Handle, rec: ^Plane_Record) -> Plane_Classification {
	rec^ = Plane_Record{handle = handle, plane = plane}
	rec.centre_depth = depth_of(basis, plane.centre)
	a, c, aok := plane_axes(basis, plane)
	if !aok {
		rec.classification = Plane_Classification.Degenerate if plane.visible else Plane_Classification.Hidden
		return rec.classification
	}
	local_corners := [4]Vec2{{0, 0}, {plane.width, 0}, {plane.width, plane.height}, {0, plane.height}}
	min_depth := max(f64)
	depth_bad := false
	for i in 0 ..< 4 {
		w := local_to_world(plane, a, c, local_corners[i])
		if !vfinite(w) {
			depth_bad = true
			continue
		}
		client, d, in_range := cam_coords(basis, cam, w)
		rec.corners_world[i] = w
		rec.corners_client[i] = client
		rec.depths[i] = d
		if !in_range {
			depth_bad = true
		}
		min_depth = min(min_depth, d)
	}
	if !plane.visible {
		rec.classification = .Hidden
		return .Hidden
	}
	if depth_bad {
		rec.classification = .Depth_Rejected
		return .Depth_Rejected
	}
	if abs(signed_area(rec.corners_client[:])) <= 1e-6 {
		rec.classification = .Degenerate
		return .Degenerate
	}
	minx := rec.corners_client[0].x
	maxx := rec.corners_client[0].x
	miny := rec.corners_client[0].y
	maxy := rec.corners_client[0].y
	for p in rec.corners_client {
		minx = min(minx, p.x)
		maxx = max(maxx, p.x)
		miny = min(miny, p.y)
		maxy = max(maxy, p.y)
	}
	rec.raster_scale = raster_scale_of(basis, cam, plane, min_depth)
	if maxx < vp.origin.x || minx > vp.origin.x + vp.width || maxy < vp.origin.y || miny > vp.origin.y + vp.height {
		rec.classification = .Side_Culled
		return .Side_Culled
	}
	rec.classification = .Displayed
	return .Displayed
}

// ---------------------------------------------------------------------------
// Public mapping queries. These always use current camera/viewport values.

pan :: proc(s: ^Scene, dx, dy: f64) -> Status {
	if !valid_scene(s) {
		return .Invalid
	}
	if !bounded(dx) || !bounded(dy) {
		return .Invalid
	}
	basis, ok := compute_basis(s.camera, s.viewport)
	if !ok {
		return .Invalid
	}
	k := s.camera.distance / basis.focal
	delta := vscale(vadd(vscale(basis.r, -dx), vscale(basis.u, dy)), k)
	nt := vadd(s.camera.target, delta)
	if !vec3_bounded(nt) {
		return .Invalid
	}
	s.camera.target = nt
	return .Ok
}

project :: proc(s: ^Scene, world: Vec3) -> (Vec2, Status) {
	if !valid_scene(s) {
		return {}, .Invalid
	}
	if !vec3_bounded(world) {
		return {}, .Invalid
	}
	basis, ok := compute_basis(s.camera, s.viewport)
	if !ok {
		return {}, .Miss
	}
	client, _, in_range := cam_coords(basis, s.camera, world)
	if !in_range {
		return {}, .Miss
	}
	return client, .Ok
}

ray :: proc(s: ^Scene, client: Vec2) -> (Ray, Status) {
	if !valid_scene(s) {
		return {}, .Invalid
	}
	if !vec2_bounded(client) {
		return {}, .Invalid
	}
	basis, ok := compute_basis(s.camera, s.viewport)
	if !ok {
		return {}, .Miss
	}
	r, rok := ray_from_client(basis, s.camera, client)
	if !rok {
		return {}, .Miss
	}
	return r, .Ok
}

to_client :: proc(s: ^Scene, h: Handle, local: Vec2) -> (Vec2, Status) {
	if !valid_scene(s) {
		return {}, .Invalid
	}
	if !vec2_bounded(local) {
		return {}, .Invalid
	}
	i := find_slot(s, h)
	if i < 0 {
		return {}, .Stale
	}
	plane := s.slots[i].plane
	basis, ok := compute_basis(s.camera, s.viewport)
	if !ok {
		return {}, .Miss
	}
	// Hidden, depth-rejected or degenerate planes have no mapper;
	// side-culled planes still map.
	rec: Plane_Record
	cls := classify_plane(basis, s.camera, s.viewport, plane, h, &rec)
	if cls == .Hidden {
		return {}, .Hidden
	}
	if cls == .Depth_Rejected || cls == .Degenerate {
		return {}, .Miss
	}
	a, c, aok := plane_axes(basis, plane)
	if !aok {
		return {}, .Miss
	}
	world := local_to_world(plane, a, c, local)
	if !vec3_bounded(world) {
		return {}, .Miss
	}
	client, _, in_range := cam_coords(basis, s.camera, world)
	if !in_range {
		return {}, .Miss
	}
	return client, .Ok
}

to_local :: proc(s: ^Scene, h: Handle, client: Vec2) -> (Vec2, Status) {
	if !valid_scene(s) {
		return {}, .Invalid
	}
	if !vec2_bounded(client) {
		return {}, .Invalid
	}
	i := find_slot(s, h)
	if i < 0 {
		return {}, .Stale
	}
	plane := s.slots[i].plane
	basis, ok := compute_basis(s.camera, s.viewport)
	if !ok {
		return {}, .Miss
	}
	rec: Plane_Record
	cls := classify_plane(basis, s.camera, s.viewport, plane, h, &rec)
	if cls == .Hidden {
		return {}, .Hidden
	}
	if cls == .Depth_Rejected || cls == .Degenerate {
		return {}, .Miss
	}
	a, c, aok := plane_axes(basis, plane)
	if !aok {
		return {}, .Miss
	}
	r, rok := ray_from_client(basis, s.camera, client)
	if !rok {
		return {}, .Miss
	}
	hit, local, _, iok := intersect_plane(basis, s.camera, plane, a, c, r)
	if !iok || !vec3_bounded(hit) {
		return {}, .Miss
	}
	return local, .Ok
}

@(private = "package")
resolve_with_basis :: proc(s: ^Scene, basis: Basis, anchor: Anchor) -> (Vec3, Status) {
	if st := validate_anchor_shape(anchor); st != .Ok {
		return {}, st
	}
	if anchor.kind == .World {
		return anchor.world, .Ok
	}
	i := find_slot(s, anchor.handle)
	if i < 0 {
		return {}, .Stale
	}
	plane := s.slots[i].plane
	// Side culling permits resolution; missing, hidden, depth-rejected or
	// degenerate endpoints suppress the entire connector.
	rec: Plane_Record
	cls := classify_plane(basis, s.camera, s.viewport, plane, anchor.handle, &rec)
	if cls == .Hidden {
		return {}, .Hidden
	}
	if cls == .Depth_Rejected || cls == .Degenerate {
		return {}, .Miss
	}
	a, c, ok := plane_axes(basis, plane)
	if !ok {
		return {}, .Miss
	}
	world := local_to_world(plane, a, c, Vec2{anchor.u * plane.width, anchor.v * plane.height})
	if !vec3_bounded(world) {
		return {}, .Miss
	}
	return world, .Ok
}

resolve :: proc(s: ^Scene, anchor: Anchor) -> (Vec3, Status) {
	if !valid_scene(s) {
		return {}, .Invalid
	}
	if st := validate_anchor_shape(anchor); st != .Ok {
		return {}, st
	}
	basis, ok := compute_basis(s.camera, s.viewport)
	if !ok {
		return {}, .Miss
	}
	return resolve_with_basis(s, basis, anchor)
}

// ---------------------------------------------------------------------------
// Frame computation: all live records (serial order, with classification),
// paint permutation via
// overlap samples, then connector spans (connector.odin).

@(private = "package")
cross2 :: proc "contextless" (a, b: Vec2) -> f64 {
	return a.x * b.y - a.y * b.x
}

@(private = "package")
signed_area :: proc(pts: []Vec2) -> f64 {
	if len(pts) < 3 {
		return 0
	}
	o := pts[0]
	sum := 0.0
	for i in 0 ..< len(pts) {
		p := Vec2{pts[i].x - o.x, pts[i].y - o.y}
		q := pts[(i + 1) % len(pts)]
		q = Vec2{q.x - o.x, q.y - o.y}
		sum += cross2(p, q)
	}
	return sum / 2
}

@(private = "package")
append_pt :: proc(buf: []Vec2, n: ^int, p: Vec2) -> bool {
	if n^ > 0 && buf[n^ - 1] == p {
		return true
	}
	if n^ >= len(buf) {
		return false
	}
	buf[n^] = p
	n^ += 1
	return true
}

@(private = "package")
clip_g :: proc "contextless" (edge, e0, p: Vec2, sign: f64) -> f64 {
	return sign * cross2(edge, Vec2{p.x - e0.x, p.y - e0.y})
}

// overlap_centroid clips quad A by quad B (either winding, boundaries kept)
// and returns the shoelace centroid relative to the first vertex.
@(private = "package")
overlap_centroid :: proc(scr: ^Scratch, qa, qb: [4]Vec2) -> (Vec2, bool) {
	cur := scr.polys_a
	nxt := scr.polys_b
	n := 0
	for p in qa {
		if !append_pt(cur, &n, p) {
			return {}, false
		}
	}
	clip_quad := qb
	area_b := signed_area(clip_quad[:])
	if area_b == 0 {
		return {}, false
	}
	sign := 1.0 if area_b > 0 else -1.0
	for ei in 0 ..< 4 {
		e0 := qb[ei]
		e1 := qb[(ei + 1) % 4]
		edge := Vec2{e1.x - e0.x, e1.y - e0.y}
		m := 0
		if n > 0 {
			prev := cur[n - 1]
			prev_g := clip_g(edge, e0, prev, sign)
			prev_in := prev_g >= 0
			for i in 0 ..< n {
				curr := cur[i]
				curr_g := clip_g(edge, e0, curr, sign)
				curr_in := curr_g >= 0
				if curr_in {
					if !prev_in {
						t := prev_g / (prev_g - curr_g)
						ip := Vec2{prev.x + t * (curr.x - prev.x), prev.y + t * (curr.y - prev.y)}
						if !append_pt(nxt, &m, ip) {
							return {}, false
						}
					}
					if !append_pt(nxt, &m, curr) {
						return {}, false
					}
				} else if prev_in {
					t := prev_g / (prev_g - curr_g)
					ip := Vec2{prev.x + t * (curr.x - prev.x), prev.y + t * (curr.y - prev.y)}
					if !append_pt(nxt, &m, ip) {
						return {}, false
					}
				}
				prev = curr
				prev_g = curr_g
				prev_in = curr_in
			}
		}
		tmp := cur
		cur = nxt
		nxt = tmp
		n = m
		if n == 0 {
			return {}, false
		}
	}
	if n > 1 && cur[0] == cur[n - 1] {
		n -= 1
	}
	if n < 3 {
		return {}, false
	}
	pts := cur[:n]
	o := pts[0]
	sum_c := 0.0
	sum_x := 0.0
	sum_y := 0.0
	for i in 0 ..< n {
		p := Vec2{pts[i].x - o.x, pts[i].y - o.y}
		qv := pts[(i + 1) % n]
		q := Vec2{qv.x - o.x, qv.y - o.y}
		cr := cross2(p, q)
		sum_c += cr
		sum_x += cr * (p.x + q.x)
		sum_y += cr * (p.y + q.y)
	}
	area := sum_c / 2
	if !finite(area) || abs(area) <= 1e-6 {
		return {}, false
	}
	cx := o.x + sum_x / (6 * area)
	cy := o.y + sum_y / (6 * area)
	if !finite(cx) || !finite(cy) {
		return {}, false
	}
	return Vec2{cx, cy}, true
}

@(private = "package")
higher_priority :: proc "contextless" (scr: ^Scratch, a, b: int) -> bool {
	da := scr.records[a].centre_depth
	db := scr.records[b].centre_depth
	if da != db {
		return da > db
	}
	return u64(scr.records[a].handle) < u64(scr.records[b].handle)
}

// emit_paint: repeatedly take the first zero-indegree record in priority
// order, or the first remaining record when every record is blocked (cycle).
// scr.order[0..<n] holds record indices in priority order; graph is indexed
// by record index with stride `total` (all live records).
@(private = "package")
emit_paint :: proc(scr: ^Scratch, n: int, total: int) -> int {
	for oi in 0 ..< n {
		scr.counts[scr.order[oi]] = 1
	}
	painted := 0
	for painted < n {
		chosen := -1
		for oi in 0 ..< n {
			cand := scr.order[oi]
			if scr.counts[cand] == 0 {
				continue
			}
			blocked := false
			for oj in 0 ..< n {
				a := scr.order[oj]
				if scr.counts[a] != 0 && scr.graph[a * total + cand] {
					blocked = true
					break
				}
			}
			if !blocked {
				chosen = cand
				break
			}
		}
		if chosen < 0 {
			for oi in 0 ..< n {
				if scr.counts[scr.order[oi]] != 0 {
					chosen = scr.order[oi]
					break
				}
			}
		}
		if chosen < 0 {
			break
		}
		scr.paint[painted] = scr.records[chosen].handle
		painted += 1
		scr.counts[chosen] = 0
	}
	return painted
}

// compute_displayed records every live plane in serial order (scr.records)
// and restricts paint ordering, picking and connector occlusion to the
// Displayed subset (scr.order holds their record indices). Returns the
// total live count and the displayed count.
@(private = "package")
compute_displayed :: proc(s: ^Scene, scr: ^Scratch) -> (int, int, Basis, Status) {
	basis, bok := compute_basis(s.camera, s.viewport)
	if !bok {
		return 0, 0, basis, .Miss
	}
	vp := s.viewport
	total := 0
	for slot in s.slots {
		if !slot.occupied {
			continue
		}
		if total >= len(scr.records) {
			return 0, 0, basis, .Full
		}
		classify_plane(basis, s.camera, vp, slot.plane, Handle(slot.serial), &scr.records[total])
		total += 1
	}
	// Serial order for pair evaluation.
	for i in 1 ..< total {
		key := scr.records[i]
		j := i
		for j > 0 && u64(scr.records[j - 1].handle) > u64(key.handle) {
			scr.records[j] = scr.records[j - 1]
			j -= 1
		}
		scr.records[j] = key
	}
	// Displayed subset in serial order (record indices).
	disp := 0
	for i in 0 ..< total {
		if scr.records[i].classification == .Displayed {
			if disp >= len(scr.order) {
				return 0, 0, basis, .Full
			}
			scr.order[disp] = i
			disp += 1
		}
	}
	for i in 0 ..< total * total {
		scr.graph[i] = false
	}
	// Overlap samples for displayed pairs in serial order.
	for pi in 0 ..< disp {
		for pj in pi + 1 ..< disp {
			i := scr.order[pi]
			j := scr.order[pj]
			ra := scr.records[i]
			rb := scr.records[j]
			centroid, cok := overlap_centroid(scr, ra.corners_client, rb.corners_client)
			if !cok {
				continue
			}
			ray, rok := ray_from_client(basis, s.camera, centroid)
			if !rok {
				continue
			}
			aa, ca, aok := plane_axes(basis, ra.plane)
			ab, cb, bok2 := plane_axes(basis, rb.plane)
			if !aok || !bok2 {
				continue
			}
			ha, _, _, hok1 := intersect_plane(basis, s.camera, ra.plane, aa, ca, ray)
			hb, _, _, hok2 := intersect_plane(basis, s.camera, rb.plane, ab, cb, ray)
			if !hok1 || !hok2 {
				continue
			}
			da := depth_of(basis, ha)
			db := depth_of(basis, hb)
			if abs(da - db) <= 1e-9 * max(1, max(abs(da), abs(db))) {
				continue
			}
			larger := i if da > db else j
			smaller := j if da > db else i
			scr.graph[larger * total + smaller] = true
		}
	}
	// Priority: exact descending centre depth, then ascending serial.
	for i in 1 ..< disp {
		key := scr.order[i]
		j := i
		for j > 0 && higher_priority(scr, key, scr.order[j - 1]) {
			scr.order[j] = scr.order[j - 1]
			j -= 1
		}
		scr.order[j] = key
	}
	emit_paint(scr, disp, total)
	return total, disp, basis, .Ok
}

frame :: proc(s: ^Scene, scr: ^Scratch) -> (Frame, Status) {
	if !valid_scene(s) || !valid_scratch(scr) {
		return {}, .Invalid
	}
	total, disp, basis, st := compute_displayed(s, scr)
	if st != .Ok {
		return {}, st
	}
	span_count, sst := process_connectors(s, scr, basis, disp)
	if sst != .Ok {
		return {}, sst
	}
	return Frame{records = scr.records[:total], paint = scr.paint[:disp], spans = scr.spans[:span_count]}, .Ok
}

pick :: proc(s: ^Scene, scr: ^Scratch, client: Vec2) -> (Pick_Result, Status) {
	if !valid_scene(s) || !valid_scratch(scr) {
		return {}, .Invalid
	}
	if !vec2_bounded(client) {
		return {}, .Invalid
	}
	vp := s.viewport
	if client.x < vp.origin.x || client.x >= vp.origin.x + vp.width || client.y < vp.origin.y || client.y >= vp.origin.y + vp.height {
		return {}, .Miss
	}
	total, disp, basis, st := compute_displayed(s, scr)
	if st != .Ok {
		return {}, st
	}
	ray, rok := ray_from_client(basis, s.camera, client)
	if !rok {
		return {}, .Miss
	}
	for pi := disp - 1; pi >= 0; pi -= 1 {
		h := scr.paint[pi]
		rec_idx := -1
		for i in 0 ..< total {
			if scr.records[i].handle == h {
				rec_idx = i
				break
			}
		}
		if rec_idx < 0 {
			continue
		}
		rec := scr.records[rec_idx]
		a, c, aok := plane_axes(basis, rec.plane)
		if !aok {
			continue
		}
		hit, local, t, iok := intersect_plane(basis, s.camera, rec.plane, a, c, ray)
		if !iok {
			continue
		}
		if local.x < -1e-8 || local.x > rec.plane.width + 1e-8 || local.y < -1e-8 || local.y > rec.plane.height + 1e-8 {
			continue
		}
		if !vec3_bounded(hit) {
			continue
		}
		clamped := Vec2{clamp_f(local.x, 0, rec.plane.width), clamp_f(local.y, 0, rec.plane.height)}
		return Pick_Result{handle = h, local = clamped, world = hit, distance = t}, .Ok
	}
	return {}, .Miss
}
