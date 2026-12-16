#+test
#+build darwin
package main

import "core:testing"
import term ".."
import tv "../view"

@(test)
parity_commands_reject_callback_reentry :: proc(t: ^testing.T) {
	h: Host
	if !host_init(&h, .Smoke, "/work/proj", "/work", 1) {
		testing.fail_now(t, "host_init failed")
	}
	host_use_fake(&h, nil)
	host_focus(&h, true)
	h.in_key = true
	testing.expect(t, !host_command(&h, .Select_All))
	h.in_key = false
	h.in_native = 1
	testing.expect(t, !host_command(&h, .Select_All))
	h.in_native = 0
	h.view.proj.in_hook = 1
	testing.expect(t, !host_command(&h, .Select_All))
	h.view.proj.in_hook = 0
	testing.expect(t, host_teardown(&h))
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
