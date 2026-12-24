#+build darwin
#+test
package emaki_diagram_window

// The production installer, native items, target selectors and receiver on a headless host.
// Menus and items are real AppKit objects. No window is created or presented and no menu is
// tracked. Selections are sent through each item's own target and action.

import "base:intrinsics"
import "core:mem"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import input "../diagram_input"
import window "../../vendor/gekko/window"

native_item :: proc(h: ^Host, key: string) -> ^NS.Object {
	for it in h.consumer.items {
		if it.key == key {return it.item}
	}
	return nil
}

native_send :: proc(item: ^NS.Object) {
	if item == nil {return}
	target := intrinsics.objc_send(^NS.Object, item, "target")
	if target == nil {return}
	action := intrinsics.objc_send(NS.SEL, item, "action")
	intrinsics.objc_send(nil, target, "performSelector:withObject:", action, item)
}

native_choose :: proc(t: ^testing.T, h: ^Host, key: string) {
	item := native_item(h, key)
	testing.expectf(t, item != nil, "no native item %s", key)
	native_send(item)
}

// What AppKit does before showing the menu.
native_open :: proc(h: ^Host) {
	delegate := intrinsics.objc_send(^NS.Object, h.consumer.menu, "delegate")
	intrinsics.objc_send(nil, delegate, "menuNeedsUpdate:", h.consumer.menu)
}

native_title :: proc(item: ^NS.Object) -> string {
	if item == nil {return ""}
	s := intrinsics.objc_send(^NS.Object, item, "title")
	out, _ := strings.clone(string(intrinsics.objc_send(cstring, s, "UTF8String")), context.temp_allocator)
	return out
}

result_text :: proc(h: ^Host) -> string {
	return string(h.consumer.text[:h.consumer.text_len])
}

installed_lib_host :: proc(t: ^testing.T, f: ^Lib_Fake, doc: string, read_only := false) -> ^Host {
	h, ok := lib_host(f, doc, read_only)
	if !testing.expect(t, ok, "open") {return nil}
	if !testing.expect(t, consumer_install(h, nil), "install") {
		host_free(h)
		return nil
	}
	return h
}

installed_host :: proc(t: ^testing.T, source: string, read_only := false) -> ^Host {
	h := open_or_fail(t, source, read_only)
	if h == nil {return nil}
	if !testing.expect(t, consumer_install(h, nil), "install") {
		host_free(h)
		return nil
	}
	return h
}

@(test)
native_items_have_names_states_and_distinct_tags_and_follow_the_catalog :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h := installed_lib_host(t, &f, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	testing.expect(t, !consumer_install(h, nil), "one live registration per host")
	testing.expect_value(t, len(h.consumer.items), len(h.menu.entries) + 2)
	rows := intrinsics.objc_send(NS.Integer, h.consumer.menu, "numberOfItems")
	testing.expect_value(t, int(rows), len(h.consumer.items) + 1)
	for it, i in h.consumer.items {
		testing.expect(t, it.tag > 0 && intrinsics.objc_send(bool, it.item, "isEnabled"))
		testing.expect_value(t, intrinsics.objc_send(NS.Integer, it.item, "tag"), it.tag)
		for other in h.consumer.items[i + 1:] {
			testing.expect(t, other.tag != it.tag)
		}
	}
	testing.expect_value(t, native_title(native_item(h, "flip_h")), "Flip H")
	testing.expect_value(t, native_title(native_item(h, ACTION_RELOAD)), "Reload Libraries")
	// Two shapes share a display name. The key behind each item still selects its own shape.
	testing.expect_value(t, native_title(native_item(h, "shape:custom/rect")), "Rect")
	testing.expect_value(t, native_title(native_item(h, "shape:flowchart/rect")), "Rect")
	native_choose(t, h, "shape:custom/rect")
	testing.expect_value(t, h.ctrl.tool_shape, "custom/rect")
	native_choose(t, h, "shape:flowchart/rect")
	testing.expect_value(t, h.ctrl.tool_shape, "flowchart/rect")

	// Removal and return: a retained sender stays stale even when its shape comes back.
	old := native_item(h, "shape:custom/rect")
	old->retain()
	defer old->release()
	f.bytes[0] = lib_line("custom/other")
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, consumer_receive(h.consumer, old), Action_Result.Stale)
	native_open(h)
	testing.expect(t, native_item(h, "shape:custom/rect") == nil && native_item(h, "shape:custom/other") != nil)
	f.bytes[0] = base
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	native_open(h)
	native_choose(t, h, "select")
	native_send(old)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	native_choose(t, h, "shape:custom/rect")
	testing.expect_value(t, h.ctrl.tool_shape, "custom/rect")
}

