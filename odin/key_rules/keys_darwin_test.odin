#+test
#+build darwin
package key_rules

import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"

@(test)
quit_key_table :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cases := [?]struct {mods: u64, repeated, up, close: bool}{
		{0, false, false, false},
		{1 << 20, false, false, true},
		{1 << 20 | 1 << 16, false, false, true},
		{1 << 20 | 1 << 17, false, false, false},
		{1 << 20, true, false, false},
		{1 << 20, false, true, false},
	}
	testing.expect(t, !quit_key(nil))
	for row in cases {
		kind := AK.EventType.KeyUp if row.up else .KeyDown
		event := AK.Event.keyEventWithType(kind, {}, transmute(AK.EventModifierFlags)row.mods, 0, 0, nil, NS.AT("q"), NS.AT("q"), row.repeated, 12)
		if testing.expect(t, event != nil) {testing.expect_value(t, quit_key(event), row.close)}
	}
}

// A sender may pair a character with a key that gives another one here: screen sharing, an input
// tool, or a program written for another keyboard. Shift-41 is ':' on one keyboard and '+' on another.
@(test)
sent_ascii_is_the_command :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	buf: [4]u8
	for plain in ([]string{":", "+", "j", "G", "$", "é", "か"}) {
		s := NS.String.alloc()->initWithOdinString(plain)
		defer s->release()
		event := AK.Event.keyEventWithType(.KeyDown, {}, {.Shift}, 0, 0, nil, s, s, false, 2)
		if !testing.expect(t, event != nil) {continue}
		got := command_text(event, plain, &buf)
		testing.expectf(t, (got == plain) == (plain[0] < 0x80), "%q became %q", plain, got)
	}
}
