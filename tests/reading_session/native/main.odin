#+build darwin
package main

// Real Darwin window driver for finite reading sessions. Each scenario
// opens an actual activating window through run_reading_session, replaces
// Japanese text through the production Reading_Handler path, and checks
// the settled evidence recorded at every dispatch (clean panel with
// acked == generation) plus the exact public result before return.
// A runloop timer (never a handler) resizes or closes the window for the
// resize and early-close scenarios. Exit status is nonzero on any failure;
// check.py additionally bounds the whole process with a watchdog timeout.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import re "../../../odin/rich_editor"
import typography "../../../odin/typography"

MAX_SEEN :: 300
PIN_CONTROL :: #config(EMAKI_READER_PIN_CONTROL, false)

Driver :: struct {
	keys_seen:    [MAX_SEEN]re.Reading_Key,
	n_keys:       int,
	edge_clean:   [MAX_SEEN]bool, // dirty==false && acked==generation at dispatch
	edge_gen:     [MAX_SEEN]u64,
	edge_marker:  [MAX_SEEN]int,
	edge_gen_after: [MAX_SEEN]u64,
	fail_handler: bool,
	next_text:    string,
	confirm_text: string,
	timer_mode:   int, // 0 none, 1 resize after first key, 2 close after first dispatch
	timer_fired:  bool,
	timer:        ^NS.Timer,
	timer_block:  ^NS.Block,
}

driver: Driver
failures: int

check :: proc(cond: bool, label: string) {
	if cond {
		fmt.printfln("PASS %s", label)
	} else {
		fmt.printfln("FAIL %s", label)
		failures += 1
	}
}

text_marker :: proc(text: string) -> int {
	if strings.contains(text, "第二章・拡大") {
		return 4
	}
	if strings.contains(text, "第一章") {
		return 1
	}
	if strings.contains(text, "第二章") {
		return 2
	}
	if strings.contains(text, "第三章") {
		return 3
	}
	return 0
}

handler :: proc(user: rawptr, p: ^re.Panel, key: re.Reading_Key) -> re.Error {
	d := (^Driver)(user)
	st := re.state(p)
	i := d.n_keys
	if i < MAX_SEEN {
		d.keys_seen[i] = key
		d.edge_clean[i] = !st.dirty && st.current && st.generation == p.generation && p.acked == st.generation
		d.edge_gen[i] = st.generation
		d.edge_marker[i] = text_marker(st.content.text)
	}
	defer {
		if i < MAX_SEEN { d.edge_gen_after[i] = re.state(p).generation }
	}
	d.n_keys += 1
	fmt.printfln("  handler key=%v gen=%d dirty=%v current=%v", key, st.generation, st.dirty, st.current)
	if d.fail_handler {
		return .Invalid
	}
	#partial switch key {
	case .Next:
		if d.next_text != "" {
			return re.replace_reading(p, d.next_text, nil)
		}
	case .Confirm:
		if d.confirm_text != "" {
			return re.replace_reading(p, d.confirm_text, nil)
		}
	case:
		// Page_Down and everything else: deliberate no-op (no dirtying).
	}
	return .None
}

app_window :: proc() -> ^NS.Object {
	cls := intrinsics.objc_find_class("NSApplication")
	app := intrinsics.objc_send(^NS.Object, (^NS.Object)(rawptr(cls)), "sharedApplication")
	if app == nil {
		return nil
	}
	// NSApplication.windows includes auxiliary and previous windows in
	// unspecified order. Only operate on this session's visible key window.
	w := intrinsics.objc_send(^NS.Object, app, "keyWindow")
	if w == nil || !intrinsics.objc_send(bool, w, "isVisible") {
		return nil
	}
	title := intrinsics.objc_send(^NS.String, w, "title")
	expected := "拡大" if driver.timer_mode == 1 else "早期終了"
	if title == nil || title->odinString() != expected {
		return nil
	}
	return w
}

timer_tick :: proc "c" (user_data: rawptr, timer: ^NS.Timer) {
	context = runtime.default_context()
	d := &driver
	if d.timer_fired {
		return
	}
	switch d.timer_mode {
	case 1:
		if d.n_keys < 1 {
			return
		}
		w := app_window()
		if w == nil {
			return
		}
		frame := intrinsics.objc_send(NS.Rect, w, "frame")
		frame.size.width += 120
		frame.size.height += 80
		disp := true
		intrinsics.objc_send(nil, w, "setFrame:display:", frame, disp)
		fmt.printfln("  timer resized window to %.0fx%.0f", frame.size.width, frame.size.height)
		d.timer_fired = true
	case 2:
		// Wait for a credited no-op rather than a wall-clock interval.
		if d.n_keys == 0 {
			return
		}
		w := app_window()
		if w == nil {
			return
		}
		fmt.printfln("  timer closing window early")
		intrinsics.objc_send(nil, w, "close")
		d.timer_fired = true
	}
}

