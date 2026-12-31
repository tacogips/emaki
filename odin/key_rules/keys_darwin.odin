package key_rules

import "base:intrinsics"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import "../../vendor/gekko/ime"

// The caller owns the borrowed event for the duration of the call.
command_character :: proc(event: rawptr) -> (key: rune, ok: bool) {
	return ime.command_key(event)
}

quit_key :: proc(event: rawptr) -> bool {
	key, ok := command_character(event)
	if !ok || key != 'q' do return false
	o := (^NS.Object)(event)
	mods := intrinsics.objc_send(AK.EventModifierFlags, o, "modifierFlags") & {.CapsLock, .Shift, .Control, .Option, .Command, .NumericPad, .Help, .Function}
	return mods - {.CapsLock} == {.Command} &&
	       intrinsics.objc_send(NS.UInteger, o, "type") == NS.UInteger(AK.EventType.KeyDown) &&
	       !intrinsics.objc_send(bool, o, "isARepeat")
}
