#+build darwin
package space_editor

// Application mind-map layer over the host: a bounded rooted tree with
// collapse, absolute moves and relinking, deterministic serial ordering,
// derived visibility and cubic connectors, bounded undo/redo, and
// save/load that validates the redundant graph snapshot in full before
// replacing anything live. Graph history never touches panel text history.

import "core:math"
import "core:mem"
import space "../space"

Map_Node :: struct {
	serial:    u64,
	parent:    u64,
	collapsed: bool,
	centre:    space.Vec3,
}

Map_Entry :: struct {
	serial:           u64,
	before_parent:     u64,
	after_parent:      u64,
	before_centre:     space.Vec3,
	after_centre:      space.Vec3,
	before_collapsed:  bool,
	after_collapsed:   bool,
}

Map :: struct {
	host:      ^Host,
	allocator: mem.Allocator,
	nodes:     []Map_Node,
	count:     int,
	undo:      []Map_Entry,
	undo_n:    int,
	redo:      []Map_Entry,
	redo_n:    int,
	temp:      []space.Connector,
	temp_host: []Connector,
	capacity:  int,
	magic:     u64,
}

Map_Snapshot :: struct {
	version:   u32,
	host_snap: Snapshot,
	nodes:     []Map_Node,
	allocator: mem.Allocator,
	magic:     u64,
}

MAP_MAGIC :: u64(0x53454d41504d444f)
MAP_SNAP_MAGIC :: u64(0x53454d4150534e50)

map_init :: proc(m: ^Map, host: ^Host, allocator: mem.Allocator, node_capacity, history_capacity: int) -> Status {
	if m == nil || m.magic != 0 {
		return .Invalid
	}
	if _, sts := live(host); sts != .Ok {
		return sts
	}
	if allocator.procedure == nil || node_capacity < 0 || history_capacity < 0 {
		return .Invalid
	}
	if !alloc_ok(Map_Node, node_capacity) || !alloc_ok(Map_Entry, history_capacity) || !alloc_ok(space.Connector, node_capacity) || !alloc_ok(Connector, node_capacity) {
		return .Exhausted
	}
	nodes, e1 := make([]Map_Node, node_capacity, allocator)
	if e1 != nil {
		return .Out_Of_Memory
	}
	undo, e2 := make([]Map_Entry, history_capacity, allocator)
	if e2 != nil {
		delete(nodes, allocator)
		return .Out_Of_Memory
	}
	redo, e3 := make([]Map_Entry, history_capacity, allocator)
	if e3 != nil {
		delete(nodes, allocator)
		delete(undo, allocator)
		return .Out_Of_Memory
	}
	temp, e4 := make([]space.Connector, node_capacity, allocator)
	if e4 != nil {
		delete(nodes, allocator)
		delete(undo, allocator)
		delete(redo, allocator)
		return .Out_Of_Memory
	}
	temp_host, e5 := make([]Connector, node_capacity, allocator)
	if e5 != nil {
		delete(nodes, allocator)
		delete(undo, allocator)
		delete(redo, allocator)
		delete(temp, allocator)
		return .Out_Of_Memory
	}
	m^ = Map{host = host, allocator = allocator, nodes = nodes, undo = undo, redo = redo, temp = temp, temp_host = temp_host, capacity = node_capacity, magic = MAP_MAGIC}
	return .Ok
}

map_destroy :: proc(m: ^Map) {
	if m == nil {
		return
	}
	if m.magic == MAP_MAGIC && m.allocator.procedure != nil {
		if m.nodes != nil {
			delete(m.nodes, m.allocator)
		}
		if m.undo != nil {
			delete(m.undo, m.allocator)
		}
		if m.redo != nil {
			delete(m.redo, m.allocator)
		}
		if m.temp != nil {
			delete(m.temp, m.allocator)
		}
		if m.temp_host != nil {
			delete(m.temp_host, m.allocator)
		}
	}
	m^ = {}
}

