#+test
#+build darwin
package main

import "core:testing"
import tp "../process"
import term ".."
import tv "../view"

// Results recorded by the reentry probes below. File-scope because the
// probes run inside genuine host callbacks (clipboard IO, runner start)
// where no test context is available.
@(private = "file")
reentry_probe: struct {
	ran:         bool,
	command_ok:  bool,
	teardown_ok: bool,
}

@(private = "file")
reenter_during_clipboard :: proc(user: rawptr) {
	h := (^Host)(user)
	reentry_probe.ran = true
	reentry_probe.command_ok = host_command(h, .Select_All)
	reentry_probe.teardown_ok = host_teardown(h)
}

@(private = "file")
reenter_during_start :: proc(user: rawptr, key: tp.Key, command, cwd, path: string) -> tp.Fake_Response {
	h := (^Host)(user)
	reentry_probe.ran = true
	reentry_probe.command_ok = host_command(h, .Select_All)
	return tp.Fake_Response{stdout = "out\n"}
}

// Commands and teardown reject reentry from genuine callbacks: nested
// during clipboard IO (in_command) and during runner start inside a Return
// key dispatch (in_key). The native/hook depths are covered by the IME
// hook injection in parity_text_ingress_test.odin and the trace driver's
// enter/leave operations in parity_trace_test.odin.
@(test)
parity_commands_reject_callback_reentry :: proc(t: ^testing.T) {
	// in_command: nested calls during a real Copy's clipboard write.
	{
		h: Host
		if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
			testing.fail_now(t, "host_init failed")
		}
		host_use_fake(&h, nil)
		host_focus(&h, true)
		term.session_insert_text(&h.sess, "original")
		host_command(&h, .Select_All)
		reentry_probe = {}
		h.mem.on_op = reenter_during_clipboard
		h.mem.on_op_user = &h
		host_command(&h, .Copy) // returns false: a copy changes nothing on screen
		testing.expect_value(t, h.stats.copies, 1)
		testing.expect(t, reentry_probe.ran && !reentry_probe.command_ok, "nested command during clipboard IO must be refused")
		testing.expect(t, !reentry_probe.teardown_ok, "teardown during clipboard IO must be refused")
		testing.expect(t, host_teardown(&h))
	}
	// in_key: nested call during runner start inside a fresh Return.
	{
		h: Host
		if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
			testing.fail_now(t, "host_init failed")
		}
		host_use_fake(&h, reenter_during_start, &h)
		if !tv.view_proj_start(&h.view) {
			testing.fail_now(t, "projection init failed")
		}
		h.up += {.Proj}
		host_focus(&h, true)
		term.session_insert_text(&h.sess, "echo hi")
		host_after(&h)
		reentry_probe = {}
		id := 0
		testing.expect_value(t, host_key_input(&h, Key_Input{key_code = KEY_RETURN, timestamp = 1, identity = &id}), Disposition.Consumed)
		testing.expect_value(t, h.stats.deliveries, 1)
		testing.expect(t, reentry_probe.ran && !reentry_probe.command_ok, "nested command during Return dispatch must be refused")
		testing.expect(t, host_teardown(&h))
	}
}

@(test)
parity_hop_rejects_failed_host :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	host_fail(&h, "test failure")
	testing.expect_value(t, host_start_hop(&h, .Word), tv.Hop_Outcome.Refused)
	testing.expect_value(t, host_hop_button(&h), tv.Hop_Outcome.Refused)
	testing.expect_value(t, h.stats.hops, 0)
	testing.expect(t, host_teardown(&h))
}

@(private = "file")
replace_during_clipboard :: proc(user: rawptr) {
	h := (^Host)(user)
	term.session_insert_text(&h.sess, "replacement")
}

@(private = "file")
blur_during_clipboard :: proc(user: rawptr) {
	host_focus((^Host)(user), false)
}

@(private = "file")
fail_during_clipboard :: proc(user: rawptr) {
	host_fail((^Host)(user), "clipboard callback failure")
}

@(test)
parity_clipboard_failure_cancels_paste :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	if !tv.view_proj_start(&h.view) {
		host_teardown(&h)
		testing.fail_now(t, "projection init failed")
	}
	h.up += {.Proj}
	host_use_fake(&h, nil)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "original")
	host_after(&h)
	testing.expect(t, h.clip.write(h.clip.ctx, "paste value"))
	host_command(&h, .Select_All)
	revision := term.session_revision(&h.sess)
	h.mem.on_op = fail_during_clipboard
	h.mem.on_op_user = &h
	testing.expect(t, !host_command(&h, .Paste))
	testing.expect(t, h.failed)
	testing.expect_value(t, term.session_input(&h.sess), "original")
	testing.expect_value(t, term.session_revision(&h.sess), revision)
	testing.expect_value(t, h.stats.refused_pastes, 1)
	testing.expect_value(t, h.mem.releases, 1)
	testing.expect(t, host_teardown(&h))
}

