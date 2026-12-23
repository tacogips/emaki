#+build darwin
package emaki_diagram_window

// The one native consumer of the action menu and the reload hook (native-consumer.md). It owns
// an AppKit Actions pull-down in the title bar, the native items bound to one menu identity and
// the receiver of synchronous results. A sender is admitted only when its target still resolves
// to a live registration, the item is the one built by that registration and the menu and both
// epochs are current. Views exist only when a window is given, so a headless host runs the same
// installer, items, target selectors and receiver.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import catalog "../diagram_catalog"
import bridge "../diagram_command"
import edit "../diagram_edit"
import input "../diagram_input"

CONSUMER_CLASS_NAME :: "EmakiDiagramActions"
ACTION_RELOAD :: "reload_libraries"
ACTION_RUN_JSON :: "run_json"
MAX_REGISTRATIONS :: 64
EVENT_LOG_SIZE :: 64

Consumer_Event_Kind :: enum u8 {
	Changed,
	Libraries_Reloaded,
	Library_Error,
}

Consumer_Event :: struct {
	kind:  Consumer_Event_Kind,
	count: int, // total active shapes of a reload
	epoch: u64, // catalog identity of a reload
}

Native_Item :: struct {
	item:          ^NS.Object, // owned
	tag:           NS.Integer, // positive, never reused within a registration
	key:           string, // owned
	menu_id:       u64,
	session_epoch: u64,
	catalog_epoch: u64,
}

// Asks for one command. The text is allocated from `allocator`.
Json_Ask :: #type proc(data: rawptr, allocator: mem.Allocator) -> (text: string, ok: bool)

Json_Run :: enum u8 {
	Ok,
	Command_Error, // the request was refused with a diagnostic, nothing changed
	Native_Failure,
	Refused, // the host did not admit the request
}

Consumer :: struct {
	h:         ^Host, // nil after release
	allocator: mem.Allocator,
	id:        u64,
	target:    ^NS.Object, // owned: action receiver and menu delegate
	menu:      ^NS.Object, // owned
	items:     [dynamic]Native_Item,
	next_tag:  int,
	// views, nil without a window
	accessory: ^NS.Object,
	holder:    ^NS.Object,
	popup:     ^NS.Object,
	label:     ^NS.Object,
	// receiver
	events:    [EVENT_LOG_SIZE]Consumer_Event,
	nevents:   int,
	changed:   int,
	reloaded:  int,
	errors:    int,
	text:      [256]u8, // latest result shown in the accessory
	text_len:  int,
	dirty:     bool, // the label is behind `text`
	depth:     int, // native callbacks on the stack
	dead:      bool, // released inside a callback: freed when it returns
	ask:       Json_Ask,
	ask_data:  rawptr,
}

@(private = "file")
g_lock: sync.Mutex
@(private = "file")
g_live: [MAX_REGISTRATIONS]^Consumer
@(private = "file")
g_class_once: sync.Once
@(private = "file")
g_class: NS.Class

// ---- class and registry ------------------------------------------------------------------

@(private = "file")
imp_action :: proc "c" (self: ^NS.Object, _: NS.SEL, sender: ^NS.Object) {
	context = runtime.default_context()
	c := consumer_of(self)
	if c == nil || c.h == nil {
		return
	}
	context = c.h.ctx
	NS.scoped_autoreleasepool()
	self->retain() // the target outlives its own callback even if the action releases it
	defer self->release()
	c.depth += 1
	_ = consumer_receive(c, sender)
	c.depth -= 1
	if c.depth == 0 && c.dead {
		consumer_free(c)
	}
}

@(private = "file")
imp_menu_update :: proc "c" (self: ^NS.Object, _: NS.SEL, menu: ^NS.Object) {
	context = runtime.default_context()
	c := consumer_of(self)
	if c == nil || c.h == nil || menu != c.menu {
		return
	}
	context = c.h.ctx
	if c.h.stopping || c.h.busy || !host_accepting(c.h) {
		return
	}
	NS.scoped_autoreleasepool()
	_ = consumer_rebuild(c)
}