map_live :: proc(m: ^Map) -> Status {
	if m == nil || m.magic != MAP_MAGIC {
		return .Invalid
	}
	if _, sts := live(m.host); sts != .Ok {
		return sts
	}
	return .Ok
}

node_at :: proc(nodes: []Map_Node, serial: u64) -> int {
	for n, i in nodes {
		if n.serial == serial {
			return i
		}
	}
	return -1
}

visible_in :: proc(nodes: []Map_Node, serial: u64) -> (vis: bool, ok: bool) {
	idx := node_at(nodes, serial)
	if idx < 0 {
		return false, false
	}
	cur := nodes[idx]
	steps := 0
	for cur.parent != 0 {
		steps += 1
		if steps > len(nodes) {
			return false, false
		}
		pidx := node_at(nodes, cur.parent)
		if pidx < 0 {
			return false, false
		}
		if nodes[pidx].collapsed {
			return false, true
		}
		cur = nodes[pidx]
	}
	return true, true
}

derived_list :: proc(nodes: []Map_Node, out: []space.Connector) -> int {
	n := 0
	prev: u64 = 0
	for {
		best := max(u64)
		bi := -1
		for nd, i in nodes {
			if nd.serial > prev && nd.serial < best {
				best = nd.serial
				bi = i
			}
		}
		if bi < 0 {
			break
		}
		prev = best
		nd := nodes[bi]
		if nd.parent == 0 {
			continue
		}
		vis, ok := visible_in(nodes, nd.serial)
		if !ok || !vis {
			continue
		}
		pidx := node_at(nodes, nd.parent)
		if pidx < 0 {
			continue
		}
		dx := (nd.centre.x - nodes[pidx].centre.x) / 2
		tn := space.Vec3{dx, 0, 0}
		if n < len(out) {
			out[n] = space.Connector {
				id = nd.serial,
				from = space.element_anchor(space.Handle(nd.parent), 1, 0.5),
				to = space.element_anchor(space.Handle(nd.serial), 0, 0.5),
				kind = .Cubic,
				tangent0 = tn,
				tangent1 = tn,
				stroke_width = 1,
				color = {1, 1, 1, 1},
			}
		}
		n += 1
	}
	return n
}

host_anchor_of :: proc "contextless" (a: space.Anchor, epoch: u64) -> Anchor {
	if a.kind == .World {
		return host_world_anchor(a.world)
	}
	return host_element_anchor(Key{epoch = epoch, serial = u64(a.handle)}, a.u, a.v)
}

apply_derived :: proc(m: ^Map) -> Status {
	st, sts := live(m.host)
	if sts != .Ok {
		return sts
	}
	nodes := m.nodes[:m.count]
	need := derived_list(nodes, m.temp)
	if need > st.capacities.links || need > len(m.temp) || need > len(m.temp_host) {
		return .Full
	}
	epoch := st.epoch
	for nd in nodes {
		vis, ok := visible_in(nodes, nd.serial)
		if !ok {
			return .Invalid
		}
		if gst := set_visible(m.host, Key{epoch = epoch, serial = nd.serial}, vis); gst != .Ok {
			return gst
		}
	}
	// Convert the derived space list to host Keys in the current
	// epoch so set_connectors validates epoch+serial, not raw
	// handles that could survive a load by serial alone.
	for c, i in m.temp[:need] {
		m.temp_host[i] = Connector {
			id = c.id,
			from = host_anchor_of(c.from, epoch),
			to = host_anchor_of(c.to, epoch),
			kind = c.kind,
			tangent0 = c.tangent0,
			tangent1 = c.tangent1,
			stroke_width = c.stroke_width,
			color = c.color,
		}
	}
	return set_connectors(m.host, m.temp_host[:need])
}

