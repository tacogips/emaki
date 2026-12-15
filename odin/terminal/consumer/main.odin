package main

// External consumer of the headless terminal core. It exercises only the public API
// with a scripted, deterministic runner: no process, window, clipboard or GPU, and
// no command from user data is ever executed. The dependency gate in design.md
// requires that this package links without vendor/gekko, ../process or ../view.

import term ".."
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"

failures := 0

check :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		failures += 1
		fmt.eprintfln("FAIL %s (line %d)", what, loc.line)
	}
}

// Script maps a fixed literal command to its outcome. It never looks at the
// environment and never spawns anything.
Script_Entry :: struct {
	command: string,
	stdout:  string,
	stderr:  string,
	cwd:     string, // canonical result of a Change_Dir
}

SCRIPT := []Script_Entry {
	{command = "echo hi", stdout = "hi\n"},
	{command = "fail", stdout = "partial", stderr = "boom\n"},
	{command = "paint", stdout = "\x1b[31mred\x1b[0m plain \x1b[1;4mbold\x1b[0m\n"},
	{command = "cd /scripted/dir", cwd = "/scripted/dir"},
}

Fake_Runner :: struct {
	seen: [dynamic]string, // exact commands and cwd values the core handed over
	runs: int,
}

copy_string :: proc(s: string) -> string {
	out, _ := strings.clone(s)
	return out
}

fake_run :: proc(r: ^Fake_Runner, req: term.Request) -> term.Completion {
	r.runs += 1
	append(&r.seen, copy_string(req.command))
	append(&r.seen, copy_string(req.cwd))
	c := term.Completion {
		generation = req.generation,
		serial     = req.serial,
		kind       = req.kind,
	}
	for e in SCRIPT {
		if e.command == req.command {
			c.stdout = e.stdout
			c.stderr = e.stderr
			c.cwd = e.cwd
			return c
		}
	}
	c.diagnostic = "unscripted"
	return c
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)

	s: term.Session
	err := term.session_init(&s, term.Config{cwd = "/consumer/start", home = "/consumer/home", generation = 1}, alloc)
	check(err == .None, "init")
	runner: Fake_Runner
	runner.seen = make([dynamic]string, 0, 8)

	term.session_set_focus(&s, true)
	check(term.session_phase(&s) == .Ready, "ready")
	check(strings.has_suffix(term.session_text(&s), "emaki:start$ "), "prompt")
	check(term.session_mode(&s) == .Insert, "insert")

	// Typing and pasting never submit.
	st, _ := term.session_insert_text(&s, "echo hi")
	check(st == .Applied, "type")
	check(runner.runs == 0, "no run before submit")

	// The protected transcript rejects every raw edit.
	st, _ = term.session_replace(&s, 0, 4, "oops")
	check(st == .Rejected_Range, "guard")

	next_delivery := u64(1)
	submit_and_finish :: proc(s: ^term.Session, r: ^Fake_Runner, delivery: ^u64) -> term.Submit_Status {
		req, status, serr := term.session_submit(s, delivery^)
		delivery^ += 1
		check(serr == .None, "submit error")
		if status != .Dispatched {
			return status
		}
		defer term.request_destroy(&req)
		check(term.session_phase(s) == .Running, "running")
		c := fake_run(r, req)
		cs, cerr := term.session_complete(s, c)
		check(cs == .Applied && cerr == .None, "complete")
		return status
	}

	check(submit_and_finish(&s, &runner, &next_delivery) == .Dispatched, "dispatch echo")
	check(strings.has_suffix(term.session_text(&s), "hi\nemaki:start$ "), "echo output")
	check(runner.runs == 1, "one request")

	// stderr is red, stdout comes first, SGR spans are exact
	st, _ = term.session_insert_text(&s, "fail")
	check(st == .Applied, "type fail")
	check(submit_and_finish(&s, &runner, &next_delivery) == .Dispatched, "dispatch fail")
	spans := term.session_spans(&s)
	check(len(spans) == 1 && spans[0].pen == term.pen_error(), "stderr span")
	check(term.session_text(&s)[spans[0].from:spans[0].to] == "boom\n", "stderr text")

	st, _ = term.session_insert_text(&s, "paint")
	check(st == .Applied, "type paint")
	check(submit_and_finish(&s, &runner, &next_delivery) == .Dispatched, "dispatch paint")
	spans = term.session_spans(&s)
	check(len(spans) == 3, "paint spans")

	// History recall and draft restoration
	_, _ = term.session_insert_text(&s, "draft")
	changed, _ := term.session_history_step(&s, -1)
	check(changed && term.session_input(&s) == "paint", "recall newest")
	changed, _ = term.session_history_step(&s, 1)
	check(changed && term.session_input(&s) == "draft", "draft restored")

	// cd publishes the session cwd only on the matching success
	st, _ = term.session_replace(&s, term.session_prompt_start(&s), term.session_len(&s), "cd /scripted/dir")
	check(st == .Applied, "type cd")
	check(term.session_cwd(&s) == "/consumer/start", "cwd before")
	check(submit_and_finish(&s, &runner, &next_delivery) == .Dispatched, "dispatch cd")
	check(term.session_cwd(&s) == "/scripted/dir", "cwd after")
	check(strings.has_suffix(term.session_text(&s), "emaki:dir$ "), "prompt after cd")

	// Normal-mode navigation across scrollback never edits it
	before := copy_string(term.session_text(&s)[:term.session_prompt_start(&s)])
	term.session_key(&s, "escape", false)
	term.session_key(&s, "g", false)
	term.session_key(&s, "g", false)
	check(term.session_selection(&s).head == 0, "gg")
	term.session_key(&s, "x", false)
	check(term.session_text(&s)[:term.session_prompt_start(&s)] == before, "transcript immutable")
	delete(before)

	// Cancellation and close
	term.session_key(&s, "i", false)
	_, _ = term.session_insert_text(&s, "echo hi")
	req, status, _ := term.session_submit(&s, next_delivery)
	next_delivery += 1
	check(status == .Dispatched, "dispatch for cancel")
	r := term.session_key(&s, "c", true)
	check(r.stop.active && r.stop.serial == req.serial, "ctrl-c stop")
	rs, _ := term.session_retire(&s, req.generation, req.serial)
	check(rs == .Applied && term.session_phase(&s) == .Ready, "retire")
	term.request_destroy(&req)

	stop := term.session_close(&s)
	check(!stop.active, "close idle")
	term.session_destroy(&s)

	for str in runner.seen {
		delete(str)
	}
	delete(runner.seen)
	check(len(track.allocation_map) == 0, "no leaked allocations")
	check(len(track.bad_free_array) == 0, "no bad frees")
	mem.tracking_allocator_destroy(&track)

	if failures > 0 {
		fmt.eprintfln("consumer: %d failures", failures)
		os.exit(1)
	}
	fmt.println("consumer: ok")
}
