package main

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import doc "../../odin/document"
import vim "../../odin/vim"

as_hex :: proc(s: string) -> string {
	return string(hex.encode(transmute([]u8)s, context.temp_allocator))
}

decode :: proc(s: string) -> string {
	data, err := hex.decode(transmute([]u8)s, context.temp_allocator)
	assert(err == nil)
	return string(data)
}

step :: proc(c: ^vim.Controller, row: string) {
	f := strings.split(row, ",", context.temp_allocator)
	assert(len(f) == 6)
	n: [4]uint
	for part, i in f[:4] {
		v, ok := strconv.parse_uint(part)
		assert(ok)
		n[i] = uint(v)
	}
	d: doc.Document
	de := doc.document_init(&d, decode(f[5]))
	assert(de == .None)
	defer doc.document_destroy(&d)
	consumed: bool
	e: vim.Effect
	err: vim.Error
	switch n[0] {
	case 0:
		vim.controller_destroy(c)
		err = vim.controller_init(c)
	case 1:
		consumed, e, err = vim.handle_key(c, decode(f[4]), n[1] != 0, &d, {anchor = n[2], head = n[3]})
	case 2: vim.handle_escape(c)
	case 3: vim.on_document_boundary(c)
	case 4: vim.blur(c)
	case 5: vim.tap_mode(c)
	case: panic("unknown event")
	}
	assert(err == .None)
	s := vim.snapshot(c)
	fmt.printf("%d,%d,%s,%s,", int(consumed), int(s.mode), as_hex(s.label), as_hex(s.pending))
	if s.has_prompt {
		fmt.printf("%c%s", vim.prompt_prefix(s.prompt_kind), as_hex(s.prompt_text))
	} else {
		fmt.print("-")
	}
	fmt.printf(",%s,%d,%d,", as_hex(s.message) if s.has_message else "-", int(s.cursor_shape), int(vim.allows_text_input(c)))
	switch e.kind {
	case .None: fmt.println("none")
	case .Undo: fmt.println("undo")
	case .Redo: fmt.println("redo")
	case .Move: fmt.printf("move,%d,%d\n", e.selection.anchor, e.selection.head)
	case .Replace:
		fmt.printf("replace,%d,%d,%s,%d,%d\n", e.from, e.to, as_hex(e.insert), e.next_sel.anchor, e.next_sel.head)
	case .Ex_Command: fmt.printf("ex,%s,%s\n", as_hex(e.name), as_hex(e.args))
	}
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	c: vim.Controller
	init_err := vim.controller_init(&c)
	assert(init_err == .None)
	defer vim.controller_destroy(&c)
	for line in lines {
		if len(line) == 0 {continue}
		step(&c, line)
		free_all(context.temp_allocator)
	}
}