@(private = "file")
consumer_class_init :: proc() {
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), CONSUMER_CLASS_NAME, 0)
	if cls == nil {
		return
	}
	ok := bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("emakiAction:"), auto_cast imp_action, "v@:@"))
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("menuNeedsUpdate:"), auto_cast imp_menu_update, "v@:@")) && ok
	if !ok {
		ObjC.objc_disposeClassPair(cls)
		return
	}
	ObjC.objc_registerClassPair(cls)
	g_class = cls
}

@(private = "file")
consumer_of :: proc(target: ^NS.Object) -> ^Consumer {
	sync.mutex_lock(&g_lock)
	defer sync.mutex_unlock(&g_lock)
	for i in 0 ..< MAX_REGISTRATIONS {
		if g_live[i] != nil && g_live[i].target == target {
			return g_live[i]
		}
	}
	return nil
}

@(private = "file")
registry_add :: proc(c: ^Consumer) -> bool {
	sync.mutex_lock(&g_lock)
	defer sync.mutex_unlock(&g_lock)
	for i in 0 ..< MAX_REGISTRATIONS {
		if g_live[i] == nil {
			g_live[i] = c
			return true
		}
	}
	return false
}

@(private = "file")
registry_remove :: proc(c: ^Consumer) {
	sync.mutex_lock(&g_lock)
	defer sync.mutex_unlock(&g_lock)
	for i in 0 ..< MAX_REGISTRATIONS {
		if g_live[i] == c {
			g_live[i] = nil
		}
	}
}

@(private = "file")
objc_class_object :: proc(name: cstring) -> ^NS.Object {
	return (^NS.Object)(ObjC.objc_lookUpClass(name))
}

@(private = "file")
objc_allocate :: proc(name: cstring) -> ^NS.Object {
	cls := objc_class_object(name)
	if cls == nil {
		return nil
	}
	return intrinsics.objc_send(^NS.Object, cls, "alloc")
}

// ---- install and release -----------------------------------------------------------------

// Registers the native menu and the reload hook. `window_object` is the NSWindow, or nil to
// run without views. A partial failure leaves nothing registered.
consumer_install :: proc(h: ^Host, window_object: ^NS.Object) -> bool {
	if h.consumer != nil || h.stopping {
		return false
	}
	NS.scoped_autoreleasepool()
	sync.once_do(&g_class_once, consumer_class_init)
	if g_class == nil {
		return false
	}
	id, idok := fresh_epoch()
	if !idok {
		return false
	}
	c, err := new(Consumer, h.allocator)
	if err != nil {
		return false
	}
	c.h = h
	c.allocator = h.allocator
	c.id = id
	c.next_tag = 1
	c.items = make([dynamic]Native_Item, h.allocator)
	h.consumer = c

	made := intrinsics.objc_send(^NS.Object, (^NS.Object)(g_class), "alloc")
	if made != nil {
		c.target = intrinsics.objc_send(^NS.Object, made, "init")
	}
	raw := objc_allocate("NSMenu")
	title := ns_string("Actions")
	if raw != nil && title != nil {
		c.menu = intrinsics.objc_send(^NS.Object, raw, "initWithTitle:", title)
	}
	if title != nil {
		(^NS.Object)(title)->release()
	}
	if c.target == nil || c.menu == nil {
		consumer_release(h)
		return false
	}
	intrinsics.objc_send(nil, c.menu, "setAutoenablesItems:", bool(false))
	intrinsics.objc_send(nil, c.menu, "setDelegate:", c.target)
	if !consumer_rebuild(c) || !registry_add(c) {
		consumer_release(h)
		return false
	}
	if window_object != nil {
		if !consumer_attach(c, window_object) {
			consumer_release(h)
			return false
		}
		c.ask = native_ask_json
	}
	h.on_reloaded = Reloaded_Hook{data = c, call = consumer_reloaded}
	return true
}