// validate_candidate checks a staged candidate graph before any
// live panel is touched: host revision and every participating
// panel's generation headroom, visibility derivability, link
// capacity, and the full derived connector list against a
// disposable scene holding copies of the candidate planes.
validate_candidate :: proc(m: ^Map, nodes: []Map_Node) -> Status {
	st, sts := live(m.host)
	if sts != .Ok {
		return sts
	}
	// Preflight the whole batch revision budget, not one step:
	// applying a candidate costs one update (move/relink paths)
	// plus one set_visible per node and one set_connectors, up to
	// len(nodes) + 2 increments. Checking only rev_ok (headroom 1)
	// would let the first increment succeed and strand the live
	// planes moved with no revision left to roll them back.
	if st.revision > max(u64) - u64(len(nodes) + 2) {
		return .Exhausted
	}
	for nd in nodes {
		bi := find_binding(st, nd.serial)
		if bi < 0 {
			return .Stale
		}
		if !gen_ok(&st.bindings[bi].panel) {
			return .Exhausted
		}
		if _, ok := visible_in(nodes, nd.serial); !ok {
			return .Invalid
		}
	}
	need := derived_list(nodes, m.temp)
	if need > st.capacities.links || need > len(m.temp) {
		return .Full
	}
	dsc: space.Scene
	if ist := space.init(&dsc, m.allocator, len(nodes), need, space.camera_of(&st.scene), space.viewport_of(&st.scene)); ist != .Ok {
		return map_space(ist)
	}
	defer space.destroy(&dsc)
	for nd in nodes {
		plane, gst := get_plane(m.host, Key{epoch = st.epoch, serial = nd.serial})
		if gst != .Ok {
			return gst
		}
		vis, _ := visible_in(nodes, nd.serial)
		plane.visible = vis
		// The disposable scene must validate the candidate centre,
		// not the plane's pre-move centre copied from the live host.
		plane.centre = nd.centre
		if _, ast := space.add(&dsc, plane); ast != .Ok {
			return map_space(ast)
		}
	}
	// The disposable scene assigns its own serials in add order, so
	// remap the derived endpoint handles to those before validating
	// the connector list shape against it.
	remapped, rerr := make([]space.Connector, need, m.allocator)
	if rerr != nil {
		return .Out_Of_Memory
	}
	defer delete(remapped, m.allocator)
	copy(remapped, m.temp[:need])
	for &c in remapped {
		if c.from.kind == .Element {
			c.from.handle = space.Handle(node_at(nodes, u64(c.from.handle)) + 1)
		}
		if c.to.kind == .Element {
			c.to.handle = space.Handle(node_at(nodes, u64(c.to.handle)) + 1)
		}
	}
	if cst := space.set_connectors(&dsc, remapped); cst != .Ok {
		return map_space(cst)
	}
	return .Ok
}

map_key :: proc(m: ^Map, serial: u64) -> (Key, Status) {
	if sts := map_live(m); sts != .Ok {
		return {}, sts
	}
	epoch, _ := current_epoch(m.host)
	if node_at(m.nodes[:m.count], serial) < 0 {
		return {}, .Stale
	}
	return Key{epoch = epoch, serial = serial}, .Ok
}