@(test)
native_selections_deliver_one_changed_per_published_edit_only :: proc(t: ^testing.T) {
	h := installed_host(t, ZOOM_BOXES)
	if h == nil {return}
	defer host_free(h)
	testing.expect(t, press(h, window.KEY_A, {.Command}))
	testing.expect_value(t, h.consumer.changed, 0)
	red := func_flip(h, "red")
	native_choose(t, h, "flip_h")
	flipped := func_flip(h, "red")
	testing.expect(t, flipped[0] != red[0])
	testing.expect_value(t, h.consumer.changed, 1)
	native_choose(t, h, "flip_v")
	testing.expect_value(t, h.consumer.changed, 2)
	native_choose(t, h, "undo")
	testing.expect_value(t, func_flip(h, "red"), flipped)
	native_choose(t, h, "undo") // back to the clean baseline is still one change
	testing.expect(t, h.lc.clean)
	testing.expect_value(t, h.consumer.changed, 4)
	native_choose(t, h, "redo")
	testing.expect_value(t, h.consumer.changed, 5)

	redraws := h.display_requests
	h.lc.req = false
	native_choose(t, h, "zoom_in")
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, u32(12500))
	testing.expect(t, h.display_requests > redraws)
	native_choose(t, h, "zoom_out")
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, u32(10000))
	native_choose(t, h, "fit")
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, u32(7040))
	native_choose(t, h, "straight")
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Connect_Straight)
	native_choose(t, h, "orthogonal")
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Connect_Orthogonal)
	native_choose(t, h, "select")
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	testing.expect_value(t, h.consumer.changed, 5) // tools and camera are not document changes

	native_choose(t, h, "undo")
	testing.expect_value(t, h.consumer.changed, 6)
	native_choose(t, h, "undo") // empty history publishes nothing
	testing.expect_value(t, h.consumer.changed, 6)
	for i in 0 ..< 6 {
		testing.expect_value(t, h.consumer.events[i].kind, Consumer_Event_Kind.Changed)
	}
	testing.expect_value(t, h.consumer.nevents, 6)
}

@(test)
key_and_gesture_edits_reach_the_same_receiver :: proc(t: ^testing.T) {
	h := installed_host(t, TWO_BOXES)
	if h == nil {return}
	defer host_free(h)
	drag_box(h, 90, 160)
	testing.expect(t, x_of(h, "box") > 40, "the drag published a move")
	testing.expect_value(t, h.consumer.changed, 1)
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect_value(t, h.consumer.changed, 2)
}

@(test)
read_only_native_menu_has_no_editing_or_json_action :: proc(t: ^testing.T) {
	h := installed_host(t, ZOOM_BOXES, true)
	if h == nil {return}
	defer host_free(h)
	for key in ([]string{"flip_h", "flip_v", "undo", "redo", "straight", "orthogonal", "shape:flowchart/rect", ACTION_RUN_JSON, ACTION_RELOAD}) {
		testing.expectf(t, native_item(h, key) == nil, "hidden %s", key)
	}
	native_choose(t, h, "zoom_in")
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, u32(12500))
	testing.expect_value(t, host_execute_json(h, `{"cmd":"undo"}`), Json_Run.Refused)
	testing.expect_value(t, h.consumer.changed, 0)
}

