#+build darwin
package space_editor

// Version-1 host snapshot: one space snapshot plus one owned
// (serial, body, committed UTF-8, read-only) row per plane, including
// hidden planes. Load validates the serial join in both directions and
// builds a candidate storage; the live scene is replaced only on success.

import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import space "../space"
import re "../rich_editor"
import rc "../rich_commands"

Snapshot_Doc :: struct {
	serial:    u64,
	body:      Body,
	text:      string,
	read_only: bool,
}

Snapshot :: struct {
	version:    u32,
	space_snap: space.Snapshot,
	docs:       []Snapshot_Doc,
	allocator:  mem.Allocator,
	magic:      u64,
}

SNAPSHOT_MAGIC :: u64(0x5350454449444f43)

save :: proc(host: ^Host, allocator: mem.Allocator) -> (Snapshot, Status) {
	if sts := enter(host); sts != .Ok {
		return {}, sts
	}
	defer leave(host)
	st := host.st
	if allocator.procedure == nil {
		return {}, .Invalid
	}
	space_snap, sst := space.snapshot(&st.scene, allocator)
	if sst != .Ok {
		return {}, map_space(sst)
	}
	live_n := 0
	for b in st.bindings {
		if b.occupied {
			live_n += 1
		}
	}
	docs, derr := make([]Snapshot_Doc, live_n, allocator)
	if derr != nil {
		space.snapshot_destroy(&space_snap)
		return {}, .Out_Of_Memory
	}
	n := 0
	for i in 0 ..< len(st.bindings) {
		b := &st.bindings[i]
		if !b.occupied {
			continue
		}
		text := rc_text(&b.panel)
		cloned, cerr := strings.clone(text, allocator)
		if cerr != nil {
			for j in 0 ..< n {
				if len(docs[j].text) > 0 {
					delete(docs[j].text, allocator)
				}
			}
			delete(docs, allocator)
			space.snapshot_destroy(&space_snap)
			return {}, .Out_Of_Memory
		}
		docs[n] = Snapshot_Doc{serial = b.serial, body = b.body, text = cloned, read_only = b.read_only}
		n += 1
	}
	// Ascending serial order (insertion sort).
	for i in 1 ..< n {
		v := docs[i]
		j := i
		for j > 0 && docs[j - 1].serial > v.serial {
			docs[j] = docs[j - 1]
			j -= 1
		}
		docs[j] = v
	}
	return Snapshot{version = 1, space_snap = space_snap, docs = docs, allocator = allocator, magic = SNAPSHOT_MAGIC}, .Ok
}

rc_text :: proc(p: ^re.Panel) -> string {
	// Committed text only: preview, selection, scroll and history are
	// transient and never persisted.
	return rc.text(&p.cmds)
}

snapshot_destroy :: proc(snap: ^Snapshot) {
	if snap == nil {
		return
	}
	if snap.magic == SNAPSHOT_MAGIC {
		for d in snap.docs {
			if len(d.text) > 0 && snap.allocator.procedure != nil {
				delete(d.text, snap.allocator)
			}
		}
		if snap.docs != nil && snap.allocator.procedure != nil {
			delete(snap.docs, snap.allocator)
		}
		space.snapshot_destroy(&snap.space_snap)
	}
	snap^ = {}
}

find_plane_in_snap :: proc(snap: ^Snapshot, serial: u64) -> (space.Plane, bool) {
	for sp in snap.space_snap.planes {
		if sp.serial == serial {
			return sp.plane, true
		}
	}
	return {}, false
}

validate_snapshot_docs :: proc(snap: ^Snapshot, capacities: Capacities) -> Status {
	if len(snap.docs) != len(snap.space_snap.planes) {
		return .Invalid
	}
	if len(snap.docs) > capacities.planes || len(snap.space_snap.connectors) > capacities.links {
		return .Full
	}
	for d, i in snap.docs {
		if d.serial == 0 || d.serial > snap.space_snap.issued {
			return .Invalid
		}
		if !utf8.valid_string(d.text) {
			return .Invalid
		}
		for j in 0 ..< i {
			if snap.docs[j].serial == d.serial {
				return .Invalid
			}
		}
		plane, found := find_plane_in_snap(snap, d.serial)
		if !found {
			return .Invalid
		}
		if bst := validate_body(d.body, plane); bst != .Ok {
			return bst
		}
	}
	for sp, i in snap.space_snap.planes {
		if sp.serial == 0 {
			return .Invalid
		}
		for j in 0 ..< i {
			if snap.space_snap.planes[j].serial == sp.serial {
				return .Invalid
			}
		}
		found := false
		for d in snap.docs {
			if d.serial == sp.serial {
				found = true
			}
		}
		if !found {
			return .Invalid
		}
	}
	return .Ok
}

