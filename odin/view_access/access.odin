#+build darwin
// Package view_access gives the painted controls of one window native accessibility
// elements. It holds Gekko's bridge, up to REGIONS groups of nodes and the wake after a
// press. It knows no pane, toolbar or painter. Main thread only.
package view_access

import "base:runtime"
import ax "../../vendor/gekko/accessibility"
import window "../../vendor/gekko/window"

REGIONS :: ax.MAX_CANVASES
CAPACITY :: 32

Node :: ax.Canvas_Node
Rect :: ax.Canvas_Rect
Request :: #type proc(user: rawptr)

// Zero initialize. Stable address from open to a successful close.
Access :: struct {
	bridge:  ax.Bridge,
	regions: [REGIONS]ax.Canvas,
	shown:   bit_set[0 ..< REGIONS; u8],
	up:      bool,
	waiting: bool, // a press was accepted and not yet taken
	request: Request,
	user:    rawptr, // lifetime: owned by the host until close succeeds
	allocator: runtime.Allocator,
}

// Attaches to the content view of a live window. request runs inside the native press and
// may only ask for a later service turn. False leaves the access empty.
open :: proc(a: ^Access, w: ^window.Window, request: Request, user: rawptr, allocator: runtime.Allocator) -> bool {
	if a == nil || a.up || request == nil || !ax.attach(&a.bridge, w) {return false}
	adopt(a, request, user, allocator)
	return true
}

@(private)
adopt :: proc(a: ^Access, request: Request, user: rawptr, allocator: runtime.Allocator) {
	// A freshly attached bridge is ready on the main thread.
	// lifetime: the host keeps a at a stable address until close succeeds.
	if !ax.wake_on_press(&a.bridge, woken, a) {panic("fresh accessibility bridge refused wake")}
	a.up, a.request, a.user, a.allocator = true, request, user, allocator
}

@(private)
woken :: proc(user: rawptr) {
	a := (^Access)(user) // lifetime: the host owns Access until detach
	a.waiting = true
	a.request(a.user)
}

// Repeatable. False: a native call is on the stack and everything stays borrowed.
close :: proc(a: ^Access) -> bool {
	if a == nil || !a.up {return true}
	if !ax.detach(&a.bridge) {return false}
	a^ = {}
	return true
}

is_open :: proc(a: ^Access) -> bool {return a != nil && a.up}
pending :: proc(a: ^Access) -> bool {return a != nil && a.up && a.waiting}

// Makes region i exactly the given nodes, in view points with a top-left origin. An empty
// clip or no nodes hides the region. Equal input changes and allocates nothing. On a
// failure the region is hidden, never half current.
sync :: proc(a: ^Access, i: int, name: string, clip: Rect, nodes: []Node) -> bool {
	if a == nil || !a.up || i < 0 || i >= REGIONS {return false}
	if len(nodes) == 0 || !(clip.width > 0) || !(clip.height > 0) {return hide(a, i)}
	c := &a.regions[i]
	if i not_in a.shown {
		if ax.canvas_attach(c, &a.bridge, name, clip, max(len(nodes), CAPACITY), a.allocator) != .None {return false}
		a.shown += {i}
	}
	if !put_all(c, clip, nodes) {
		_ = hide(a, i)
		return false
	}
	return true
}

@(private)
put_all :: proc(c: ^ax.Canvas, clip: Rect, nodes: []Node) -> bool {
	if ax.canvas_set_view(c, clip, {x = clip.x, y = clip.y, scale = 1}) != .None || !ax.canvas_begin_pass(c) {return false}
	for node in nodes {
		if ax.canvas_put(c, node) != .None {return false}
	}
	_, ended := ax.canvas_end_pass(c)
	return ended && ax.canvas_commit(c)
}

hide :: proc(a: ^Access, i: int) -> bool {
	if a == nil || !a.up || i < 0 || i >= REGIONS {return false}
	if i not_in a.shown {return true}
	if !ax.canvas_detach(&a.regions[i]) {return false}
	a.shown -= {i}
	return true
}

next :: proc(a: ^Access) -> (region: int, id: u64, ok: bool) {
	if a == nil || !a.up {return}
	for i in a.shown {
		if event, got := ax.canvas_next_action(&a.regions[i]); got {return i, event.id, true}
	}
	a.waiting = false
	return
}