// Losing focus during clipboard IO must invalidate the pending edit.
@(test)
parity_clipboard_blur_cancels_pending_edit :: proc(t: ^testing.T) {
	commands := [2]Command{.Cut, .Paste}
	for cmd in commands {
		h: Host
		if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
			testing.fail_now(t, "host_init failed")
		}
		if !tv.view_proj_start(&h.view) {
			host_teardown(&h)
			testing.fail_now(t, "projection init failed")
		}
		h.up += {.Proj}
		host_use_fake(&h, nil)
		host_focus(&h, true)
		term.session_insert_text(&h.sess, "original")
		host_after(&h)
		testing.expect(t, h.clip.write(h.clip.ctx, "paste value"))
		host_command(&h, .Select_All)
		revision := term.session_revision(&h.sess)
		selection := term.session_selection(&h.sess)
		h.mem.on_op = blur_during_clipboard
		h.mem.on_op_user = &h
		testing.expect(t, !host_command(&h, cmd))
		testing.expect(t, !term.session_focused(&h.sess))
		testing.expect_value(t, term.session_input(&h.sess), "original")
		testing.expect_value(t, term.session_revision(&h.sess), revision)
		testing.expect(t, term.session_selection(&h.sess) == selection)
		testing.expect_value(t, h.stats.cuts, 0)
		testing.expect_value(t, h.stats.pastes, 0)
		if cmd == .Cut {
			testing.expect_value(t, h.mem.data, "original")
		} else {
			testing.expect_value(t, h.mem.releases, 1)
		}
		testing.expect(t, host_teardown(&h))
	}
}

@(test)
parity_clipboard_reentrant_document_change :: proc(t: ^testing.T) {
	commands := [3]Command{.Copy, .Cut, .Paste}
	for cmd in commands {
		h: Host
		if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
			testing.fail_now(t, "host_init failed")
		}
		if !tv.view_proj_start(&h.view) {
			host_teardown(&h)
			testing.fail_now(t, "projection init failed")
		}
		h.up += {.Proj}
		host_use_fake(&h, nil)
		host_focus(&h, true)
		term.session_insert_text(&h.sess, "original")
		host_after(&h)
		testing.expect(t, h.clip.write(h.clip.ctx, "paste value"))
		host_command(&h, .Select_All)
		h.mem.on_op = replace_during_clipboard
		h.mem.on_op_user = &h
		changed := host_command(&h, cmd)
		testing.expect(t, !changed)
		testing.expect_value(t, term.session_input(&h.sess), "replacement")
		testing.expect_value(t, h.stats.cuts, 0)
		testing.expect_value(t, h.stats.pastes, 0)
		if cmd == .Copy || cmd == .Cut {
			testing.expect_value(t, h.mem.data, "original")
		} else {
			testing.expect_value(t, h.mem.releases, 1)
		}
		testing.expect(t, host_teardown(&h))
	}
}

// Paste must reject the entire invalid payload and release each successful read.
@(test)
parity_clipboard_invalid_paste_is_atomic :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	if !tv.view_proj_start(&h.view) {
		host_teardown(&h)
		testing.fail_now(t, "projection init failed")
	}
	h.up += {.Proj}
	host_use_fake(&h, nil)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "original")
	host_after(&h)
	host_command(&h, .Select_All)
	revision := term.session_revision(&h.sess)
	selection := term.session_selection(&h.sess)
	invalid := [5]string{"", "a\nb", "a\rb", "a\x00b", "a\xffb"}
	for payload, i in invalid {
		testing.expect(t, h.clip.write(h.clip.ctx, payload))
		testing.expect(t, !host_command(&h, .Paste))
		testing.expect_value(t, term.session_input(&h.sess), "original")
		testing.expect_value(t, term.session_revision(&h.sess), revision)
		testing.expect(t, term.session_selection(&h.sess) == selection)
		// The fake clipboard refuses an empty read without returning storage.
		testing.expect_value(t, h.mem.releases, i)
	}
	testing.expect_value(t, h.stats.pastes, 0)
	testing.expect(t, host_teardown(&h))
}

// An explicit cut whose selection crosses the prompt start performs zero
// clipboard writes: validation precedes any clipboard touch.
@(test)
parity_crossing_cut_zero_writes :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	defer host_teardown(&h)
	host_use_fake(&h, nil)
	host_focus(&h, true)
	term.session_insert_text(&h.sess, "original")
	host_after(&h)
	testing.expect(t, h.clip.write(h.clip.ctx, "SENTINEL"))
	writes := h.mem.writes
	rev := term.session_revision(&h.sess)
	before := string(term.session_text(&h.sess))
	// Directed selection from the transcript into the editable tail.
	term.session_select(&h.sess, 0, term.session_prompt_start(&h.sess) + 2)
	testing.expect(t, !host_command(&h, .Cut))
	testing.expect_value(t, h.mem.writes, writes)
	testing.expect_value(t, h.mem.data, "SENTINEL")
	testing.expect_value(t, string(term.session_text(&h.sess)), before)
	testing.expect_value(t, term.session_revision(&h.sess), rev)
	testing.expect_value(t, h.stats.cuts, 0)
}

// A failed clipboard write preserves every document byte, the revision and
// the directed selection, for both Cut and Copy.
@(test)
parity_failed_clipboard_write_preserves_document :: proc(t: ^testing.T) {
	for cmd in ([2]Command{.Copy, .Cut}) {
		h: Host
		if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
			testing.fail_now(t, "host_init failed")
		}
		host_use_fake(&h, nil)
		host_focus(&h, true)
		term.session_insert_text(&h.sess, "original")
		host_after(&h)
		testing.expect(t, h.clip.write(h.clip.ctx, "keepme"))
		host_command(&h, .Select_All)
		rev := term.session_revision(&h.sess)
		sel := term.session_selection(&h.sess)
		before := string(term.session_text(&h.sess))
		h.mem.fail_write = true
		testing.expectf(t, !host_command(&h, cmd), "command %v must fail closed", cmd)
		testing.expect_value(t, string(term.session_text(&h.sess)), before)
		testing.expect_value(t, term.session_revision(&h.sess), rev)
		testing.expect(t, term.session_selection(&h.sess) == sel)
		testing.expect_value(t, h.mem.data, "keepme")
		testing.expect_value(t, h.stats.copies, 0)
		testing.expect_value(t, h.stats.cuts, 0)
		testing.expect(t, host_teardown(&h))
	}
}