// Ends admission: only scalars change, so this is safe inside any guard or callback.
consumer_revoke :: proc(h: ^Host) {
	c := h.consumer
	if c == nil {
		return
	}
	registry_remove(c)
	if h.on_reloaded.data == rawptr(c) {
		h.on_reloaded = {}
	}
}

// Revokes and then releases the native objects once. Inside a native callback the release
// waits until the callback returns.
consumer_release :: proc(h: ^Host) {
	c := h.consumer
	if c == nil {
		return
	}
	consumer_revoke(h)
	h.consumer = nil
	c.h = nil
	c.dead = true
	if c.depth == 0 {
		consumer_free(c)
	}
}

@(private = "file")
consumer_free :: proc(c: ^Consumer) {
	NS.scoped_autoreleasepool()
	consumer_drop_items(c)
	delete(c.items)
	if c.accessory != nil {
		intrinsics.objc_send(nil, c.accessory, "removeFromParentViewController")
		c.accessory->release()
	}
	if c.label != nil {
		c.label->release()
	}
	if c.popup != nil {
		c.popup->release()
	}
	if c.holder != nil {
		c.holder->release()
	}
	if c.menu != nil {
		intrinsics.objc_send(nil, c.menu, "setDelegate:", (^NS.Object)(nil))
		c.menu->release()
	}
	if c.target != nil {
		c.target->release()
	}
	free(c, c.allocator)
}

// Disconnects every sender before releasing it: a retained old item has no target.
@(private = "file")
consumer_drop_items :: proc(c: ^Consumer) {
	if c.menu != nil {
		intrinsics.objc_send(nil, c.menu, "removeAllItems")
	}
	for it in c.items {
		intrinsics.objc_send(nil, it.item, "setTarget:", (^NS.Object)(nil))
		it.item->release()
		delete(it.key, c.allocator)
	}
	clear(&c.items)
}

// A new item with the given title and no action. The caller owns it.
@(private = "file")
menu_item_make :: proc(label: string, action: bool) -> ^NS.Object {
	title := ns_string(label)
	empty := ns_string("")
	item: ^NS.Object
	raw := objc_allocate("NSMenuItem")
	if raw != nil && title != nil && empty != nil {
		sel: NS.SEL
		if action {
			sel = ObjC.sel_registerName("emakiAction:")
		}
		item = intrinsics.objc_send(^NS.Object, raw, "initWithTitle:action:keyEquivalent:", title, sel, empty)
	}
	if title != nil {
		(^NS.Object)(title)->release()
	}
	if empty != nil {
		(^NS.Object)(empty)->release()
	}
	return item
}

@(private = "file")
consumer_add :: proc(c: ^Consumer, key, label: string, enabled: bool) -> bool {
	h := c.h
	if c.next_tag <= 0 || c.next_tag >= max(int) {
		return false
	}
	owned, err := strings.clone(key, c.allocator)
	if err != nil {
		return false
	}
	item := menu_item_make(label, true)
	if item == nil {
		delete(owned, c.allocator)
		return false
	}
	tag := NS.Integer(c.next_tag)
	intrinsics.objc_send(nil, item, "setTag:", tag)
	intrinsics.objc_send(nil, item, "setTarget:", c.target)
	intrinsics.objc_send(nil, item, "setEnabled:", enabled)
	before := len(c.items)
	append(&c.items, Native_Item{item = item, tag = tag, key = owned, menu_id = h.menu.id, session_epoch = h.menu.session_epoch, catalog_epoch = h.menu.catalog_epoch})
	if len(c.items) == before {
		item->release()
		delete(owned, c.allocator)
		return false
	}
	c.next_tag += 1
	intrinsics.objc_send(nil, c.menu, "addItem:", item)
	return true
}

