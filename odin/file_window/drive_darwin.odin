#+build darwin
package file_window

// The event pump, in-process input and observation. Input goes through the same menu
// items, text client methods and delegate messages that AppKit uses. Observation reads
// the native objects, not the session.

import "base:intrinsics"
import "core:strings"
import "core:time"
import rh "../recovery_host"
import NS "core:sys/darwin/Foundation"

// Ordinals of the File items. Quit is in the application menu.
Command :: enum u8 {
	New,
	Open,
	Save,
	Save_As,
	Close,
	Quit,
}

// window_pump delivers at most one pending event. It waits briefly only when asked to.
window_pump :: proc(w: ^File_Window, wait: bool) {
	if w.app == nil {
		return
	}
	NS.scoped_autoreleasepool()
	app := Id(w.app)
	date: Id
	if wait {
		date = intrinsics.objc_send(Id, class_id("NSDate"), "dateWithTimeIntervalSinceNow:", f64(0.20 if rh.guard_on(&w.recovery.guard) else 0.25))
	} else {
		date = intrinsics.objc_send(Id, class_id("NSDate"), "distantPast")
	}
	mode := ns_string("kCFRunLoopDefaultMode")
	defer release_obj(mode)
	event := intrinsics.objc_send(Id, app, "nextEventMatchingMask:untilDate:inMode:dequeue:", ~NS.UInteger(0), date, mode, bool(true))
	if event != nil {
		intrinsics.objc_send(nil, app, "sendEvent:", event)
	}
	intrinsics.objc_send(nil, app, "updateWindows")
	if rh.guard_on(&w.recovery.guard) {file_recovery_step(w, time.tick_now()._nsec)}
}

// window_run pumps events until an approved close. The caller then destroys the window.
window_run :: proc(w: ^File_Window) {
	for w.phase == .Live && !w.stop {
		window_pump(w, true)
		free_all(context.temp_allocator)
	}
	rh.end(&w.recovery.guard)
}

@(private)
menu_item :: proc(w: ^File_Window, command: Command) -> Id {
	menu := Id(w.app_menu if command == .Quit else w.file_menu)
	if menu == nil {
		return nil
	}
	index := NS.Integer(0 if command == .Quit else int(command))
	return intrinsics.objc_send(Id, menu, "itemAtIndex:", index)
}

// window_invoke sends a menu item's own action to its own target.
window_invoke :: proc(w: ^File_Window, command: Command) -> bool {
	NS.scoped_autoreleasepool()
	item := menu_item(w, command)
	if item == nil {
		return false
	}
	action := intrinsics.objc_send(NS.SEL, item, "action")
	target := intrinsics.objc_send(Id, item, "target")
	return intrinsics.objc_send(bool, Id(w.app), "sendAction:to:from:", action, target, item)
}

// The key equivalent of a menu item, borrowed from the temporary allocator.
window_key_equivalent :: proc(w: ^File_Window, command: Command) -> string {
	NS.scoped_autoreleasepool()
	item := menu_item(w, command)
	if item == nil {
		return ""
	}
	key, _ := ns_bytes(intrinsics.objc_send(Id, item, "keyEquivalent"))
	return strings.clone(key, context.temp_allocator)
}

@(private)
NOT_FOUND :: max(int)

// window_insert is committed text input at the current selection.
window_insert :: proc(w: ^File_Window, text: string) {
	if w.view == nil {
		return
	}
	NS.scoped_autoreleasepool()
	str := ns_string(text)
	defer release_obj(str)
	intrinsics.objc_send(nil, Id(w.view), "insertText:replacementRange:", str, NS._NSRange{NS.UInteger(NOT_FOUND), 0})
}

// window_insert_unpaired is committed input of one half of a surrogate pair, which has no
// UTF-8 form.
window_insert_unpaired :: proc(w: ^File_Window) {
	if w.view == nil {
		return
	}
	NS.scoped_autoreleasepool()
	unit := u16(0xD800)
	str := intrinsics.objc_send(Id, class_id("NSString"), "stringWithCharacters:length:", &unit, NS.UInteger(1))
	intrinsics.objc_send(nil, Id(w.view), "insertText:replacementRange:", str, NS._NSRange{NS.UInteger(NOT_FOUND), 0})
}

// window_mark is provisional input method text.
window_mark :: proc(w: ^File_Window, text: string) {
	if w.view == nil {
		return
	}
	NS.scoped_autoreleasepool()
	str := ns_string(text)
	defer release_obj(str)
	units := intrinsics.objc_send(NS.UInteger, str, "length")
	intrinsics.objc_send(nil, Id(w.view), "setMarkedText:selectedRange:replacementRange:", str, NS._NSRange{units, 0}, NS._NSRange{NS.UInteger(NOT_FOUND), 0})
}

