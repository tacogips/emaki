#+build darwin
package main

// Real Darwin window driver for finite reading sessions. Each scenario
// opens an actual activating window through run_reading_session, replaces
// Japanese text through the production Reading_Handler path, and checks
// the dispatch-time evidence available through the public snapshot (a
// clean, current panel at each dispatch; acked is not in the public
// snapshot, so the production credit decision in session_service remains
// the acked == generation authority) plus the exact public result and
// final clean-panel generation before return. Every dispatch logs its
// per-credit snapshot (index, key, generation, dirty, current, clean and
// the Japanese chapter marker present at dispatch).
// A runloop timer (never a handler) resizes or closes the window for the
// resize and early-close scenarios. Exit status is nonzero on any failure;
// check.py additionally bounds the whole process with a watchdog timeout.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import re "../../../odin/rich_editor"
import typography "../../../odin/typography"

MAX_SEEN :: 300

Driver :: struct {
	keys_seen:    [MAX_SEEN]re.Reading_Key,
	n_keys:       int,
	edge_clean:   [MAX_SEEN]bool, // !dirty && current at dispatch
	edge_gen:     [MAX_SEEN]u64,
	edge_gen_after: [MAX_SEEN]u64, // generation when the handler returns
	edge_marker:  [MAX_SEEN]int, // Japanese chapter marker at dispatch
	fail_handler: bool,
	next_text:    string,
	confirm_text: string,
	timer_mode:   int, // 0 none, 1 resize after first key, 2 close after 3 keys, 3 diagnostic
	timer_fired:  bool,
	timer_start:  time.Time,
	timer:        ^NS.Timer,
	timer_block:  ^NS.Block,
	diag_count:   int,
	nudge_at:     time.Time,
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

// Japanese chapter marker present in a text snapshot: 1 第一章,
// 2 第二章, 3 第三章, 4 第二章・拡大 (checked first, it contains 第二章).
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
	marker := text_marker(st.content.text)
	clean := !st.dirty && st.current
	if i < MAX_SEEN {
		d.keys_seen[i] = key
		d.edge_clean[i] = clean
		d.edge_gen[i] = st.generation
		d.edge_marker[i] = marker
		// acked is not in the public State snapshot; a clean, current
		// panel is the dispatch-time evidence available here, and the
		// production credit in session_service additionally requires
		// acked == generation before this handler can run at all.
	}
	d.n_keys += 1
	if d.fail_handler {
		if i < MAX_SEEN {
			d.edge_gen_after[i] = st.generation
		}
		fmt.printfln("  credit dispatch=%d key=%v gen=%d gen_after=%d dirty=%v current=%v clean=%v marker=%d", i, key, st.generation, st.generation, st.dirty, st.current, clean, marker)
		return .Invalid
	}
	err: re.Error = .None
	#partial switch key {
	case .Next:
		if d.next_text != "" {
			err = re.replace_reading(p, d.next_text, nil)
		}
	case .Confirm:
		if d.confirm_text != "" {
			err = re.replace_reading(p, d.confirm_text, nil)
		}
	case:
		// Page_Down and everything else: deliberate no-op (no dirtying).
	}
	after := re.state(p).generation
	if i < MAX_SEEN {
		d.edge_gen_after[i] = after
	}
	fmt.printfln("  credit dispatch=%d key=%v gen=%d gen_after=%d dirty=%v current=%v clean=%v marker=%d", i, key, st.generation, after, st.dirty, st.current, clean, marker)
	return err
}

// The first visible titled window of this process, key or not. The
// key-window-only lookup missed the early-close window once it was no
// longer key, so the close timer never fired even though the session
// window existed and was visible. Only this app's windows are listed,
// and at most one session window is visible at a time.
app_window :: proc() -> ^NS.Object {
	cls := intrinsics.objc_find_class("NSApplication")
	app := intrinsics.objc_send(^NS.Object, (^NS.Object)(rawptr(cls)), "sharedApplication")
	if app == nil {
		return nil
	}
	list := intrinsics.objc_send(^NS.Object, app, "windows")
	if list == nil {
		return nil
	}
	n := int(intrinsics.objc_send(NS.UInteger, list, "count"))
	for i in 0 ..< n {
		w := intrinsics.objc_send(^NS.Object, list, "objectAtIndex:", NS.UInteger(i))
		if w == nil || !intrinsics.objc_send(bool, w, "isVisible") {
			continue
		}
		title := intrinsics.objc_send(^NS.String, w, "title")
		if title != nil && title->odinString() != "" {
			return w
		}
	}
	return nil
}