map_add :: proc(m: ^Map, parent: Key, text: string, read_only: bool) -> (Key, Status) {
	if sts := map_live(m); sts != .Ok {
		return {}, sts
	}
	if m.count >= len(m.nodes) {
		return {}, .Full
	}
	parent_serial: u64 = 0
	centre: space.Vec3 = {}
	if parent.serial != 0 {
		if _, lst := lookup(m.host, parent); lst != .Ok {
			return {}, lst
		}
		pidx := node_at(m.nodes[:m.count], parent.serial)
		if pidx < 0 {
			return {}, .Stale
		}
		parent_serial = parent.serial
		siblings := 0
		for nd in m.nodes[:m.count] {
			if nd.parent == parent_serial {
				siblings += 1
			}
		}
		ang := f64(siblings) * 2.39996322972865332
		pc := m.nodes[pidx].centre
		centre = space.Vec3{pc.x + 320, pc.y + 140 * math.cos(ang), pc.z + 140 * math.sin(ang)}
	} else {
		for nd in m.nodes[:m.count] {
			if nd.parent == 0 {
				return {}, .Invalid
			}
		}
	}
	// Preflight the whole batch before add() publishes anything:
	// revision and generation headroom, and the candidate link
	// count (with the next serial as placeholder) against the
	// host link capacity. A Full here leaves the live scene, the
	// issued high-water and the redo stack exactly as they were.
	// The revision budget is the whole batch (add plus hiding the
	// new node under a collapsed parent plus set_connectors = 3),
	// not a single rev_ok step, or add would publish and then fail
	// in apply_derived with no revision left to remove it.
	new_visible := true
	{
		st, _ := live(m.host)
		if st.revision > max(u64) - 3 {
			return {}, .Exhausted
		}
		for bi in 0 ..< len(st.bindings) {
			b := &st.bindings[bi]
			if b.occupied && !gen_ok(&b.panel) {
				return {}, .Exhausted
			}
		}
		iss, _ := issued(m.host)
		if iss == max(u64) {
			return {}, .Exhausted
		}
		next_serial := iss + 1
		m.nodes[m.count] = Map_Node{serial = next_serial, parent = parent_serial, collapsed = false, centre = centre}
		cand := m.nodes[:m.count + 1]
		need := derived_list(cand, m.temp)
		vis, vis_ok := visible_in(cand, next_serial)
		m.nodes[m.count] = {}
		if !vis_ok {
			return {}, .Invalid
		}
		new_visible = vis
		if need > st.capacities.links || need > len(m.temp) {
			return {}, .Full
		}
	}
	// Publish the new plane already hidden when its parent chain is
	// collapsed: never transiently show, then hide, a collapsed child.
	plane := space.Plane{centre = centre, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = new_visible, billboard = true}
	key, ast := add(m.host, plane, Body{units = 1}, text, read_only)
	if ast != .Ok {
		return {}, ast
	}
	m.nodes[m.count] = Map_Node{serial = key.serial, parent = parent_serial, collapsed = false, centre = centre}
	m.count += 1
	if dst := apply_derived(m); dst != .Ok {
		m.count -= 1
		m.nodes[m.count] = {}
		remove(m.host, key)
		return {}, dst
	}
	m.redo_n = 0
	return key, .Ok
}

map_node :: proc(m: ^Map, key: Key) -> (Map_Node, Status) {
	if sts := map_live(m); sts != .Ok {
		return {}, sts
	}
	epoch, _ := current_epoch(m.host)
	if key.epoch != epoch {
		return {}, .Stale
	}
	idx := node_at(m.nodes[:m.count], key.serial)
	if idx < 0 {
		return {}, .Stale
	}
	return m.nodes[idx], .Ok
}

map_count :: proc(m: ^Map) -> (int, Status) {
	if sts := map_live(m); sts != .Ok {
		return 0, sts
	}
	return m.count, .Ok
}

history_preflight :: proc(m: ^Map) -> Status {
	if m.undo_n >= len(m.undo) {
		return .Full
	}
	return .Ok
}

push_undo :: proc(m: ^Map, e: Map_Entry) {
	m.undo[m.undo_n] = e
	m.undo_n += 1
	m.redo_n = 0
}