window_unmark :: proc(w: ^File_Window) {
	if w.view != nil {
		NS.scoped_autoreleasepool()
		intrinsics.objc_send(nil, Id(w.view), "unmarkText")
	}
}

window_select_all :: proc(w: ^File_Window) {
	if w.view != nil {
		NS.scoped_autoreleasepool()
		intrinsics.objc_send(nil, Id(w.view), "selectAll:", Id(nil))
	}
}

// window_select puts the control's selection at UTF-16 positions.
window_select :: proc(w: ^File_Window, location, length: int) {
	if w.view != nil {
		NS.scoped_autoreleasepool()
		intrinsics.objc_send(nil, Id(w.view), "setSelectedRange:", NS._NSRange{NS.UInteger(location), NS.UInteger(length)})
	}
}

// The control's selection in UTF-16 positions.
window_selection :: proc(w: ^File_Window) -> (location, length: int) {
	if w.view == nil {
		return 0, 0
	}
	NS.scoped_autoreleasepool()
	selected := intrinsics.objc_send(NS._NSRange, Id(w.view), "selectedRange")
	return int(selected.location), int(selected.length)
}

// Make the next sync treat the edited range as unknown, so that it converts the whole control.
window_forget_edit_range :: proc(w: ^File_Window) {
	w.edit = {}
}

// window_open_dropped sends the application delegate the message for a dropped file.
window_open_dropped :: proc(w: ^File_Window, path: string) -> bool {
	if w.app == nil {
		return false
	}
	NS.scoped_autoreleasepool()
	str := ns_string(path)
	defer release_obj(str)
	delegate := intrinsics.objc_send(Id, Id(w.app), "delegate")
	if delegate == nil {
		return false
	}
	return intrinsics.objc_send(bool, delegate, "application:openFile:", Id(w.app), str)
}

// ---------------------------------------------------------------------------
// Observation

@(private)
clone_native :: proc(str: Id, allocator := context.allocator) -> string {
	text, _ := ns_bytes(str)
	out, _ := strings.clone(text, allocator)
	return out
}

window_title :: proc(w: ^File_Window, allocator := context.temp_allocator) -> string {
	if w.window == nil {
		return ""
	}
	NS.scoped_autoreleasepool()
	return clone_native(intrinsics.objc_send(Id, Id(w.window), "title"), allocator)
}

window_text :: proc(w: ^File_Window, allocator := context.temp_allocator) -> string {
	if w.view == nil {
		return ""
	}
	NS.scoped_autoreleasepool()
	return clone_native(intrinsics.objc_send(Id, Id(w.view), "string"), allocator)
}

window_status :: proc(w: ^File_Window, allocator := context.temp_allocator) -> string {
	if w.label == nil {
		return ""
	}
	NS.scoped_autoreleasepool()
	return clone_native(intrinsics.objc_send(Id, Id(w.label), "stringValue"), allocator)
}

window_has_marked :: proc(w: ^File_Window) -> bool {
	return has_marked(w)
}

// A real window whose content holds the text view, with this package's delegate.
window_attached :: proc(w: ^File_Window) -> bool {
	if w.window == nil || w.view == nil {
		return false
	}
	NS.scoped_autoreleasepool()
	host := intrinsics.objc_send(rawptr, Id(w.view), "window")
	text_delegate := intrinsics.objc_send(rawptr, Id(w.view), "delegate")
	window_delegate := intrinsics.objc_send(rawptr, Id(w.window), "delegate")
	return host == w.window && text_delegate == w.delegate && window_delegate == w.delegate
}

// Ordered out, not key, application inactive and activation prohibited.
window_unseen :: proc(w: ^File_Window) -> bool {
	if w.app == nil {
		return false
	}
	NS.scoped_autoreleasepool()
	app := Id(w.app)
	if intrinsics.objc_send(bool, app, "isActive") ||
	   intrinsics.objc_send(NS.Integer, app, "activationPolicy") != NS.Integer(POLICY_PROHIBITED) {
		return false
	}
	if w.window == nil {
		return true
	}
	window := Id(w.window)
	return !intrinsics.objc_send(bool, window, "isVisible") && !intrinsics.objc_send(bool, window, "isKeyWindow")
}

// After destroy and before the next open, reports whether the delegate object has been
// deallocated. A window that still owns its delegate reports false.
window_delegate_released :: proc(w: ^File_Window) -> bool {
	if w.delegate != nil {
		return false
	}
	NS.scoped_autoreleasepool()
	alive := objc_loadWeakRetained(&g_weak_delegate)
	release_obj(Id(alive))
	return alive == nil
}

// True once no native handle is owned by the window.
window_handles_clear :: proc(w: ^File_Window) -> bool {
	return w.window == nil && w.view == nil && w.scroll == nil && w.label == nil && w.delegate == nil && w.menu == nil
}
