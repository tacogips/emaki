#+build darwin
package main

// Public external consumer: uses only the exported finite-session API
// (Reading_Session_Result, Reading_Session_Status, run_reading_session)
// from outside the rich_editor package. Compiled and run by check.py.
// Every case here is rejected before any window opens (nil panel, scalar
// preflight on a ready panel), so no Metal device is needed; a rejection
// must fail closed (safe, not ok, zero actions/presentations) and leave
// a ready panel untouched and destroyable.

import "core:fmt"
import "core:os"
import "core:strings"
import re "../../../odin/rich_editor"
import typography "../../../odin/typography"

failures: int

check :: proc(cond: bool, label: string) {
	if cond {
		fmt.printfln("PASS %s", label)
	} else {
		fmt.printfln("FAIL %s", label)
		failures += 1
	}
}

noop_handler :: proc(user: rawptr, p: ^re.Panel, key: re.Reading_Key) -> re.Error {
	return .None
}

expect_reject :: proc(label: string, r: re.Reading_Session_Result, want: re.Reading_Session_Status) {
	fmt.printfln("case %s status=%v err=%v ok=%v safe=%v actions=%d presentations=%d", label, r.status, r.err, r.ok, r.safe, r.actions, r.presentations)
	check(r.status == want && !r.ok && r.safe && r.actions == 0 && r.presentations == 0, label)
}

make_panel :: proc(p: ^re.Panel, text: string) -> bool {
	font, status := typography.named_font("Helvetica")
	if status != typography.Status.Ok {
		fmt.eprintln("font unavailable")
		return false
	}
	style := re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	return re.init(p, text, nil, style) == .None
}

main :: proc() {
	keys := [1]re.Reading_Key{.Next}
	// Nil panel: rejected before any panel field is touched.
	r := re.run_reading_session(nil, "consumer", nil, noop_handler, keys[:], 1000)
	expect_reject("nil panel", r, .Invalid)
	check(r.err == .Invalid, "nil panel err preserved")

	panel: re.Panel
	if !make_panel(&panel, "第一章\n　これは最初の章です。") {
		fmt.eprintln("panel init failed")
		os.exit(1)
	}
	// Scalar preflight on a ready panel; none of these may open a window.
	expect_reject("nil handler", re.run_reading_session(&panel, "t", nil, nil, keys[:], 1000), .Invalid)
	expect_reject("zero timeout", re.run_reading_session(&panel, "t", nil, noop_handler, keys[:], 0), .Invalid)
	expect_reject("timeout too large", re.run_reading_session(&panel, "t", nil, noop_handler, keys[:], 60001), .Invalid)

	many: [257]re.Reading_Key
	for i in 0 ..< 257 {
		many[i] = .Next
	}
	r = re.run_reading_session(&panel, "t", nil, noop_handler, many[:], 1000)
	expect_reject("too many keys", r, .Overflow)
	check(r.err == .Overflow, "too many keys err preserved")

	bad := [1]re.Reading_Key{re.Reading_Key(int(re.Reading_Key.Cancel) + 1)}
	expect_reject("out-of-range key", re.run_reading_session(&panel, "t", nil, noop_handler, bad[:], 1000), .Invalid)

	title_buf: [4097]u8
	for i in 0 ..< 4097 {
		title_buf[i] = 'x'
	}
	expect_reject("title too long", re.run_reading_session(&panel, string(title_buf[:]), nil, noop_handler, keys[:], 1000), .Invalid)

	// Rejections opened no window and left the panel intact.
	check(strings.contains(re.state(&panel).content.text, "第一章"), "panel content untouched by rejections")
	check(re.destroy(&panel) == .None, "destroy after rejections")
	check(re.destroy(&panel) == .None, "destroy repeatable")

	if failures > 0 {
		fmt.printfln("consumer: %d failures", failures)
		os.exit(1)
	}
	fmt.println("consumer: all rejections passed")
}