// Builds the whole native menu from a fresh action menu. Old senders are invalidated first and
// an incomplete menu is never published.
@(private = "file")
consumer_rebuild :: proc(c: ^Consumer) -> bool {
	h := c.h
	consumer_drop_items(c)
	if _, ok := host_action_menu(h); !ok {
		return false
	}
	heading := menu_item_make("Actions", false) // the pull-down shows its first item
	if heading == nil {
		return false
	}
	intrinsics.objc_send(nil, c.menu, "addItem:", heading)
	heading->release()
	good := true
	for e in h.menu.entries {
		label := e.label
		if strings.has_prefix(e.key, "shape:") {
			idx, found := catalog.find_index(h.active_cat, e.key[len("shape:"):])
			if found && len(h.active_cat.meta[idx].name) > 0 {
				label = h.active_cat.meta[idx].name
			}
		}
		good = good && consumer_add(c, e.key, label, e.enabled)
	}
	if h.libs != nil {
		good = good && consumer_add(c, ACTION_RELOAD, "Reload Libraries", true)
	}
	if !h.read_only {
		good = good && consumer_add(c, ACTION_RUN_JSON, "Run JSON…", true)
	}
	if !good {
		consumer_drop_items(c)
		return false
	}
	return true
}

// A title bar accessory on the right keeps the content view, and so canvas coordinates, unchanged.
@(private = "file")
consumer_attach :: proc(c: ^Consumer, window_object: ^NS.Object) -> bool {
	raw_holder := objc_allocate("NSView")
	raw_popup := objc_allocate("NSPopUpButton")
	raw_accessory := objc_allocate("NSTitlebarAccessoryViewController")
	if raw_holder == nil || raw_popup == nil || raw_accessory == nil {
		return false
	}
	c.holder = intrinsics.objc_send(^NS.Object, raw_holder, "initWithFrame:", NS.Rect{{0, 0}, {NS.Float(360), NS.Float(28)}})
	c.popup = intrinsics.objc_send(^NS.Object, raw_popup, "initWithFrame:pullsDown:", NS.Rect{{0, NS.Float(2)}, {NS.Float(110), NS.Float(24)}}, bool(true))
	c.accessory = intrinsics.objc_send(^NS.Object, raw_accessory, "init")
	empty := ns_string("")
	if empty != nil {
		c.label = intrinsics.objc_send(^NS.Object, objc_class_object("NSTextField"), "labelWithString:", empty)
		(^NS.Object)(empty)->release()
	}
	if c.label != nil {
		c.label->retain()
	}
	if c.holder == nil || c.popup == nil || c.accessory == nil || c.label == nil {
		return false
	}
	intrinsics.objc_send(nil, c.popup, "setMenu:", c.menu)
	intrinsics.objc_send(nil, c.label, "setFrame:", NS.Rect{{NS.Float(116), NS.Float(6)}, {NS.Float(240), NS.Float(16)}})
	intrinsics.objc_send(nil, c.label, "setLineBreakMode:", NS.UInteger(4)) // truncate the tail
	intrinsics.objc_send(nil, c.holder, "addSubview:", c.popup)
	intrinsics.objc_send(nil, c.holder, "addSubview:", c.label)
	intrinsics.objc_send(nil, c.accessory, "setView:", c.holder)
	intrinsics.objc_send(nil, c.accessory, "setLayoutAttribute:", NS.Integer(2)) // right
	intrinsics.objc_send(nil, window_object, "addTitlebarAccessoryViewController:", c.accessory)
	c.dirty = true
	return true
}

// ---- senders -----------------------------------------------------------------------------

