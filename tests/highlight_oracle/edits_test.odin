package main

import "core:strings"
import "core:testing"
import d "../../odin/document"
import h "../../odin/highlight"

// Run independently of rustc and the external baseline. Every successful edit
// must converge even when several revisions have been skipped by the renderer.
@(test)
skipped_revisions :: proc(t: ^testing.T) {
	for lang in h.Language_Id {
		doc: d.Document
		source := strings.repeat("/* 文 */ let x = 1;\r\n", 97, context.temp_allocator)
		if !testing.expect_value(t, d.document_init(&doc, source), d.Error.None) {return}
		defer d.document_destroy(&doc)
		hl: h.Highlighter
		if !testing.expect_value(t, h.highlighter_init(&hl, lang, {8, 5, 3}), h.Error.None) {return}
		defer h.highlighter_destroy(&hl)
		// Every inserted string ends on a line boundary. Always use row
		// positions from the current revision to avoid stale byte offsets.
		inserts := []string{"/*\n", "*/\n", "[{\n", "~~~js\n", "```\n", "\"key\": false,\n", "😀\n", "/*\n"}
		for generation in 0 ..< 36 {
			if generation != 0 {
				for j in 0 ..< 3 {
					index := uint((generation*17 + j*29) % 80)
					first := d.document_line_col_to_offset(&doc, index, 0)
					last := d.document_line_col_to_offset(&doc, index + 1, 0)
					replace := inserts[(generation+j)%len(inserts)]
					edit := d.Edit{first, last, replace}
					info := h.edit_prepare(&doc, edit)
					_, edit_err := d.document_apply_edit(&doc, edit)
					if !testing.expect_value(t, edit_err, d.Error.None) {return}
					if !testing.expect_value(t, h.invalidate_after_edit(&hl, &doc, info), h.Error.None) {return}
				}
			}
			from := uint(81 + generation%7)
			to := from + 9
			for attempt := 0; ; attempt += 1 {
				if !testing.expectf(t, attempt < 30, "no convergence in %v generation %d target %d cursor %d furthest %d", lang, generation, from, hl.cursor, hl.furthest) {return}
				batch, err := h.tokens_for_lines(&hl, &doc, from, to)
				if !testing.expect_value(t, err, h.Error.None) {return}
				defer h.batch_destroy(&batch)
				if batch.approximate {
					_, catch_err := h.catch_up(&hl, &doc)
					if !testing.expect_value(t, catch_err, h.Error.None) {return}
					continue
				}
				state := h.start_state(lang)
				defer h.state_destroy(&state)
				for row in 0 ..< to {
					tokens, next, lex_err := h.tokenize_line(lang, d.document_line_text(&doc, row), state)
					if !testing.expect_value(t, lex_err, h.Error.None) {return}
					defer h.tokens_destroy(&tokens)
					h.state_destroy(&state)
					state = next
					if row < from {continue}
					got := h.batch_line(&batch, row-from)
					if !testing.expectf(t, len(got) == len(tokens), "%v generation %d line %d", lang, generation, row) {return}
					for token, k in tokens {testing.expect_value(t, got[k], token)}
				}
				break
			}
		}
	}
}

// A scheduler may drain the background work before asking for the next frame.
// With K=8, row 86 is just past the five-row reach of checkpoint 80.
@(test)
drain_after_backward_scroll :: proc(t: ^testing.T) {
	for budget in uint(1) ..= 8 {
		drain_with_budget(t, budget)
	}
}

drain_with_budget :: proc(t: ^testing.T, budget: uint) {
	for lang in h.Language_Id {
		doc: d.Document
		body := strings.repeat("[{\n", 96, context.temp_allocator)
		if !testing.expect_value(t, d.document_init(&doc, body), d.Error.None) {return}
		defer d.document_destroy(&doc)
		hl: h.Highlighter
		if !testing.expect_value(t, h.highlighter_init(&hl, lang, {8, budget, 0}), h.Error.None) {return}
		defer h.highlighter_destroy(&hl)
		for first in ([2]uint{87, 86}) {
			initial, err := h.tokens_for_lines(&hl, &doc, first, first+1)
			if !testing.expect_value(t, err, h.Error.None) {return}
			defer h.batch_destroy(&initial)
			for step in 0 ..< 100 {
				before := hl.cursor
				pending, problem := h.catch_up(&hl, &doc)
				if !testing.expect_value(t, problem, h.Error.None) {return}
				testing.expectf(t, hl.cursor >= min(before + budget, 87),
					"%v budget %d from %d step %d fell short (%d -> %d)", lang, budget, first, step, before, hl.cursor)
				if !pending {break}
			}
			testing.expect_value(t, hl.cursor, uint(87))
			exact, retry_err := h.tokens_for_lines(&hl, &doc, first, first+1)
			if !testing.expect_value(t, retry_err, h.Error.None) {return}
			defer h.batch_destroy(&exact)
			testing.expectf(t, !exact.approximate, "%v budget %d row %d stayed approximate after drain", lang, budget, first)
		}
	}
}
