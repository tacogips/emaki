#+test
package emaki_code_rows

import "base:runtime"
import "core:math/rand"
import "core:strings"
import "core:testing"
import "../document"

@(private = "file")
load :: proc(doc: ^document.Document, text: string) {
	document.document_destroy(doc)
	assert(document.document_init(doc, text) == .None)
}

@(private = "file")
right :: proc(doc: ^document.Document, line: int) -> u32 {
	return u32(1 + len(document.document_line_text(doc, uint(line))) % 5)
}

@(private = "file")
settle :: proc(ix: ^Index, doc: ^document.Document) {
	for {
		line, ok := next_pending(ix)
		if !ok {break}
		set(ix, line, right(doc, line))
	}
}

@(test)
index_splices_by_hand :: proc(t: ^testing.T) {
	Step :: struct {
		from, to: string,
		want:     Change,
	}
	steps := []Step {
		{"ab\ncd\nef", "ab\ncXd\nef", {true, 1, 2, 2}},
		{"ab\ncXd\nef", "ab\ncX\nd\nef", {true, 1, 2, 3}},
		{"ab\ncX\nd\nef", "ab\ncXd\nef", {true, 1, 3, 2}},
		{"ab\r\ncd", "abcd", {true, 0, 2, 1}},
		{"abcd", "", {true, 0, 1, 1}},
		{"a\nb", "a\nbc", {true, 1, 2, 2}},
		{"a\nb", "a\nb", {}},
	}
	doc: document.Document
	defer document.document_destroy(&doc)
	for step in steps {
		load(&doc, step.from)
		ix: Index
		if !testing.expect_value(t, init(&ix, &doc, context.allocator), Error.None) {return}
		defer destroy(&ix)
		settle(&ix, &doc)
		testing.expect_value(t, ix.pending, 0)
		old := int(document.document_line_count(&doc))
		load(&doc, step.to)
		got, err := sync(&ix, &doc)
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, got == step.want, "%q to %q: got %v want %v", step.from, step.to, got, step.want)
		lines := int(document.document_line_count(&doc))
		testing.expect_value(t, len(ix.rows), lines)
		if !got.changed {continue}
		testing.expect_value(t, ix.pending, got.new_end - got.first)
		for line in 0 ..< lines {
			if line >= got.first && line < got.new_end {
				testing.expect_value(t, ix.rows[line], u32(0))
			} else {
				testing.expect(t, ix.rows[line] != 0)
			}
		}
		// Lines after the change moved by the difference of the line counts.
		testing.expect_value(t, map_line(got, old - 1), old - 1 + got.new_end - got.old_end if old - 1 >= got.old_end else min(old - 1, max(got.new_end - 1, got.first)))
	}
}

@(test)
index_matches_a_rebuild :: proc(t: ^testing.T) {
	rand.reset(0x0c0de_0bad)
	pieces := []string{"a", "b c", "\n", "\r\n", "日本", "é", " ", "x\ny", ""}
	doc: document.Document
	defer document.document_destroy(&doc)
	load(&doc, "one\ntwo\r\nthree\n")
	ix: Index
	if !testing.expect_value(t, init(&ix, &doc, context.allocator), Error.None) {return}
	defer destroy(&ix)
	settle(&ix, &doc)
	for round in 0 ..< 10_000 {
		source := document.document_text(&doc)
		// Cut a scalar aligned range and put a random piece there.
		from := rand.int_max(len(source) + 1)
		for from > 0 && from < len(source) && source[from] & 0xC0 == 0x80 {from -= 1}
		to := min(len(source), from + rand.int_max(6))
		for to < len(source) && source[to] & 0xC0 == 0x80 {to += 1}
		next := strings.concatenate({source[:from], rand.choice(pieces), source[to:]}, context.temp_allocator)
		if len(next) > 200 {next = next[:0]}
		load(&doc, strings.clone(next, context.temp_allocator))
		change, err := sync(&ix, &doc)
		if !testing.expect_value(t, err, Error.None) {return}
		lines := int(document.document_line_count(&doc))
		if !testing.expect_value(t, len(ix.rows), lines) {return}
		for line in 0 ..< lines {
			value := ix.rows[line]
			inside := change.changed && line >= change.first && line < change.new_end
			if !testing.expectf(t, value == right(&doc, line) || value == 0 && inside, "round %d line %d: %d, want %d or a pending line of the change %v", round, line, value, right(&doc, line), change) {return}
		}
		settle(&ix, &doc)
		free_all(context.temp_allocator)
	}
}

@(test)
index_settles :: proc(t: ^testing.T) {
	doc: document.Document
	defer document.document_destroy(&doc)
	load(&doc, "a\nb\nc\nd\ne")
	ix: Index
	if !testing.expect_value(t, init(&ix, &doc, context.allocator), Error.None) {return}
	defer destroy(&ix)
	set(&ix, 2, 3) // a visible line measured first
	seen: [5]int
	for {
		line, ok := next_pending(&ix)
		if !ok {break}
		seen[line] += 1
		set(&ix, line, 1)
	}
	testing.expect_value(t, seen, [5]int{1, 1, 0, 1, 1})
	testing.expect_value(t, ix.pending, 0)
	testing.expect_value(t, count(&ix, 2), u32(3))
	reset(&ix)
	testing.expect_value(t, ix.pending, 5)
	testing.expect_value(t, count(&ix, 2), u32(1))
}

@(private = "file")
Fault :: struct {
	refuse: bool,
}

@(private = "file")
faulty :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Fault)(data)
	if f.refuse && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {return nil, .Out_Of_Memory}
	return runtime.default_allocator_proc(nil, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
index_keeps_its_state_without_memory :: proc(t: ^testing.T) {
	doc: document.Document
	defer document.document_destroy(&doc)
	load(&doc, "ab\ncd")
	f: Fault
	allocator := runtime.Allocator{faulty, &f}
	ix: Index
	if !testing.expect_value(t, init(&ix, &doc, allocator), Error.None) {return}
	defer destroy(&ix)
	settle(&ix, &doc)
	load(&doc, "ab\ncd\nef")
	before := ix
	f.refuse = true
	change, err := sync(&ix, &doc)
	testing.expect_value(t, err, Error.Out_Of_Memory)
	testing.expect_value(t, change, Change{})
	testing.expect(t, raw_data(ix.text) == raw_data(before.text) && len(ix.text) == len(before.text) && raw_data(ix.rows) == raw_data(before.rows) && len(ix.rows) == len(before.rows))
	testing.expect_value(t, ix.pending, before.pending)
	testing.expect_value(t, ix.cursor, before.cursor)
	f.refuse = false
	_, err = sync(&ix, &doc)
	testing.expect_value(t, err, Error.None)
	// A refused init leaves the index zero.
	other: Index
	f.refuse = true
	testing.expect_value(t, init(&other, &doc, allocator), Error.Out_Of_Memory)
	testing.expect(t, !other.ready && other.text == nil && other.rows == nil)
}
