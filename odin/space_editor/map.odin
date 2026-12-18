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
	if !alloc_ok(Map_Node, node_capacity) || !alloc_ok(Map_Entry, history_capacity) || !alloc_ok(space.Connector, node_capacity) {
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
	m^ = Map{host = host, allocator = allocator, nodes = nodes, undo = undo, redo = redo, temp = temp, capacity = node_capacity, magic = MAP_MAGIC}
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

apply_derived :: proc(m: ^Map) -> Status {
	st, sts := live(m.host)
	if sts != .Ok {
		return sts
	}
	nodes := m.nodes[:m.count]
	need := derived_list(nodes, m.temp)
	if need > st.capacities.links || need > len(m.temp) {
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
	return set_connectors(m.host, m.temp[:need])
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
	plane := space.Plane{centre = centre, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
	key, ast := add(m.host, plane, Body{units = 1}, text, read_only)
	if ast != .Ok {
		return {}, ast
	}
	m.nodes[m.count] = Map_Node{serial = key.serial, parent = parent_serial, collapsed = false, centre = centre}
	m.count += 1
	m.redo_n = 0
	if dst := apply_derived(m); dst != .Ok {
		m.count -= 1
		m.nodes[m.count] = {}
		remove(m.host, key)
		return {}, dst
	}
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
	nd := &m.nodes[idx]
	old_centre := nd.centre
	nd.parent = e.after_parent if after else e.before_parent
	nd.centre = e.after_centre if after else e.before_centre
	nd.collapsed = e.after_collapsed if after else e.before_collapsed
	new_centre := nd.centre
	if new_centre != old_centre {
		key, kst := map_key(m, e.serial)
		if kst != .Ok {
			return kst
		}
		plane, gst := get_plane(m.host, key)
		if gst != .Ok {
			return gst
		}
		plane.centre = new_centre
		if ust := update(m.host, key, plane); ust != .Ok {
			return ust
		}
	}
	return apply_derived(m)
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
	need := derived_list(m.nodes[:m.count], m.temp)
	st, _ := live(m.host)
	if need > st.capacities.links {
		m.nodes[idx].collapsed = before
		return .Full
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
	plane.centre = centre
	if ust := update(m.host, key, plane); ust != .Ok {
		return ust
	}
	m.nodes[idx].centre = centre
	if ast := apply_derived(m); ast != .Ok {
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
validate_map_snapshot :: proc(snap: ^Map_Snapshot) -> Status {
	if snap.version != 1 {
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
	expected, err := make([]space.Connector, len(nodes), snap.allocator)
	if err != nil {
		return .Out_Of_Memory
	}
	defer delete(expected, snap.allocator)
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
	if vst := validate_map_snapshot(snap); vst != .Ok {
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