apply_state :: proc(m: ^Map, e: Map_Entry, after: bool) -> Status {
	idx := node_at(m.nodes[:m.count], e.serial)
	if idx < 0 {
		return .Stale
	}
	old_node := m.nodes[idx]
	old_centre := old_node.centre
	m.nodes[idx].parent = e.after_parent if after else e.before_parent
	m.nodes[idx].centre = e.after_centre if after else e.before_centre
	m.nodes[idx].collapsed = e.after_collapsed if after else e.before_collapsed
	new_centre := m.nodes[idx].centre
	// Stage first: validate the candidate graph (disposable scene,
	// budgets) before any live panel is touched.
	if vst := validate_candidate(m, m.nodes[:m.count]); vst != .Ok {
		m.nodes[idx] = old_node
		return vst
	}
	if new_centre != old_centre {
		key, kst := map_key(m, e.serial)
		if kst != .Ok {
			m.nodes[idx] = old_node
			return kst
		}
		plane, gst := get_plane(m.host, key)
		if gst != .Ok {
			m.nodes[idx] = old_node
			return gst
		}
		plane.centre = new_centre
		if ust := update(m.host, key, plane); ust != .Ok {
			m.nodes[idx] = old_node
			return ust
		}
		if ast := apply_derived(m); ast != .Ok {
			m.nodes[idx] = old_node
			back, _ := get_plane(m.host, key)
			back.centre = old_centre
			update(m.host, key, back)
			apply_derived(m)
			return ast
		}
		return .Ok
	}
	if ast := apply_derived(m); ast != .Ok {
		m.nodes[idx] = old_node
		apply_derived(m)
		return ast
	}
	return .Ok
}

map_collapse :: proc(m: ^Map, key: Key, collapsed: bool) -> Status {
	if sts := map_live(m); sts != .Ok {
		return sts
	}
	if hst := history_preflight(m); hst != .Ok {
		return hst
	}
	nd, nst := map_node(m, key)
	if nst != .Ok {
		return nst
	}
	idx := node_at(m.nodes[:m.count], nd.serial)
	before := nd.collapsed
	m.nodes[idx].collapsed = collapsed
	if vst := validate_candidate(m, m.nodes[:m.count]); vst != .Ok {
		m.nodes[idx].collapsed = before
		return vst
	}
	e := Map_Entry{serial = nd.serial, before_parent = nd.parent, after_parent = nd.parent, before_centre = nd.centre, after_centre = nd.centre, before_collapsed = before, after_collapsed = collapsed}
	if ast := apply_derived(m); ast != .Ok {
		m.nodes[idx].collapsed = before
		apply_derived(m)
		return ast
	}
	push_undo(m, e)
	return .Ok
}

map_move :: proc(m: ^Map, key: Key, centre: space.Vec3) -> Status {
	if sts := map_live(m); sts != .Ok {
		return sts
	}
	if !bounded(centre.x) || !bounded(centre.y) || !bounded(centre.z) {
		return .Invalid
	}
	if hst := history_preflight(m); hst != .Ok {
		return hst
	}
	nd, nst := map_node(m, key)
	if nst != .Ok {
		return nst
	}
	plane, gst := get_plane(m.host, key)
	if gst != .Ok {
		return gst
	}
	idx := node_at(m.nodes[:m.count], nd.serial)
	e := Map_Entry{serial = nd.serial, before_parent = nd.parent, after_parent = nd.parent, before_centre = nd.centre, after_centre = centre, before_collapsed = nd.collapsed, after_collapsed = nd.collapsed}
	// Stage the candidate centre and validate it (disposable
	// scene, revision/generation budgets) before the live plane
	// moves; any failure below rolls node and plane back together.
	m.nodes[idx].centre = centre
	if vst := validate_candidate(m, m.nodes[:m.count]); vst != .Ok {
		m.nodes[idx].centre = nd.centre
		return vst
	}
	plane.centre = centre
	if ust := update(m.host, key, plane); ust != .Ok {
		m.nodes[idx].centre = nd.centre
		return ust
	}
	if ast := apply_derived(m); ast != .Ok {
		m.nodes[idx].centre = nd.centre
		back, _ := get_plane(m.host, key)
		back.centre = nd.centre
		update(m.host, key, back)
		apply_derived(m)
		return ast
	}
	push_undo(m, e)
	return .Ok
}