@(test)
foreign_busy_failed_rebuilt_and_released_senders_are_harmless :: proc(t: ^testing.T) {
	a := installed_host(t, ZOOM_BOXES)
	b := installed_host(t, ZOOM_BOXES)
	if a == nil || b == nil {return}
	defer host_free(b)
	zoom :: proc(h: ^Host) -> u32 {
		return input.controller_camera(&h.ctrl).zoom
	}
	item := native_item(a, "zoom_in")
	item->retain()
	defer item->release()

	// Foreign: another registration's target refuses the item.
	action := ObjC.sel_registerName("emakiAction:")
	intrinsics.objc_send(nil, b.consumer.target, "performSelector:withObject:", action, item)
	testing.expect_value(t, zoom(a), u32(10000))
	testing.expect_value(t, zoom(b), u32(10000))

	a.busy = true
	nested := a.nested_dropped
	native_send(item)
	a.busy = false
	testing.expect_value(t, zoom(a), u32(10000))
	testing.expect_value(t, a.nested_dropped, nested + 1)
	a.failed = true
	native_send(item)
	a.failed = false
	testing.expect_value(t, zoom(a), u32(10000))
	a.stopping = true
	testing.expect_value(t, consumer_receive(a.consumer, item), Action_Result.Not_Live)
	a.stopping = false
	native_send(item) // still current: admitted
	testing.expect_value(t, zoom(a), u32(12500))

	native_open(a) // rebuild
	testing.expect(t, intrinsics.objc_send(^NS.Object, item, "target") == nil, "a replaced sender is disconnected")
	testing.expect_value(t, consumer_receive(a.consumer, item), Action_Result.Stale)

	current := native_item(a, "zoom_in")
	current->retain()
	defer current->release()
	target := a.consumer.target
	target->retain()
	defer target->release()
	host_free(a)
	testing.expect(t, intrinsics.objc_send(^NS.Object, current, "target") == nil)
	intrinsics.objc_send(nil, target, "performSelector:withObject:", action, current) // late delivery
}

@(test)
an_exhausted_identity_publishes_no_partial_menu :: proc(t: ^testing.T) {
	h := installed_host(t, ZOOM_BOXES)
	if h == nil {return}
	defer host_free(h)
	h.consumer.next_tag = max(int) - 1 // room for one item only
	native_open(h)
	testing.expect_value(t, len(h.consumer.items), 0)
	testing.expect_value(t, int(intrinsics.objc_send(NS.Integer, h.consumer.menu, "numberOfItems")), 0)
}

@(test)
the_edit_init_hook_registers_and_close_revokes :: proc(t: ^testing.T) {
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h, ok := lib_host(&f, LIB_DOC)
	if !testing.expect(t, ok) {return}
	defer host_free(h)
	testing.expect(t, host_init(nil, h, window.Native{}, nil))
	testing.expect(t, h.consumer != nil && h.on_reloaded.call != nil)
	item := native_item(h, "zoom_in")
	item->retain()
	defer item->release()
	host_close(nil, h, window.Native{}, .Requested)
	testing.expect(t, h.consumer == nil && h.on_reloaded.call == nil)
	testing.expect(t, intrinsics.objc_send(^NS.Object, item, "target") == nil)
}

