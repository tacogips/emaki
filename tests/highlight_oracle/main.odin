package main

import "core:fmt"
import "core:os"
import "core:strings"
import d "../../odin/document"
import h "../../odin/highlight"

compare_file :: proc(path: string) {
	data, err := os.read_entire_file(path, context.allocator)
	assert(err == nil)
	defer delete(data)
	doc: d.Document
	doc_err := d.document_init(&doc, string(data))
	assert(doc_err == .None)
	defer d.document_destroy(&doc)

	lang := h.language_from_filename(path)
	state := h.start_state(lang)
	defer h.state_destroy(&state)
	highlighter: h.Highlighter
	init_err := h.highlighter_init(&highlighter, lang)
	assert(init_err == .None)
	defer h.highlighter_destroy(&highlighter)
	count := d.document_line_count(&doc)
	for start := uint(0); start < count; start += 17 {
		end := min(count, start + 17)
		batch, batch_err := h.tokens_for_lines(&highlighter, &doc, start, end)
		assert(batch_err == .None && !batch.approximate && batch.first == start)
		defer h.batch_destroy(&batch)
		assert(len(batch.offsets) == int(end - start) + 1)
		assert(batch.offsets[0] == 0 && batch.offsets[end - start] == uint(len(batch.tokens)))
		for line in start ..< end {
			local := line - start
			row := batch.tokens[batch.offsets[local]:batch.offsets[local + 1]]
			source := d.document_line_text(&doc, line)
			tokens, next, lex_err := h.tokenize_line(lang, source, state)
			assert(lex_err == .None && len(tokens) == len(row))
			defer h.tokens_destroy(&tokens)
			fmt.printf("%s %d", h.language_name(lang), line)
			for token, i in tokens {
				assert(token == row[i])
				fmt.printf(" %d:%d:%s", token.from, token.to, token.tag)
			}
			fmt.println()
			h.state_destroy(&state)
			state = next
		}
	}
}

main :: proc() {
	compare_edits()
	assert(len(os.args) > 1)
	for path in os.args[1:] {compare_file(path)}
}

compare_edits :: proc() {
	text := strings.repeat("let price = 100; // 円\n", 4300, context.temp_allocator)
	doc: d.Document
	doc_err := d.document_init(&doc, text)
	assert(doc_err == .None)
	defer d.document_destroy(&doc)
	hl: h.Highlighter
	init_err := h.highlighter_init(&hl, .Rust)
	assert(init_err == .None)
	defer h.highlighter_destroy(&hl)
	pos := d.document_line_col_to_offset(&doc, 10, 0)
	shift := strings.repeat("\n", 32, context.temp_allocator)
	edits := []d.Edit{{}, {pos, pos, "/*"}, {pos, pos + 2, ""}, {pos, pos, shift}, {pos, pos + 32, ""}}
	for edit, phase in edits {
		if phase != 0 {
			info := h.edit_prepare(&doc, edit)
			applied, edit_err := d.document_apply_edit(&doc, edit)
			assert(applied && edit_err == .None)
			invalidation := h.invalidate_after_edit(&hl, &doc, info)
			assert(invalidation == .None)
		}
		for attempt := 0; ; attempt += 1 {
			assert(attempt < 10)
			batch, err := h.tokens_for_lines(&hl, &doc, 4001, 4020)
			assert(err == .None)
			defer h.batch_destroy(&batch)
			if phase == 0 && attempt == 0 {assert(batch.approximate)}
			if batch.approximate {
				_, catch_err := h.catch_up(&hl, &doc)
				assert(catch_err == .None)
				continue
			}
			for i in 0 ..< 19 {
				fmt.printf("edit%d %d", phase, i + 4001)
				for token in batch.tokens[batch.offsets[i]:batch.offsets[i+1]] {
					fmt.printf(" %d:%d:%s", token.from, token.to, token.tag)
				}
				fmt.println()
			}
			break
		}
	}
}
