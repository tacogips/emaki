#+test
#+build darwin
package terminal_view

import "core:fmt"
import "core:testing"
import "core:strings"
import text "../../../vendor/gekko/text"
import term ".."
import "../../../vendor/gekko/ime"

@(test)
row_matches_layout :: proc(t: ^testing.T) {
	parts := [?]string{"", "a", "日", "\t", "\u0301", "\x01", "\u0085", "\u2028"}
	vector := 0
	for prompt in parts {
		for before in parts {
			for insert in parts {
				for after in parts {
					src := strings.concatenate({prompt, before, insert, after}, context.allocator)
					defer delete(src)
					layout: Row_Layout
					if !testing.expect(t, layout_build(&layout, src, "", 0, context.allocator)) {
						return
					}
					defer layout_destroy(&layout)
					n := len(layout.disp)
					if #config(TERMINAL_BOUNDARY_VECTORS, false) {
						flags: [5]u8
						bounds := [5]int{0, 1, max(0, n-1), n, n+1}
						for limit, i in bounds {
							flags[i] = '1' if row_fits(prompt, before, insert, after, limit) else '0'
						}
						fmt.printfln("row %d %d %s", vector, n, string(flags[:]))
					}
					vector += 1
					for bound in n-1 ..= n+1 {
						if !testing.expect_value(t, row_fits(prompt, before, insert, after, bound), bound >= n) {
							return
						}
					}
				}
			}
		}
	}
}

@(test)
row_at_native_limit :: proc(t: ^testing.T) {
	M :: text.MAX_TEXT_BYTES
	buf := make([]u8, M+1)
	defer delete(buf)
	for &b in buf {b = 'a'}
	testing.expect(t, accept_row("", "", string(buf[:M]), ""))
	testing.expect(t, !accept_row("", "", string(buf), ""))
	testing.expect(t, !accept_row("日", "", string(buf[:M-2]), ""))
	// Tab stops must include the insert even when the suffix itself is unchanged.
	tail := string(buf[:M-4])
	testing.expect(t, accept_row("日", "a", "", "\t") && accept_row("", tail, "", "\t"))
	testing.expect(t, !accept_row("", tail, "a", "\t!"))
	testing.expect(t, !accept_row("", tail, "\x01", "\x01"))
}

@(private)
ime_row_limit :: proc(prompt, before, insert, after: string) -> bool {
	return row_fits(prompt, before, insert, after, 12)
}

@(test)
row_rejected_preedit_and_commit :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/", accept_row = ime_row_limit}) == .None) {return}
	defer term.session_destroy(&s)
	if !testing.expect(t, view_init(&v, &s)) {return}
	defer view_destroy(&v)
	term.session_set_focus(&s, true)
	if !testing.expect(t, view_proj_start(&v)) {return}
	p := view_ime_session(&v)
	rev := term.session_revision(&s)
	sel := term.session_selection(&s)
	// Nine prompt bytes and a tab expand to twelve. One more byte cannot fit.
	testing.expect(t, ime.mark_text(p, "\tx", ime.Range{2, 0}, ime.MISSING) == .None)
	testing.expect(t, v.proj.pending_cancel && !v.proj.has_mark && !v.proj.composing)
	view_proj_flush(&v)
	testing.expect(t, !ime.has_marked_text(p) && view_proj_valid(&v))
	testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None)
	testing.expect(t, v.proj.has_mark && v.proj.composing)
	testing.expect(t, ime.insert_text(p, "日本", ime.MISSING) == .None)
	view_proj_flush(&v)
	testing.expect(t, !v.proj.composing && !ime.has_marked_text(p) && view_proj_valid(&v))
	testing.expect(t, term.session_revision(&s) == rev && term.session_selection(&s) == sel && term.session_input(&s) == "")
	testing.expect(t, ime.insert_text(p, "日", ime.MISSING) == .None)
	testing.expect(t, term.session_revision(&s) == rev + 1 && term.session_input(&s) == "日")
}