@(test)
libraries_reloaded_and_errors_reach_the_native_receiver_in_order :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h := installed_lib_host(t, &f, LIB_DOC)
	if h == nil {return}
	c := h.consumer
	builtin := len(shape_defs(h)) - 1
	testing.expect_value(t, c.nevents, 0) // startup never notifies

	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Unchanged)
	testing.expect_value(t, c.nevents, 0)
	// A manual request publishes an unchanged set.
	epoch := h.binding.catalog_epoch
	native_choose(t, h, ACTION_RELOAD)
	testing.expect_value(t, c.reloaded, 1)
	testing.expect_value(t, c.events[0], Consumer_Event{kind = .Libraries_Reloaded, count = builtin + 1, epoch = h.binding.catalog_epoch})
	testing.expect(t, h.binding.catalog_epoch > epoch)
	testing.expect(t, strings.contains(result_text(h), "libraries reloaded: "), result_text(h))

	two := strings.concatenate({base, lib_line("custom/two")}, context.temp_allocator)
	f.bytes[0] = two
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, c.events[1].count, builtin + 2)

	f.bytes[0] = "not json\n"
	testing.expect_value(t, tick(h, 3 * INTERVAL), Reload_Outcome.Failed)
	testing.expect_value(t, c.errors, 1)
	testing.expect_value(t, c.events[2].kind, Consumer_Event_Kind.Library_Error)
	testing.expect(t, strings.contains(title_of(h), "libraries: parse: source 1 (lib.jsonl) line 1:"), title_of(h))
	testing.expect_value(t, tick(h, 4 * INTERVAL), Reload_Outcome.Failed)
	native_open(h)
	native_choose(t, h, ACTION_RELOAD)
	testing.expect_value(t, c.errors, 1) // repeats are suppressed
	testing.expect_value(t, c.reloaded, 2)

	f.bytes[0] = base
	testing.expect_value(t, tick(h, 5 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, c.reloaded, 3)
	testing.expect_value(t, c.events[3].count, builtin + 1)
	testing.expect_value(t, h.warning_len, 0)
	testing.expect(t, !strings.contains(title_of(h), "libraries: parse"), title_of(h))
	testing.expect_value(t, c.nevents, 4)

	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
an_incoherent_publication_delivers_no_success :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h := installed_lib_host(t, &f, LIB_DOC)
	if h == nil {return}
	defer host_free(h)
	h.lc.epoch += 1 // the lifecycle no longer matches the binding
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"R"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect(t, h.failed)
	testing.expect_value(t, h.consumer.reloaded, 0)
	testing.expect(t, string(h.status[:h.status_len]) != "libraries reloaded")
}

Ask_Script :: struct {
	text:  string,
	asked: int,
}

scripted_ask :: proc(data: rawptr, allocator: mem.Allocator) -> (text: string, ok: bool) {
	s := (^Ask_Script)(data)
	s.asked += 1
	out, err := strings.clone(s.text, allocator)
	return out, err == nil
}

