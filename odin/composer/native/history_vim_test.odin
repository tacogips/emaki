#+build darwin
#+test
package composer_native

import "core:testing"
import composer ".."
import sh "../../stream_history"
import gm "../../../vendor/gekko/gpu"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

@(private)
vim_at_start :: proc(t: ^testing.T, a: ^Adapter) {
	prepare(t, a)
	sh.place(&a.history, {}, false)
}

@(private)
vim_chars :: proc(t: ^testing.T, a: ^Adapter, value: string) {
	for i in 0 ..< len(value) {
		testing.expect(t, history_vim_key(a, 0, value[i:i + 1], false, false, false))
	}
}

@(private)
vim_enter :: proc(t: ^testing.T, a: ^Adapter) {
	testing.expect(t, history_vim_key(a, win.KEY_RETURN, "", false, false, false))
}

@(test)
vim_walks :: proc(t: ^testing.T) {
	r: View_Rig
	if !view_open(t, &r) {return}
	defer view_close(t, &r)
	add(t, &r.a, "alpha beta")
	add(t, &r.a, "gamma delta")
	vim_at_start(t, &r.a)
	vim_chars(t, &r.a, "w")
	testing.expect_value(t, r.a.history.head, sh.Pos{0, 6})
	vim_chars(t, &r.a, "/delta")
	vim_enter(t, &r.a)
	testing.expect_value(t, r.a.history.head, sh.Pos{1, 6})
	testing.expect_value(t, history_query(&r.a.history_vim), "delta")
	vim_chars(t, &r.a, "gg")
	testing.expect_value(t, r.a.history.head, sh.Pos{0, 0})
}

@(test)
vim_never_edits :: proc(t: ^testing.T) {
	r: View_Rig
	if !view_open(t, &r) {return}
	defer view_close(t, &r)
	add(t, &r.a, "alpha beta")
	testing.expect_value(t, embedded_insert(&r.a, "unsaved", ime.MISSING), Edit_Outcome.Applied)
	vim_at_start(t, &r.a)
	vim_chars(t, &r.a, "xddpuoa")
	vim_enter(t, &r.a)
	testing.expect_value(t, composer.controller_draft(&r.c), "unsaved")
	content, found := entry_content(&r.a, 0)
	testing.expect(t, found && content == "alpha beta")
	testing.expect(t, r.a.history.active)
}

@(test)
reply_grows_under_visual :: proc(t: ^testing.T) {
	r: View_Rig
	if !view_open(t, &r) {return}
	defer view_close(t, &r)
	id := add(t, &r.a, "alpha", false)
	add(t, &r.a, "gamma")
	vim_at_start(t, &r.a)
	vim_chars(t, &r.a, "lv")
	more(t, &r.a, id, " beta")
	vim_chars(t, &r.a, "j")
	testing.expect_value(t, r.a.history.anchor, sh.Pos{0, 1})
	testing.expect_value(t, r.a.history.head, sh.Pos{1, 1})
	testing.expect(t, r.a.history_vim.stale, "visual motion uses its original snapshot")
}

@(test)
search_after_append :: proc(t: ^testing.T) {
	r: View_Rig
	if !view_open(t, &r) {return}
	defer view_close(t, &r)
	id := add(t, &r.a, "alpha", false)
	vim_at_start(t, &r.a)
	vim_chars(t, &r.a, "/delta")
	vim_enter(t, &r.a)
	testing.expect_value(t, r.a.history.head, sh.Pos{})
	more(t, &r.a, id, " delta")
	vim_chars(t, &r.a, "n")
	testing.expect_value(t, r.a.history.head, sh.Pos{0, 6})
	testing.expect_value(t, history_search(&r.a, "delta"), 1)
	testing.expect_value(t, history_search(&r.a, ""), 0)
}

@(test)
i_returns_the_keys :: proc(t: ^testing.T) {
	r: View_Rig
	if !view_open(t, &r) {return}
	defer view_close(t, &r)
	add(t, &r.a, "history")
	vim_at_start(t, &r.a)
	vim_chars(t, &r.a, "i")
	testing.expect(t, !r.a.history.active)
	testing.expect(t, !history_vim_key(&r.a, 0, "x", false, false, false))
	testing.expect_value(t, composer.controller_draft(&r.c), "")
	testing.expect_value(t, embedded_insert(&r.a, "x", ime.MISSING), Edit_Outcome.Applied)
}

@(test)
mark_follows_streaming :: proc(t: ^testing.T) {
	r: View_Rig
	if !view_open(t, &r) {return}
	defer view_close(t, &r)
	id := add(t, &r.a, "live\nreply", false)
	prepare(t, &r.a)
	type_mark :: struct {n: int, x, y: f64}
	mark: type_mark
	sink := Paint_Sink{
		user = &mark, scale = 1,
		text = proc(user: rawptr, value: string, x, top, height, size: f64, clip: gm.Rect, rgba: [4]f32) -> bool {
			// lifetime: the test owns the collector during the synchronous paint.
			m := (^type_mark)(user)
			if value == "●" {m.n += 1; m.x, m.y = x, top}
			return true
		},
	}
	if !testing.expect(t, history_paint_over(&r.a, sink)) {return}
	pane, _ := history_pane_rect(&r.a)
	width, err := text.font_measure(&r.a.history_layout.font, "●")
	testing.expect(t, err == .None && mark.n == 1 && mark.x == pane.x + pane.w - 4 - width.advance)
	testing.expect(t, mark.y > pane.y)
	mark = {}
	_, _ = finish_by_id(&r.a, id)
	prepare(t, &r.a)
	testing.expect(t, history_paint_over(&r.a, sink))
	testing.expect_value(t, mark.n, 0)
	_ = add(t, &r.a, "still growing", false)
	for _ in 0 ..< 20 {add(t, &r.a, "a later entry")}
	prepare(t, &r.a)
	testing.expect(t, history_paint_over(&r.a, sink))
	testing.expect_value(t, mark.n, 0)
}
