#+test
#+build darwin
package terminal_view

import "core:strings"
import "core:testing"
import term ".."

// A fresh narrow frame must not allocate the invisible button label, even while
// a running status competes for the same header space. Exercise real encoding.
@(test)
parity_narrow_header_does_not_build_hidden_button :: proc(t: ^testing.T) {
	scales := [2]f64{1, 2}
	for scale in scales {
		g: Rig
		if !rig_open(t, &g) {continue}
		term.session_insert_text(&g.s, "x")
		req, st, _ := term.session_submit(&g.s, 2)
		if testing.expect_value(t, st, term.Submit_Status.Dispatched) {
			_, ok := render(t, &g, 100, LH, scale)
			testing.expect(t, ok)
			for key in g.v.labels {
				testing.expect(t, !strings.has_prefix(key, "Hop Jump (f)\x00"))
			}
			term.request_destroy(&req)
		}
		rig_close(t, &g)
	}
}

// Cancellation has a wider label than running and must obey the same fit rule.
@(test)
parity_cancelling_status_requires_space :: proc(t: ^testing.T) {
	scales := [2]f64{1, 2}
	widths := [3]f64{5, 20, 1200}
	for scale in scales {
		for width in widths {
			g: Rig
			if !rig_open(t, &g) {continue}
			term.session_insert_text(&g.s, "x")
			req, st, _ := term.session_submit(&g.s, 2)
			if testing.expect_value(t, st, term.Submit_Status.Dispatched) {
				_, changed := term.session_cancel(&g.s)
				testing.expect(t, changed)
				_, ok := render(t, &g, width, LH, scale)
				testing.expect(t, ok)
				found := false
				for key in g.v.labels {
					if strings.has_prefix(key, "cancelling…\x00") {found = true}
				}
				testing.expect_value(t, found, width == 1200)
				term.request_destroy(&req)
			}
			rig_close(t, &g)
		}
	}
}

// A running status should only be allocated when the header has space.
// Fresh caches and a wide positive control distinguish omission from failure.
@(test)
parity_header_status_requires_space :: proc(t: ^testing.T) {
	scales := [2]f64{1, 2}
	widths := [3]f64{5, 20, 1200}
	for scale in scales {
		for width in widths {
			g: Rig
			if !rig_open(t, &g) {continue}
			term.session_insert_text(&g.s, "x")
			req, st, _ := term.session_submit(&g.s, 2)
			if testing.expect_value(t, st, term.Submit_Status.Dispatched) {
				_, ok := render(t, &g, width, LH, scale)
				testing.expect(t, ok)
				found := false
				for key in g.v.labels {
					if strings.has_prefix(key, "running…\x00") {found = true}
				}
				testing.expect_value(t, found, width == 1200)
				term.request_destroy(&req)
			}
			rig_close(t, &g)
		}
	}
}

// A running status can consume the entire header. A fresh cache makes an
// unexpected label allocation observable; a wide frame proves both labels
// are requested when space is available.
@(test)
parity_header_only_builds_labels_with_space :: proc(t: ^testing.T) {
	widths := [2]f64{20, 1200}
	scales := [2]f64{1, 2}
	for scale in scales {
		for width in widths {
			g: Rig
			if !rig_open(t, &g) {continue}
			term.session_insert_text(&g.s, "x")
			req, st, _ := term.session_submit(&g.s, 2)
			if testing.expect_value(t, st, term.Submit_Status.Dispatched) {
				_, ok := render(t, &g, width, LH, scale)
				testing.expect(t, ok)
				mode_found, hint_found := false, false
				for key in g.v.labels {
					if strings.has_prefix(key, "TERM: ") {mode_found = true}
					if strings.has_prefix(key, HINT_TEXT) {hint_found = true}
				}
				testing.expect_value(t, mode_found, width == 1200)
				testing.expect_value(t, hint_found, width == 1200)
				term.request_destroy(&req)
			}
			rig_close(t, &g)
		}
	}
}