map_relink :: proc(m: ^Map, key, new_parent: Key) -> Status {
	if sts := map_live(m); sts != .Ok {
		return sts
	}
	if hst := history_preflight(m); hst != .Ok {
		return hst
	}
	nd, nst := map_node(m, key)
	if nst != .Ok {
		return nst
	}
	if nd.parent == 0 {
		return .Invalid
	}
	if _, pst := map_node(m, new_parent); pst != .Ok {
		return pst
	}
	if new_parent.serial == nd.serial {
		return .Invalid
	}
	nodes := m.nodes[:m.count]
	cur := new_parent.serial
	for steps := 0; cur != 0; steps += 1 {
		if steps > len(nodes) {
			return .Invalid
		}
		if cur == nd.serial {
			return .Invalid
		}
		cidx := node_at(nodes, cur)
		if cidx < 0 {
			return .Invalid
		}
		cur = nodes[cidx].parent
	}
	idx := node_at(m.nodes[:m.count], nd.serial)
	before := nd.parent
	m.nodes[idx].parent = new_parent.serial
	if vst := validate_candidate(m, m.nodes[:m.count]); vst != .Ok {
		m.nodes[idx].parent = before
		return vst
	}
	e := Map_Entry{serial = nd.serial, before_parent = before, after_parent = new_parent.serial, before_centre = nd.centre, after_centre = nd.centre, before_collapsed = nd.collapsed, after_collapsed = nd.collapsed}
	if ast := apply_derived(m); ast != .Ok {
		m.nodes[idx].parent = before
		apply_derived(m)
		return ast
	}
	push_undo(m, e)
	return .Ok
}

map_undo :: proc(m: ^Map) -> Status {
	if sts := map_live(m); sts != .Ok {
		return sts
	}
	if m.undo_n == 0 {
		return .Invalid
	}
	if m.redo_n >= len(m.redo) {
		return .Full
	}
	m.undo_n -= 1
	e := m.undo[m.undo_n]
	if ast := apply_state(m, e, false); ast != .Ok {
		m.undo_n += 1
		return ast
	}
	m.redo[m.redo_n] = e
	m.redo_n += 1
	return .Ok
}

map_redo :: proc(m: ^Map) -> Status {
	if sts := map_live(m); sts != .Ok {
		return sts
	}
	if m.redo_n == 0 {
		return .Invalid
	}
	if m.undo_n >= len(m.undo) {
		return .Full
	}
	m.redo_n -= 1
	e := m.redo[m.redo_n]
	if ast := apply_state(m, e, true); ast != .Ok {
		m.redo_n += 1
		return ast
	}
	m.undo[m.undo_n] = e
	m.undo_n += 1
	return .Ok
}

map_save :: proc(m: ^Map, allocator: mem.Allocator) -> (Map_Snapshot, Status) {
	if sts := map_live(m); sts != .Ok {
		return {}, sts
	}
	if allocator.procedure == nil {
		return {}, .Invalid
	}
	host_snap, hst := save(m.host, allocator)
	if hst != .Ok {
		return {}, hst
	}
	nodes, err := make([]Map_Node, m.count, allocator)
	if err != nil {
		snapshot_destroy(&host_snap)
		return {}, .Out_Of_Memory
	}
	copy(nodes, m.nodes[:m.count])
	return Map_Snapshot{version = 1, host_snap = host_snap, nodes = nodes, allocator = allocator, magic = MAP_SNAP_MAGIC}, .Ok
}

map_snapshot_destroy :: proc(snap: ^Map_Snapshot) {
	if snap == nil {
		return
	}
	if snap.magic == MAP_SNAP_MAGIC {
		snapshot_destroy(&snap.host_snap)
		if snap.nodes != nil && snap.allocator.procedure != nil {
			delete(snap.nodes, snap.allocator)
		}
	}
	snap^ = {}
}

connector_same :: proc(a, b: space.Connector) -> bool {
	return a.id == b.id && a.from == b.from && a.to == b.to && a.kind == b.kind &&
		a.tangent0 == b.tangent0 && a.tangent1 == b.tangent1 &&
		a.stroke_width == b.stroke_width && a.color == b.color
}

