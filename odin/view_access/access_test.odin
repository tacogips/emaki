#+test
#+build darwin
package view_access

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import ax "../../vendor/gekko/accessibility"

CLIP :: Rect{0, 0, 80, 40}
NODES :: [2]Node{
	{id = 11, name = "Enabled", frame = {1, 1, 10, 10}, role = .Button, actions = {.Press}},
	{id = 12, name = "Disabled", frame = {15, 1, 10, 10}, role = .Button, actions = {.Press}, disabled = true, order = 1},
}

@(private = "file")
Probe :: struct {
	access: Access,
	view: ^NS.Object, // lifetime: Probe retains the view through detach.
	calls: int,
	try_close, closed_inside: bool,
}

@(private = "file")
wake :: proc(user: rawptr) {
	p := (^Probe)(user) // lifetime: the test holds Probe through detach.
	p.calls += 1
	if p.try_close {p.closed_inside = close(&p.access)}
}

@(private = "file")
open_probe :: proc(t: ^testing.T, p: ^Probe, allocator := context.allocator) -> bool {
	p.view = intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSView")), "new")
	if !testing.expect(t, p.view != nil) {return false}
	if !testing.expect(t, ax.test_attach_view(&p.access.bridge, p.view)) {
		p.view->release()
		p.view = nil
		return false
	}
	adopt(&p.access, wake, p, allocator)
	return true
}

@(private = "file")
close_probe :: proc(t: ^testing.T, p: ^Probe) {
	if testing.expect(t, close(&p.access)) {p.view->release()}
}

@(private = "file")
children :: proc(o: ^NS.Object) -> ^NS.Object {
	return intrinsics.objc_send(^NS.Object, o, "accessibilityChildren")
}

@(private = "file")
child :: proc(o: ^NS.Object, index: uint) -> ^NS.Object {
	items := children(o)
	if index >= intrinsics.objc_send(uint, items, "count") {return nil}
	return intrinsics.objc_send(^NS.Object, items, "objectAtIndex:", index)
}

@(private = "file")
press :: proc(o: ^NS.Object) -> bool {
	return intrinsics.objc_send(bool, o, "accessibilityPerformPress")
}

@(private = "file")
Allocations :: struct {
	backing: runtime.Allocator,
	count, fail_at: int,
}

@(private = "file")
allocate :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, align: int,
                 old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	a := (^Allocations)(data) // lifetime: test holds the allocator through detach.
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		a.count += 1
		if a.count == a.fail_at {return nil, .Out_Of_Memory}
	}
	return a.backing.procedure(a.backing.data, mode, size, align, old, old_size, loc)
}

@(test)
equal_input_is_quiet :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	memory := Allocations{backing = context.allocator}
	p: Probe
	if !open_probe(t, &p, {allocate, &memory}) {return}
	defer close_probe(t, &p)
	nodes := NODES
	if !testing.expect(t, sync(&p.access, 0, "Toolbar", CLIP, nodes[:])) {return}
	group := child(p.view, 0)
	button := child(group, 0)
	if !testing.expect(t, button != nil) {return}
	count := memory.count
	for _ in 0 ..< 2 {
		testing.expect(t, sync(&p.access, 0, "Toolbar", CLIP, nodes[:]))
		testing.expect(t, child(p.view, 0) == group && child(group, 0) == button)
	}
	testing.expect_value(t, memory.count, count)
	nodes[0].selected = true
	testing.expect(t, sync(&p.access, 0, "Toolbar", CLIP, nodes[:]))
	testing.expect(t, child(group, 0) == button)
	testing.expect(t, intrinsics.objc_send(bool, button, "isAccessibilitySelected"))
}

@(test)
press_comes_back_once :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Probe
	if !open_probe(t, &p) {return}
	defer close_probe(t, &p)
	nodes := NODES
	if !testing.expect(t, sync(&p.access, 2, "Toolbar", CLIP, nodes[:])) {return}
	group := child(p.view, 0)
	button := child(group, 0)
	if !testing.expect(t, button != nil && child(group, 1) != nil) {return}
	button->retain()
	defer button->release()
	testing.expect(t, !press(child(group, 1)))
	testing.expect_value(t, p.calls, 0)
	testing.expect(t, press(button))
	testing.expect_value(t, p.calls, 1)
	testing.expect(t, pending(&p.access), "accepted press is not pending")
	region, id, ok := next(&p.access)
	testing.expect(t, ok && region == 2 && id == 11)
	_, _, ok = next(&p.access)
	testing.expect(t, !ok && !pending(&p.access))
	testing.expect(t, press(button))
	testing.expect(t, hide(&p.access, 2))
	_, _, ok = next(&p.access)
	testing.expect(t, !ok && !pending(&p.access))
	testing.expect(t, !press(button))
}

@(test)
close_is_exact :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Probe
	if !open_probe(t, &p) {return}
	defer close_probe(t, &p)
	original := intrinsics.objc_find_class("NSView")
	nodes := NODES
	if !testing.expect(t, sync(&p.access, 0, "Toolbar", CLIP, nodes[:])) {return}
	p.try_close = true
	testing.expect(t, press(child(child(p.view, 0), 0)))
	testing.expect(t, p.calls == 1 && !p.closed_inside && is_open(&p.access))
	if !testing.expect(t, close(&p.access)) {return}
	testing.expect(t, !is_open(&p.access))
	testing.expect(t, ObjC.object_getClass(ObjC.id(p.view)) == original)
	testing.expect(t, close(&p.access))
	if !testing.expect(t, ax.test_attach_view(&p.access.bridge, p.view)) {return}
	adopt(&p.access, wake, &p, context.allocator)
	testing.expect(t, close(&p.access))
	testing.expect(t, ObjC.object_getClass(ObjC.id(p.view)) == original)
}

@(test)
failed_sync_hides :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	memory := Allocations{backing = context.allocator}
	p: Probe
	if !open_probe(t, &p, {allocate, &memory}) {return}
	defer close_probe(t, &p)
	nodes := NODES
	if !testing.expect(t, sync(&p.access, 0, "Toolbar", CLIP, nodes[:])) {return}
	allocations := memory.count
	if !testing.expect(t, allocations > 2 && hide(&p.access, 0)) {return}
	for i in 1 ..= allocations {
		memory.count, memory.fail_at = 0, i
		testing.expect(t, !sync(&p.access, 0, "Toolbar", CLIP, nodes[:]))
		testing.expect(t, child(p.view, 0) == nil)
		memory.fail_at = 0
		if !testing.expect(t, sync(&p.access, 0, "Toolbar", CLIP, nodes[:])) {return}
		testing.expect(t, child(child(p.view, 0), 0) != nil)
		if !testing.expect(t, hide(&p.access, 0)) {return}
	}
	if !testing.expect(t, sync(&p.access, 0, "Toolbar", CLIP, nodes[:])) {return}
	memory.fail_at = memory.count + 1
	nodes[1].name = "Updated"
	testing.expect(t, !sync(&p.access, 0, "Toolbar", CLIP, nodes[:]))
	testing.expect(t, child(p.view, 0) == nil)
}