// The production receiver of one native selection.
consumer_receive :: proc(c: ^Consumer, sender: ^NS.Object) -> Action_Result {
	h := c.h
	if h == nil || sender == nil {
		return .Stale
	}
	index := -1
	for it, i in c.items {
		if it.item == sender {
			index = i
			break
		}
	}
	if index < 0 {
		return .Stale // foreign, detached or rebuilt sender
	}
	it := c.items[index]
	if intrinsics.objc_send(NS.Integer, sender, "tag") != it.tag {
		return .Stale
	}
	if h.stopping || !host_accepting(h) {
		return .Not_Live
	}
	if h.busy {
		h.nested_dropped += 1
		return .Busy
	}
	if !host_single_authority(h) {
		return .Not_Live
	}
	if it.menu_id != h.menu.id || it.session_epoch != h.binding.session_epoch || it.catalog_epoch != h.binding.catalog_epoch {
		return .Stale
	}
	if !intrinsics.objc_send(bool, sender, "isEnabled") {
		return .Unknown
	}
	// The action may rebuild the items, so nothing borrowed from them is used afterwards.
	key := strings.clone(it.key, context.temp_allocator)
	menu_id := it.menu_id
	switch key {
	case ACTION_RELOAD:
		if host_reload_libraries(h) == .Skipped {
			return .Busy
		}
		return .Done
	case ACTION_RUN_JSON:
		return consumer_prompt_json(c, menu_id)
	}
	return host_action_invoke(h, menu_id, key)
}

@(private = "file")
consumer_prompt_json :: proc(c: ^Consumer, menu_id: u64) -> Action_Result {
	h := c.h
	if h.read_only {
		set_status(h, "read-only")
		return .Read_Only
	}
	if c.ask == nil {
		return .Unknown
	}
	text, ok := c.ask(c.ask_data, context.temp_allocator) // modal, outside the guard
	if !ok {
		return .Done
	}
	// The dialog ran a nested loop: admit again.
	if c.dead || h.stopping || !host_accepting(h) {
		return .Not_Live
	}
	if menu_id != h.menu.id {
		return .Stale
	}
	if host_execute_json(h, text) == .Refused {
		return .Busy
	}
	return .Done
}

@(private = "file")
native_ask_json :: proc(data: rawptr, allocator: mem.Allocator) -> (text: string, ok: bool) {
	NS.scoped_autoreleasepool()
	raw_alert := objc_allocate("NSAlert")
	raw_field := objc_allocate("NSTextField")
	if raw_alert == nil || raw_field == nil {
		return "", false
	}
	alert := intrinsics.objc_send(^NS.Object, raw_alert, "init")
	field := intrinsics.objc_send(^NS.Object, raw_field, "initWithFrame:", NS.Rect{{0, 0}, {NS.Float(420), NS.Float(24)}})
	if alert == nil || field == nil {
		return "", false
	}
	defer alert->release()
	defer field->release()
	message := ns_string("Run JSON")
	run := ns_string("Run")
	cancel := ns_string("Cancel")
	if message == nil || run == nil || cancel == nil {
		return "", false
	}
	defer (^NS.Object)(message)->release()
	defer (^NS.Object)(run)->release()
	defer (^NS.Object)(cancel)->release()
	intrinsics.objc_send(nil, alert, "setMessageText:", message)
	intrinsics.objc_send(nil, alert, "setAccessoryView:", field)
	_ = intrinsics.objc_send(^NS.Object, alert, "addButtonWithTitle:", run)
	_ = intrinsics.objc_send(^NS.Object, alert, "addButtonWithTitle:", cancel)
	if intrinsics.objc_send(NS.Integer, alert, "runModal") != 1000 { // NSAlertFirstButtonReturn
		return "", false
	}
	value := intrinsics.objc_send(^NS.Object, field, "stringValue")
	if value == nil {
		return "", false
	}
	bytes := intrinsics.objc_send(cstring, value, "UTF8String")
	if bytes == nil {
		return "", false
	}
	cloned, err := strings.clone(string(bytes), allocator)
	return cloned, err == nil
}

// ---- JSON commands -----------------------------------------------------------------------