dispose_candidate :: proc(cand: ^Storage) {
	if cand == nil {
		return
	}
	a := cand.allocator
	for i in 0 ..< len(cand.bindings) {
		if cand.bindings[i].occupied {
			re.destroy(&cand.bindings[i].panel)
		}
	}
	space.scratch_destroy(&cand.scratch)
	space.destroy(&cand.scene)
	if cand.connector_scratch != nil {
		delete(cand.connector_scratch, a)
	}
	if cand.bindings != nil {
		delete(cand.bindings, a)
	}
	free(cand, a)
}

// load borrows a well-formed snapshot object, validates it, builds and
// lays out every candidate panel by serial, then swaps storage pointers
// and advances the epoch. Any failure disposes the candidate only.
load :: proc(host: ^Host, snap: ^Snapshot) -> Status {
	if sts := enter(host); sts != .Ok {
		return sts
	}
	defer leave(host)
	st := host.st
	if snap == nil || snap.magic != SNAPSHOT_MAGIC || snap.version != 1 {
		return .Invalid
	}
	if bst := validate_snapshot_docs(snap, st.capacities); bst != .Ok {
		return bst
	}
	if !panels_quiet(st) {
		return .Busy
	}
	if st.epoch == max(u64) {
		return .Exhausted
	}
	a := st.allocator
	cand, cerr := new(Storage, a)
	if cerr != nil || cand == nil {
		return .Out_Of_Memory
	}
	cand.allocator = a
	cand.style = st.style
	cand.capacities = st.capacities
	cand.epoch = st.epoch + 1
	cand.revision = 1
	bindings, berr := make([]Binding, st.capacities.planes, a)
	if berr != nil {
		free(cand, a)
		return .Out_Of_Memory
	}
	cand.bindings = bindings
	conn_scratch, cerr2 := make([]space.Connector, st.capacities.links, a)
	if cerr2 != nil {
		dispose_candidate(cand)
		return .Out_Of_Memory
	}
	cand.connector_scratch = conn_scratch
	vp := space.viewport_of(&st.scene)
	if sst := space.restore(&snap.space_snap, &cand.scene, a, st.capacities.planes, st.capacities.links, vp); sst != .Ok {
		dispose_candidate(cand)
		return map_space(sst)
	}
	if sst := space.scratch_init(&cand.scratch, a, st.capacities.planes, st.capacities.spans); sst != .Ok {
		dispose_candidate(cand)
		return map_space(sst)
	}
	slot := 0
	for d in snap.docs {
		plane, gst := space.get(&cand.scene, space.Handle(d.serial))
		if gst != .Ok {
			dispose_candidate(cand)
			return map_space(gst)
		}
		b := &cand.bindings[slot]
		b^ = {}
		style := plain_style(cand.style)
		if e := re.init(&b.panel, d.text, nil, style, a); e != .None {
			dispose_candidate(cand)
			return map_panel(host, e)
		}
		pw, ph := panel_size(d.body, plane)
		if r := re.configure(&b.panel, panel_viewport(pw, ph, false), style); r.err != .None {
			re.destroy(&b.panel)
			dispose_candidate(cand)
			return map_panel(host, r.err)
		}
		if e := re.layout(&b.panel); e != .None {
			re.destroy(&b.panel)
			dispose_candidate(cand)
			return map_panel(host, e)
		}
		b.occupied = true
		b.serial = d.serial
		b.handle = space.Handle(d.serial)
		b.body = d.body
		b.read_only = d.read_only
		b.last_gen = re.state(&b.panel).generation
		slot += 1
	}
	old := st
	host.st = cand
	destroy_storage(old)
	return .Ok
}