// validate_map_snapshot checks the whole redundant graph against the host
// snapshot without touching live state: version, bijection, one root,
// valid parents, acyclic parent walks, centres, derived visibility and
// the exact derived connector list. Duplicates report Duplicate; other
// inconsistencies report Invalid.
// alloc is the target map's allocator: scratch here belongs to the
// validating map, never to the borrowed snapshot (whose allocator
// may be foreign, failing, or nil).
validate_map_snapshot :: proc(snap: ^Map_Snapshot, alloc: mem.Allocator) -> Status {
	if snap.version != 1 {
		return .Invalid
	}
	if alloc.procedure == nil {
		return .Invalid
	}
	nodes := snap.nodes
	if len(nodes) != len(snap.host_snap.docs) {
		return .Invalid
	}
	for c, i in snap.host_snap.space_snap.connectors {
		for j in 0 ..< i {
			if snap.host_snap.space_snap.connectors[j].id == c.id {
				return .Duplicate
			}
		}
	}
	roots := 0
	for nd, i in nodes {
		if nd.serial == 0 {
			return .Invalid
		}
		for j in 0 ..< i {
			if nodes[j].serial == nd.serial {
				return .Duplicate
			}
		}
		if nd.parent == nd.serial {
			return .Invalid
		}
		if nd.parent == 0 {
			roots += 1
		} else if node_at(nodes, nd.parent) < 0 {
			return .Invalid
		}
		found_doc := false
		for d in snap.host_snap.docs {
			if d.serial == nd.serial {
				found_doc = true
			}
		}
		if !found_doc {
			return .Invalid
		}
	}
	if roots != 1 && len(nodes) > 0 {
		return .Invalid
	}
	for d in snap.host_snap.docs {
		if node_at(nodes, d.serial) < 0 {
			return .Invalid
		}
	}
	// Parent walks reach the root within the node count (acyclic).
	for nd in nodes {
		cur := nd
		reached := false
		for steps := 0; steps <= len(nodes); steps += 1 {
			if cur.parent == 0 {
				reached = true
				break
			}
			pidx := node_at(nodes, cur.parent)
			if pidx < 0 {
				break
			}
			cur = nodes[pidx]
		}
		if !reached {
			return .Invalid
		}
	}
	// Centres and visibility match the saved planes.
	for nd in nodes {
		plane, found := find_plane_in_snap(&snap.host_snap, nd.serial)
		if !found {
			return .Invalid
		}
		if plane.centre != nd.centre {
			return .Invalid
		}
		vis, ok := visible_in(nodes, nd.serial)
		if !ok || plane.visible != vis {
			return .Invalid
		}
	}
	// Exact derived connectors, in derived order.
	expected, err := make([]space.Connector, len(nodes), alloc)
	if err != nil {
		return .Out_Of_Memory
	}
	defer delete(expected, alloc)
	want_n := derived_list(nodes, expected)
	got := snap.host_snap.space_snap.connectors
	if want_n != len(got) {
		return .Invalid
	}
	for i in 0 ..< want_n {
		if !connector_same(expected[i], got[i]) {
			return .Invalid
		}
	}
	return .Ok
}

// map_load validates first, stages the node copy, then replaces the host
// scene through load; graph history clears only on successful replacement.
map_load :: proc(m: ^Map, snap: ^Map_Snapshot) -> Status {
	if sts := map_live(m); sts != .Ok {
		return sts
	}
	if snap == nil || snap.magic != MAP_SNAP_MAGIC {
		return .Invalid
	}
	if vst := validate_map_snapshot(snap, m.allocator); vst != .Ok {
		return vst
	}
	if len(snap.nodes) > m.capacity {
		return .Full
	}
	cand, err := make([]Map_Node, m.capacity, m.allocator)
	if err != nil {
		return .Out_Of_Memory
	}
	copy(cand, snap.nodes)
	if lst := load(m.host, &snap.host_snap); lst != .Ok {
		delete(cand, m.allocator)
		return lst
	}
	if m.nodes != nil {
		delete(m.nodes, m.allocator)
	}
	m.nodes = cand
	m.count = len(snap.nodes)
	m.undo_n = 0
	m.redo_n = 0
	return .Ok
}