// Executes one command on the window's own session, camera and catalog under the guard, brings
// the controller and lifecycle in line and then delivers exactly one Changed for a success.
host_execute_json :: proc(h: ^Host, text: string) -> Json_Run {
	if h.stopping || !host_accepting(h) {
		return .Refused
	}
	if h.read_only {
		set_status(h, "read-only")
		return .Refused
	}
	if !host_enter(h) {
		return .Refused
	}
	defer host_leave(h)
	if h.ctrl.exhausted || h.ctrl.overlay_rev > max(u64) - 2 {
		set_status(h, "overlay revision exhausted")
		return .Refused
	}
	before := probe_of(h)
	camera := before.cam
	out: bridge.Json_Result
	bridge.execute_json_borrowed(&h.sess, &camera, h.active_cat, text, &out, h.allocator)
	defer bridge.json_result_destroy(&out) // after the reply or diagnostic is consumed
	if out.status != .Ok {
		result := Json_Run.Native_Failure
		message := fmt.tprintf("command failed: %v", out.status)
		if out.status == .Command_Error {
			result = .Command_Error
			message = out.error.message
		}
		consumer_show(h, message)
		set_status(h, message)
		return result
	}
	synced := true
	if edit.snapshot(&h.sess).generation != before.gen {
		synced = input.controller_sync(&h.ctrl) == .Ok
		h.capture = false
		h.token = 0
		h.swallow = false
	}
	if camera != before.cam {
		if h.ctrl.drag.kind != .None || h.ctrl.draft.active {
			cancelled: input.Outcome
			st := input.handle_event(&h.ctrl, input.Key_Event{cmd = .Escape}, &cancelled, h.allocator)
			input.outcome_destroy(&cancelled)
			synced = synced && st == .Ok
		}
		h.capture = false
		h.token = 0
		h.swallow = false
		input.controller_set_camera(&h.ctrl, camera)
	}
	host_after(h, before)
	if !synced {
		fail(h, "internal: the controller did not follow a published command")
	}
	consumer_note(h, .Changed)
	consumer_show(h, string(out.bytes))
	return .Ok
}

// ---- receiver ----------------------------------------------------------------------------

// Stores the latest result text. AppKit is updated by consumer_refresh outside the guard.
consumer_show :: proc(h: ^Host, text: string) {
	c := h.consumer
	if c == nil {
		return
	}
	n := min(len(text), len(c.text))
	for n < len(text) && n > 0 && (text[n] & 0xC0) == 0x80 {
		n -= 1
	}
	copy(c.text[:n], text[:n])
	c.text_len = n
	c.dirty = true
}

consumer_note :: proc(h: ^Host, kind: Consumer_Event_Kind, count := 0, epoch: u64 = 0) {
	c := h.consumer
	if c == nil {
		return
	}
	if c.nevents < EVENT_LOG_SIZE {
		c.events[c.nevents] = Consumer_Event{kind = kind, count = count, epoch = epoch}
	}
	c.nevents += 1
	switch kind {
	case .Changed:
		c.changed += 1
		consumer_show(h, "changed")
	case .Libraries_Reloaded:
		c.reloaded += 1
		consumer_show(h, fmt.tprintf("libraries reloaded: %d shapes", count))
	case .Library_Error:
		c.errors += 1
		consumer_show(h, fmt.tprintf("libraries: %s", string(h.warning[:h.warning_len])))
	}
}

@(private = "file")
consumer_reloaded :: proc(data: rawptr, catalog_epoch: u64, shape_count: int) {
	c := (^Consumer)(data)
	if c.h != nil {
		consumer_note(c.h, .Libraries_Reloaded, shape_count, catalog_epoch)
	}
}

consumer_refresh :: proc(h: ^Host) {
	c := h.consumer
	if c == nil || !c.dirty || h.busy {
		return
	}
	c.dirty = false
	if c.label == nil {
		return
	}
	NS.scoped_autoreleasepool()
	s := ns_string(string(c.text[:c.text_len]))
	if s != nil {
		intrinsics.objc_send(nil, c.label, "setStringValue:", s)
		(^NS.Object)(s)->release()
	}
}