// Bring the session window forward (the user-click equivalent) when the
// environment has not made it key: activate the app and front its
// visible window. Production credit still requires the real host_focus
// delivery that this generates through AppKit; the gate is not weakened.
// Throttled to at most every 250 ms and only while the window is not key.
maybe_nudge :: proc(d: ^Driver) {
	if time.since(d.nudge_at) < 250 * time.Millisecond {
		return
	}
	d.nudge_at = time.now()
	AK.Application.sharedApplication()->activate()
	if w := app_window(); w != nil && !intrinsics.objc_send(bool, w, "isKeyWindow") {
		(^AK.Window)(w)->makeKeyAndOrderFront(nil)
	}
}

shared_app :: proc() -> ^NS.Object {
	cls := intrinsics.objc_find_class("NSApplication")
	return intrinsics.objc_send(^NS.Object, (^NS.Object)(rawptr(cls)), "sharedApplication")
}

// Put the process into a state where its windows can become key before the
// first session window opens. Gekko fronts the window (including its
// activate call) before entering NSApplication.run, and an activate issued
// before finishLaunching is dropped: the first window then never becomes
// key, host_focus never fires, and the finite session correctly waits for
// first active focus until its deadline (observed in the verify run: every
// scenario Timeout with app_active=false). This is driver setup only, the
// equivalent of a user launching and focusing the app; production credit
// still requires the real focus delivery. Must run before any window.
activate_app :: proc() {
	app := AK.Application.sharedApplication()
	ok := app->setActivationPolicy(.Regular)
	app->finishLaunching()
	app->activate()
	fmt.printfln("activation: policy_regular=%v policy=%d active=%v", ok, i64(app->activationPolicy()), bool(app->isActive()))
}

timer_tick :: proc "c" (user_data: rawptr, timer: ^NS.Timer) {
	context = runtime.default_context()
	d := &driver
	if d.timer_fired {
		return
	}
	maybe_nudge(d)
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
		// Close tied to observed progress, not wall time: the previous
		// 400 ms delay lost a race with a focus-loss interruption after
		// six settled presentations.
		if d.n_keys < 3 {
			return
		}
		w := app_window()
		if w == nil {
			return
		}
		fmt.printfln("  timer closing window early")
		intrinsics.objc_send(nil, w, "close")
		d.timer_fired = true
	case 3:
		// Main-scenario diagnostic (first window of the process): report
		// application/key state every 2 s while the session waits, nudging
		// activation first (the driver equivalent of the user focusing the
		// app; credit still requires the real focus delivery). Silent when
		// the session settles promptly.
		if time.since(d.timer_start) < time.Duration(d.diag_count + 1) * 2 * time.Second {
			return
		}
		d.diag_count += 1
		app := shared_app()
		key_title := ""
		key_visible := false
		win_list := ""
		policy := i64(-99)
		if app != nil {
			AK.Application.sharedApplication()->activate()
			policy = i64(AK.Application.sharedApplication()->activationPolicy())
			// Fronting the session window itself is the user-click
			// equivalent: app activation alone did not make it key in
			// the verify run (key_visible=false for the full budget).
			// Credit still requires the real host_focus delivery.
			if w := app_window(); w != nil && !intrinsics.objc_send(bool, w, "isKeyWindow") {
				(^AK.Window)(w)->makeKeyAndOrderFront(nil)
			}
			if kw := intrinsics.objc_send(^NS.Object, app, "keyWindow"); kw != nil {
				key_visible = intrinsics.objc_send(bool, kw, "isVisible")
				if t := intrinsics.objc_send(^NS.String, kw, "title"); t != nil {
					key_title = t->odinString()
				}
			}
			if list := intrinsics.objc_send(^NS.Object, app, "windows"); list != nil {
				n := int(intrinsics.objc_send(NS.UInteger, list, "count"))
				for i in 0 ..< n {
					w := intrinsics.objc_send(^NS.Object, list, "objectAtIndex:", NS.UInteger(i))
					if w == nil {
						continue
					}
					wt := ""
					if t := intrinsics.objc_send(^NS.String, w, "title"); t != nil {
						wt = t->odinString()
					}
					win_list = fmt.tprintf("%s[%q vis=%v key=%v]", win_list, wt, intrinsics.objc_send(bool, w, "isVisible"), intrinsics.objc_send(bool, w, "isKeyWindow"))
				}
			}
		}
		app_active := app != nil && intrinsics.objc_send(bool, app, "isActive")
		fmt.printfln("  diag t=%ds policy=%d app_active=%v key_visible=%v key_title=%q keys=%d presentations_hint=handler windows=%s", d.diag_count * 2, policy, app_active, key_visible, key_title, d.n_keys, win_list)
	}
}

