#+build darwin
#+test
package main

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import "core:fmt"
import "core:os"
import editor "../../odin/rich_editor"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"

Driver :: struct {
	ctx: runtime.Context,
	ticks: int,
	sent: bool,
	accepted: bool,
}

native_string :: proc(s: string) -> ^NS.String {
	obj := NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
	(^NS.Object)(obj)->autorelease()
	return obj
}

send_command :: proc(view: ^NS.Object, key: string) -> bool {
	s := native_string(key)
	flags := transmute(AK.EventModifierFlags)NS.UInteger(1 << 20)
	ev := AK.Event.keyEventWithType(.KeyDown, {}, flags, 0, 0, nil, s, s, false, 0)
	return intrinsics.objc_send(bool, view, "performKeyEquivalent:", ev)
}

drive :: proc(timer: ^window.Service_Timer, user: rawptr) {
	d := (^Driver)(user)
	context = d.ctx
	d.ticks += 1
	if d.ticks > 40 {
		fmt.eprintln("The editor did not receive keyboard focus within 10 seconds")
		os.exit(1)
	}
	w := AK.Application.sharedApplication()->keyWindow()
	if w == nil || w->title()->odinString() != TITLE {return}
	if d.sent {
		window.timer_invalidate(timer)
		w->performClose(nil)
		return
	}
	view := (^NS.Object)(w->firstResponder())
	if view == nil || view != (^NS.Object)(w->contentView()) {return}
	d.sent = true
	client := (^AK.TextInputClient)(view)
	client->insertText(NS.id(native_string("Emaki 日本語🍵")), {NS.UInteger(ime.NOT_FOUND), 0})
	d.accepted = send_command(view,"a") && send_command(view,"b") && send_command(view,"\r")
}

when #config(EMAKI_SAVE_TEST, "") != "" {
	@(test)
	native_save :: proc(t: ^testing.T) {
		exercise_native(t, #config(EMAKI_SAVE_TEST, ""))
	}
}

exercise_native :: proc(t: ^testing.T, dir: string) {
	NS.scoped_autoreleasepool()
	driver := Driver{ctx=context}
	timer: window.Service_Timer
	if !testing.expect_value(t, window.timer_start(&timer, 0.25, drive, &driver), window.Timer_Error.None) {return}
	// Invalidates and releases; `driver` outlives it.
	defer testing.expect_value(t, window.timer_release(&timer), window.Timer_Error.None)
	if !testing.expect(t, run([]string{dir}) && driver.sent && driver.accepted) {return}
	entries, err := os.read_directory_by_path(dir, -1, context.allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.file_info_slice_delete(entries, context.allocator)
	if !testing.expect_value(t, len(entries), 1) {return}
	reopened: App
	if !testing.expect(t, start(&reopened)) {return}
	defer testing.expect_value(t, editor.destroy(&reopened.panel), editor.Error.None)
	if !testing.expect(t, load(&reopened.panel, fmt.tprintf("%s/%s",dir,entries[0].name))) {return}
	doc := editor.state(&reopened.panel).content
	testing.expect_value(t, doc.text, "Emaki 日本語🍵")
	testing.expect(t, len(doc.spans) == 1 && doc.spans[0].bold.value)
}