@(test)
native_run_json_shares_the_session_and_delivers_one_changed_per_success :: proc(t: ^testing.T) {
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h := installed_lib_host(t, &f, LIB_DOC)
	if h == nil {return}
	defer host_free(h)
	script: Ask_Script
	h.consumer.ask = scripted_ask
	h.consumer.ask_data = &script
	run :: proc(t: ^testing.T, h: ^Host, script: ^Ask_Script, text: string) {
		script.text = text
		native_choose(t, h, ACTION_RUN_JSON)
	}
	clean, _ := canonical_text(h)
	defer delete(clean, h.allocator)
	count := count_of(h)

	run(t, h, &script, `{"cmd":"list_shapes","namespace":"nowhere"}`)
	testing.expect_value(t, result_text(h), `{"shapes":[]}`)
	testing.expect_value(t, h.consumer.changed, 1)
	testing.expect_value(t, gen_of(h), u64(1))

	redraws := h.display_requests
	h.lc.req = false
	run(t, h, &script, `{"cmd":"set_camera","panX":3,"panY":4,"zoom":2}`)
	testing.expect_value(t, result_text(h), `{"panX":3.0,"panY":4.0,"zoom":2.0}`)
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, u32(20000))
	testing.expect_value(t, h.consumer.changed, 2)
	testing.expect(t, h.display_requests > redraws)

	run(t, h, &script, `{"cmd":"apply_ops","ops":[{"op":"add_element","id":"j","shape":"custom/rect","x":500,"y":40}]}`)
	testing.expect_value(t, h.consumer.changed, 3) // never a second edit event
	testing.expect_value(t, count_of(h), count + 1)
	// A created pair is [caller ref or null, full ID]; this operation gave no ref.
	testing.expect_value(t, result_text(h), `{"canRedo":false,"canUndo":true,"created":[[null,"j"]],"touched":1}`)
	testing.expect(t, !h.lc.clean)
	testing.expect(t, host_single_authority(h))

	run(t, h, &script, `{"cmd":"undo"}`)
	testing.expect_value(t, h.consumer.changed, 4)
	testing.expect(t, h.lc.clean)

	gen := gen_of(h)
	for bad in ([]string{`{"cmd":`, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["nope"],"dx":1,"dy":1}]}`}) {
		h.consumer.text_len = 0
		run(t, h, &script, bad)
		testing.expect(t, h.consumer.text_len > 0, "the diagnostic is shown")
		testing.expect_value(t, h.consumer.changed, 4)
		testing.expect_value(t, gen_of(h), gen)
	}
	after, _ := canonical_text(h)
	defer delete(after, h.allocator)
	testing.expect_value(t, after, clean)
	testing.expect_value(t, script.asked, 6)
	testing.expect_value(t, h.warning_len, 0)
	testing.expect(t, h.consumer.changed == h.consumer.nevents)
}

// What happens inside the modal prompt's nested run loop before it returns a command.
Modal_Event :: enum u8 {
	Stop,
	Reload,
	Release,
}

Modal_Script :: struct {
	h:     ^Host,
	event: Modal_Event,
	asked: int,
}

modal_ask :: proc(data: rawptr, allocator: mem.Allocator) -> (text: string, ok: bool) {
	s := (^Modal_Script)(data)
	s.asked += 1
	switch s.event {
	case .Stop:
		s.h.stopping = true
	case .Reload:
		_ = host_reload_libraries(s.h)
	case .Release:
		consumer_release(s.h)
	}
	// A valid mutation: running it after the event would be visible.
	out, err := strings.clone(`{"cmd":"apply_ops","ops":[{"op":"add_element","id":"late","shape":"custom/rect","x":500,"y":40}]}`, allocator)
	return out, err == nil
}

@(test)
a_json_prompt_is_admitted_again_after_its_nested_loop :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h := installed_lib_host(t, &f, LIB_DOC)
	if h == nil {return}
	script := Modal_Script{h = h}
	h.consumer.ask = modal_ask
	h.consumer.ask_data = &script
	gen := gen_of(h)
	count := count_of(h)
	clean, _ := canonical_text(h) // freed before the final leak check

	script.event = .Stop
	testing.expect_value(t, consumer_receive(h.consumer, native_item(h, ACTION_RUN_JSON)), Action_Result.Not_Live)
	h.stopping = false
	testing.expect_value(t, count_of(h), count)

	script.event = .Reload
	testing.expect_value(t, consumer_receive(h.consumer, native_item(h, ACTION_RUN_JSON)), Action_Result.Stale)
	testing.expect_value(t, h.consumer.reloaded, 1)
	testing.expect_value(t, h.consumer.changed, 0)
	testing.expect_value(t, count_of(h), count)
	// The committed reload advances the generation once; the stale command writes nothing.
	testing.expect_value(t, gen_of(h), gen + 1)
	testing.expect(t, h.lc.clean)
	after_reload, _ := canonical_text(h)
	testing.expect_value(t, after_reload, clean)
	delete(after_reload, h.allocator)
	delete(clean, h.allocator)
	testing.expect_value(t, h.consumer.nevents, 1)

	// Released inside its own native callback: the registration is freed only on return.
	native_open(h)
	item := native_item(h, ACTION_RUN_JSON)
	item->retain()
	defer item->release()
	script.event = .Release
	native_send(item)
	testing.expect_value(t, script.asked, 3)
	testing.expect(t, h.consumer == nil && h.on_reloaded.call == nil)
	testing.expect(t, intrinsics.objc_send(^NS.Object, item, "target") == nil)
	testing.expect_value(t, count_of(h), count)
	testing.expect_value(t, gen_of(h), gen + 1)

	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