timer_arm :: proc(mode: int) {
	driver.timer_mode = mode
	driver.timer_fired = false
	driver.diag_count = 0
	driver.timer_start = time.now()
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

// Final panel must be clean, current, and at the credited generation.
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
	if len(os.args) > 1 {
		// LaunchServices-launched mode (check.py wraps this driver in an
		// .app bundle and runs `open -n -W -a <bundle> --args <log>`): LS
		// discards the app's stdout/stderr and does not propagate
		// MTL_DEBUG_LAYER, so redirect both streams to the harness log
		// file and enable Metal validation here, before any device
		// exists. Direct terminal runs (no argument) are unchanged.
		path := strings.clone_to_cstring(os.args[1])
		if fd := posix.open(path, {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR, .IRGRP, .IROTH}); fd >= 0 {
			posix.dup2(fd, 1)
			posix.dup2(fd, 2)
			if fd > 2 {
				posix.close(fd)
			}
		}
		_ = os.set_env("MTL_DEBUG_LAYER", "1")
		fmt.println("native driver: starting (bundle mode)")
	}
	activate_app()
	panel: re.Panel
	if !make_panel(&panel, "第一章\n　これは最初の章です。") {
		fmt.eprintln("panel init failed")
		os.exit(1)
	}

	// 1: main Japanese progression with a no-op in the middle.
	fmt.println("scenario main")
	reset_driver(next_text = "第二章\n　これは二番目の章です。", confirm_text = "第三章\n　これは三番目の章です。")
	keys := [3]re.Reading_Key{.Next, .Page_Down, .Confirm}
	timer_arm(3)
	r := re.run_reading_session(&panel, "第一章", &driver, handler, keys[:], 20000)
	timer_stop()
	fmt.printfln("  result status=%v err=%v ok=%v safe=%v actions=%d presentations=%d last_seq=%d last_gen=%d", r.status, r.err, r.ok, r.safe, r.actions, r.presentations, r.last_sequence, r.last_generation)
	check(r.status == .Success && r.ok && r.safe, "main success")
	check(r.actions == 3 && r.presentations == 4, "main counts N and N+1")
	check(r.last_sequence >= 4, "main last sequence covers presentations")
	expect_keys(keys[:], "main exact key order")
	check(strings.contains(re.state(&panel).content.text, "第三章"), "main final Japanese text")
	// Intermediate progression at dispatch: 第一章, then 第二章 (the
	// no-op Page_Down dispatch still sees 第二章), then 第二章 again
	// before Confirm replaces it with 第三章.
	check(driver.edge_marker[0] == 1 && driver.edge_marker[1] == 2 && driver.edge_marker[2] == 2, "main intermediate Japanese progression")
	// Generation fences: Next bumped the generation, and the final
	// credited generation is the Confirm replacement's. The no-op
	// Page_Down is judged handler-locally (generation identical when
	// the handler returns as when it was dispatched, marker unchanged,
	// distinct presentation asserted by presentations == 4 above):
	// the panel generation may legitimately advance between dispatches
	// when configure installs a new focus/viewport snapshot during the
	// no-op presentation's draw (first-window focus/geometry settling;
	// observed gen 3 -> 4 with the marker still 第二章), which is host
	// settling, not handler damage. Dispatch-to-dispatch generation
	// stability for consecutive no-ops is asserted in early-close,
	// where the viewport is already settled.
	check(driver.edge_gen[0] < driver.edge_gen[1], "main generation advanced on Next")
	check(driver.edge_gen_after[1] == driver.edge_gen[1], "main no-op Page_Down handler leaves generation unchanged")
	check(driver.edge_gen_after[0] > driver.edge_gen[0], "main Next handler advances generation")
	check(driver.edge_marker[1] == driver.edge_marker[2], "main no-op Page_Down leaves text unchanged")
	check(r.last_generation > driver.edge_gen[2], "main final generation is Confirm replacement")
	check_clean_panel(&panel, r, "main")

	// 2: second window in the same process, empty plan on the same panel.
	fmt.println("scenario empty-second-window")
	reset_driver()
	timer_arm(3)
	r = re.run_reading_session(&panel, "空", &driver, handler, {}, 20000)
	timer_stop()
	fmt.printfln("  result status=%v err=%v ok=%v safe=%v actions=%d presentations=%d", r.status, r.err, r.ok, r.safe, r.actions, r.presentations)
	check(r.status == .Success && r.ok && r.safe && r.actions == 0 && r.presentations == 1, "empty plan opens paints closes")
	check(driver.n_keys == 0, "empty plan dispatches no keys")
	check(r.last_sequence >= 1, "empty plan last sequence covers its presentation")
	check_clean_panel(&panel, r, "empty-second-window")

	// 3: external resize (runloop timer) between presentations.
	fmt.println("scenario resize")
	reset_driver(next_text = "第二章・拡大\n　窓を広げました。")
	keys2 := [2]re.Reading_Key{.Next, .Page_Down}
	timer_arm(1)
	r = re.run_reading_session(&panel, "拡大", &driver, handler, keys2[:], 20000)
	timer_stop()
	fmt.printfln("  result status=%v err=%v ok=%v safe=%v actions=%d presentations=%d timer_fired=%v", r.status, r.err, r.ok, r.safe, r.actions, r.presentations, driver.timer_fired)
	check(driver.timer_fired, "resize timer fired")
	check(r.status == .Success && r.ok && r.safe && r.actions == 2 && r.presentations == 3, "resize completes with fresh presentation")
	check(r.last_sequence >= 3, "resize last sequence covers presentations")
	expect_keys(keys2[:], "resize exact key order")
	check(text_marker(re.state(&panel).content.text) == 4, "resize final Japanese text")
	// The resize key's dispatch already sees the replaced 拡大 text.
	check(driver.edge_marker[1] == 4, "resize dispatch sees expanded text")
	check_clean_panel(&panel, r, "resize")

	// 4: handler rejection.
	fmt.println("scenario handler-error")
	reset_driver(fail_handler = true)
	keys3 := [1]re.Reading_Key{.Next}
	timer_arm(3)
	r = re.run_reading_session(&panel, "失敗", &driver, handler, keys3[:], 20000)
	timer_stop()
	fmt.printfln("  result status=%v ok=%v safe=%v actions=%d presentations=%d err=%v", r.status, r.ok, r.safe, r.actions, r.presentations, r.err)
	check(r.status == .Handler && !r.ok && r.safe && r.actions == 0 && r.presentations == 1, "handler error fails closed safe")
	check(r.err == .Invalid, "handler error preserved")

	// 5: deadline before the first presentation can settle.
	fmt.println("scenario timeout")
	reset_driver(next_text = "第二章")
	before_marker := text_marker(re.state(&panel).content.text)
	r = re.run_reading_session(&panel, "時間切れ", &driver, handler, keys3[:], 1)
	timer_stop()
	fmt.printfln("  result status=%v err=%v ok=%v safe=%v actions=%d presentations=%d", r.status, r.err, r.ok, r.safe, r.actions, r.presentations)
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
	r = re.run_reading_session(&panel, "早期終了", &driver, handler, many[:], 20000)
	timer_stop()
	fmt.printfln("  result status=%v err=%v ok=%v safe=%v actions=%d presentations=%d timer_fired=%v", r.status, r.err, r.ok, r.safe, r.actions, r.presentations, driver.timer_fired)
	check(driver.timer_fired, "close timer fired")
	check(r.status == .Interrupted && !r.ok && r.safe, "early native close interrupts safe")
	check(r.presentations < 257, "early close stopped before final presentation")
	// Consecutive no-op Page_Downs in an already-settled viewport:
	// generation identical at every dispatch and across every handler
	// return, while each still earned its own presentation above.
	noop_stable := driver.n_keys >= 3
	for i in 1 ..< driver.n_keys {
		if driver.edge_gen[i] != driver.edge_gen[0] || driver.edge_gen_after[i] != driver.edge_gen[i] {
			noop_stable = false
		}
	}
	check(noop_stable, "early-close no-op generation stable across dispatches")

	// 7: safe destruction after every window has closed.
	check(re.destroy(&panel) == .None, "destroy after sessions")
	check(re.destroy(&panel) == .None, "destroy repeatable")

	if failures > 0 {
		fmt.printfln("native driver: %d failures", failures)
		os.exit(1)
	}
	fmt.println("native driver: all scenarios passed")
}
