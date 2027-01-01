package hand5_events

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import chosen "../../../vendor/gekko/tests/command_keys/events"

Answers :: chosen.Answers
dispose :: chosen.dispose

// lifetime: the test owns the answers and strings until it disposes the event.
event :: proc(answers: ^Answers, code: u16, plain: ^NS.String, flags: u64 = 0) -> ^NS.Object {
	// The Command layer intentionally disagrees with physical J.
	answers^ = {type = chosen.DOWN, code = code, plain = plain, flags = flags, command = NS.AT("k")}
	object := chosen.event(answers)
	@(static) installed: bool
	if !installed {
		cls := ObjC.object_getClass(ObjC.id(object))
		assert(bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("characters"), auto_cast proc "c" (self: ^NS.Object, _: NS.SEL) -> ^NS.String {
			// plain key: use the fixture’s chosen kana for both native text selectors.
			return intrinsics.objc_send(^NS.String, self, "charactersIgnoringModifiers")
		}, "@@:")))
		assert(bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("timestamp"), auto_cast proc "c" (_: rawptr, _: NS.SEL) -> f64 {
			return 1
		}, "d@:")))
		installed = true
	}
	return object
}