timer_arm :: proc(mode: int) {
	driver.timer_mode = mode
	driver.timer_fired = false
	if mode == 0 {
		return
	}
	blk := NS.Block_createLocalWithParam(&driver, timer_tick)
	if blk == nil {
		fmt.eprintln("timer block allocation failed")
		failures += 1
		return
	}
	t := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(0.005, true, auto_cast blk)
	if t == nil {
		fmt.eprintln("timer allocation failed")
		failures += 1
		return
	}
	t->retain()
	driver.timer = t
	driver.timer_block = blk
}

timer_stop :: proc() {
	if driver.timer != nil {
		driver.timer->invalidate()
		driver.timer->release()
		driver.timer = nil
	}
	if driver.timer_block != nil {
		driver.timer_block->release()
		driver.timer_block = nil
	}
	driver.timer_mode = 0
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

reset_driver :: proc(fail_handler := false, next_text := "", confirm_text := "") {
	driver = {}
	driver.fail_handler = fail_handler
	driver.next_text = next_text
	driver.confirm_text = confirm_text
}

check_clean_panel :: proc(p: ^re.Panel, r: re.Reading_Session_Result, label: string) {
	st := re.state(p)
	check(!st.dirty && st.current, fmt.tprintf("%s final panel clean and current", label))
	check(st.generation == r.last_generation, fmt.tprintf("%s final generation == last_generation", label))
}

expect_keys :: proc(want: []re.Reading_Key, label: string) {
	ok := driver.n_keys == len(want)
	if ok {
		for k, i in want {
			if driver.keys_seen[i] != k {
				ok = false
			}
		}
	}
	check(ok, label)
	for i in 0 ..< min(driver.n_keys, MAX_SEEN) {
		check(driver.edge_clean[i], fmt.tprintf("%s dispatch %d settled-clean", label, i))
	}
}

main :: proc() {
	panel: re.Panel
	if !make_panel(&panel, "第一章\n　これは最初の章です。") {
		fmt.eprintln("panel init failed")
		os.exit(1)
	}

	// 1: main Japanese progression with a no-op in the middle.
	fmt.println("scenario main")
	reset_driver(next_text = "第二章\n　これは二番目の章です。", confirm_text = "第三章\n　これは三番目の章です。")
	keys := [3]re.Reading_Key{.Next, .Page_Down, .Confirm}
	r := re.run_reading_session(&panel, "第一章", &driver, handler, keys[:], 30000)
	fmt.printfln("  result status=%v ok=%v safe=%v actions=%d presentations=%d last_seq=%d last_gen=%d", r.status, r.ok, r.safe, r.actions, r.presentations, r.last_sequence, r.last_generation)
	when PIN_CONTROL {
		// Only the private test copy holds a real painter ledger slot
		// during teardown. Do not reuse or free the quarantined storage.
		check(r.status == .Unsafe && !r.ok && !r.safe && r.err == .GPU, "unsafe painter refusal")
		check(r.actions == 3 && r.presentations == 4, "completed main before quarantine")
		check(re.destroy(&panel) == .Busy, "quarantined destroy refused")
		retry := re.run_reading_session(&panel, "再試行", &driver, handler, {}, 30000)
		check(retry.status == .Busy && !retry.ok && retry.err == .Busy, "quarantined retry refused")
		check(re.destroy(&panel) == .Busy, "quarantine remains pinned")
		if failures != 0 {os.exit(1)}
		fmt.println("native driver: quarantine verified")
		os.exit(0)
	}
	check(r.status == .Success && r.ok && r.safe, "main success")
	check(r.actions == 3 && r.presentations == 4, "main counts N and N+1")
	check(r.last_sequence >= 4, "main last sequence covers presentations")
	check(r.last_generation == panel.acked && panel.acked == panel.generation && !panel.dirty, "main final generation acknowledged")
	expect_keys(keys[:], "main exact key order")
	check(strings.contains(re.state(&panel).content.text, "第三章"), "main final Japanese text")
	check(driver.edge_marker[0] == 1 && driver.edge_marker[1] == 2 && driver.edge_marker[2] == 2, "main intermediate Japanese progression")
	check(driver.edge_gen[0] < driver.edge_gen[1], "main generation advanced on Next")
	check(driver.edge_gen_after[1] == driver.edge_gen[1], "main no-op Page_Down handler leaves generation unchanged")
	check(driver.edge_gen_after[0] > driver.edge_gen[0], "main Next handler advances generation")
	check(driver.edge_marker[1] == driver.edge_marker[2], "main no-op Page_Down leaves text unchanged")
	check(r.last_generation > driver.edge_gen[2], "main final generation is Confirm replacement")
	check_clean_panel(&panel, r, "main")

	// 2: second window in the same process, empty plan on the same panel.
	fmt.println("scenario empty-second-window")
	reset_driver()
	r = re.run_reading_session(&panel, "空", &driver, handler, {}, 30000)
	fmt.printfln("  result status=%v ok=%v safe=%v actions=%d presentations=%d", r.status, r.ok, r.safe, r.actions, r.presentations)
	check(r.status == .Success && r.ok && r.safe && r.actions == 0 && r.presentations == 1, "empty plan opens paints closes")
	check(driver.n_keys == 0, "empty plan dispatches no keys")
	check(r.last_sequence >= 1, "empty plan last sequence covers its presentation")
	check_clean_panel(&panel, r, "empty-second-window")

	// 3: external resize (runloop timer) between presentations.
	fmt.println("scenario resize")
	reset_driver(next_text = "第二章・拡大\n　窓を広げました。")
	keys2 := [2]re.Reading_Key{.Next, .Page_Down}
	timer_arm(1)
	r = re.run_reading_session(&panel, "拡大", &driver, handler, keys2[:], 30000)
	timer_stop()
	fmt.printfln("  result status=%v ok=%v safe=%v actions=%d presentations=%d timer_fired=%v", r.status, r.ok, r.safe, r.actions, r.presentations, driver.timer_fired)
	check(driver.timer_fired, "resize timer fired")
	check(r.status == .Success && r.ok && r.safe && r.actions == 2 && r.presentations == 3, "resize completes with fresh presentation")
	expect_keys(keys2[:], "resize exact key order")
	check(r.last_sequence >= 3, "resize last sequence covers presentations")
	check(text_marker(re.state(&panel).content.text) == 4, "resize final Japanese text")
	check(driver.edge_marker[1] == 4, "resize dispatch sees expanded text")
	check_clean_panel(&panel, r, "resize")

	// 4: handler rejection.
	fmt.println("scenario handler-error")
	reset_driver(fail_handler = true)
	keys3 := [1]re.Reading_Key{.Next}
	r = re.run_reading_session(&panel, "失敗", &driver, handler, keys3[:], 30000)
	fmt.printfln("  result status=%v ok=%v safe=%v actions=%d presentations=%d err=%v", r.status, r.ok, r.safe, r.actions, r.presentations, r.err)
	check(r.status == .Handler && !r.ok && r.safe && r.actions == 0 && r.presentations == 1, "handler error fails closed safe")
	check(r.err == .Invalid, "handler error preserved")

	// 5: deadline before the first presentation can settle.
	fmt.println("scenario timeout")
	before_marker := text_marker(re.state(&panel).content.text)
	reset_driver(next_text = "第二章")
	r = re.run_reading_session(&panel, "時間切れ", &driver, handler, keys3[:], 1)
	fmt.printfln("  result status=%v ok=%v safe=%v actions=%d presentations=%d", r.status, r.ok, r.safe, r.actions, r.presentations)
	check(r.status == .Timeout && !r.ok && r.safe, "1ms budget times out safe")
	check(r.actions == 0 && r.presentations == 0 && r.last_sequence == 0, "timeout credits nothing")
	check(driver.n_keys == 0, "timeout dispatches no key")
	check(text_marker(re.state(&panel).content.text) == before_marker, "timeout leaves panel text untouched")

	// 6: early native close while many no-op presentations remain.
	fmt.println("scenario early-close")
	reset_driver()
	many: [256]re.Reading_Key
	for i in 0 ..< 256 {
		many[i] = .Page_Down
	}
	timer_arm(2)
	r = re.run_reading_session(&panel, "早期終了", &driver, handler, many[:], 30000)
	timer_stop()
	fmt.printfln("  result status=%v ok=%v safe=%v actions=%d presentations=%d timer_fired=%v", r.status, r.ok, r.safe, r.actions, r.presentations, driver.timer_fired)
	check(driver.timer_fired, "close timer fired")
	check(r.status == .Interrupted && !r.ok && r.safe, "early native close interrupts safe")
	check(r.presentations > 0 && r.presentations < 257, "early close stopped before final presentation")
	check(int(r.actions) == driver.n_keys && driver.n_keys > 0, "early close counts dispatched keys")
	if driver.n_keys > 0 && driver.n_keys <= len(many) {
		expect_keys(many[:driver.n_keys], "early close delivered prefix")
		for i in 0 ..< driver.n_keys {
			check(driver.edge_gen_after[i] == driver.edge_gen[i], "no-op handler preserves generation")
			check(driver.edge_gen[i] == driver.edge_gen[0], "early close generation stable")
		}
	} else {
		check(false, "early close bounded prefix")
	}

	// 7: safe destruction after every window has closed.
	check(re.destroy(&panel) == .None, "destroy after sessions")
	check(re.destroy(&panel) == .None, "destroy repeatable")

	if failures > 0 {
		fmt.printfln("native driver: %d failures", failures)
		os.exit(1)
	}
	fmt.println("native driver: all scenarios passed")
}
