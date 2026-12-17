#+build darwin
#+test
package paint

import "core:testing"
import widgets ".."
import text "../../gekko/text"

@(test)
lines_keep_shaped_unicode_until_cleanup :: proc(t: ^testing.T) {
	items := [?]widgets.Item{widgets.button(1, "検索", 1), widgets.button(2, "", 2), widgets.button(3, "A ", 3)}
	rows := [?]widgets.Row{widgets.toolbar({0, 0}, {0, 0, 200, 40}, items[:])}
	s: Lines
	if !testing.expect_value(t, lines_init(&s, rows[:], len(items), "", 14, context.allocator), widgets.Error.None) { return }
	defer lines_destroy(&s)
	for item, i in items {
		line: text.Line
		if !testing.expect_value(t, text.line_init(&line, item.label, "", 14), text.Error.None) { return }
		m := text.line_metrics(&line)
		testing.expect_value(t, s.metrics[i].advance, m.advance)
		testing.expect_value(t, s.metrics[i].height, m.height)
		text.line_destroy(&line)
	}
}

@(test)
lines_release_partial_work_on_error :: proc(t: ^testing.T) {
	items := [?]widgets.Item{widgets.button(1, "ok", 1), widgets.button(2, "bad\nline", 2)}
	rows := [?]widgets.Row{widgets.toolbar({0, 0}, {0, 0, 200, 40}, items[:])}
	s: Lines
	testing.expect_value(t, lines_init(&s, rows[:], 2, "", 14, context.allocator), widgets.Error.Text)
	testing.expect_value(t, s.initialized, 0)
	testing.expect_value(t, len(s.lines), 0)
	lines_destroy(&s)
}

@(test)
lines_reject_zero_count_with_items :: proc(t: ^testing.T) {
	items := [?]widgets.Item{widgets.button(1, "A", 1)}
	rows := [?]widgets.Row{widgets.toolbar({0, 0}, {0, 0, 100, 40}, items[:])}
	s: Lines
	testing.expect_value(t, lines_init(&s, rows[:], 0, "", 14, context.allocator), widgets.Error.Invalid_Count)
	testing.expect_value(t, s.initialized, 0)
	lines_destroy(&s)
}

@(test)
lines_validate_count_across_rows :: proc(t: ^testing.T) {
	first := [?]widgets.Item{widgets.button(1, "A", 1)}
	second := [?]widgets.Item{widgets.button(2, "B", 2)}
	rows := [?]widgets.Row{
		widgets.toolbar({0, 0}, {0, 0, 100, 40}, first[:]),
		widgets.toolbar({0, 40}, {0, 40, 100, 80}, second[:]),
	}
	counts := [?]int{1, 3}
	for count in counts {
		s: Lines
		testing.expect_value(t, lines_init(&s, rows[:], count, "", 14, context.allocator), widgets.Error.Invalid_Count)
		testing.expect_value(t, s.initialized, 0)
		testing.expect_value(t, len(s.lines), 0)
		testing.expect_value(t, len(s.metrics), 0)
		lines_destroy(&s)
	}
	empty := [?]widgets.Row{widgets.toolbar({0, 0}, {0, 0, 100, 40}, nil)}
	s: Lines
	testing.expect_value(t, lines_init(&s, empty[:], 0, "", 14, context.allocator), widgets.Error.None)
	testing.expect_value(t, s.initialized, 0)
	lines_destroy(&s)
}
