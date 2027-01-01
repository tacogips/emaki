package key_rules

import "base:intrinsics"
import "core:unicode"
import "core:unicode/utf8"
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

// Translate an unmodified or shifted modal command using the ASCII input layout.
// One ASCII character is the command already, whatever key it was sent with.
// lifetime: the caller owns event, plain and buf. The result borrows plain or buf.
command_text :: proc(event: rawptr, plain: string, buf: ^[4]u8) -> string {
	if event == nil || len(plain) == 1 {return plain}
	flags := intrinsics.objc_send(AK.EventModifierFlags, (^NS.Object)(event), "modifierFlags")
	if flags & {.Option, .Control, .Command} != {} {return plain}
	key, ok := ime.ascii_key(event)
	if !ok {return plain}
	typed, width := utf8.decode_rune_in_string(plain)
	if width == len(plain) && unicode.to_lower(typed) == unicode.to_lower(key) {return plain}
	bytes, size := utf8.encode_rune(key)
	buf^ = bytes
	return string(buf[:size])
}
