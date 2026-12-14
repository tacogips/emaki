// Package vim is the Vim modal controller: a pure reducer from keys to requested
// host effects. It ports crates/emaki-core/src/vim.rs and vim/motions.rs at
// 6937479 (formal model: proofs/Emaki/Vim.lean there, odin/vim/proofs/Vim.lean here).
//
// The controller never edits a document or a selection. handle_key reads a
// borrowed Document and the host selection and returns whether the key was
// consumed plus one Effect for the host to perform. It imports only
// ../document (Document, Selection, byte offsets) and has no editor, GUI, IO or
// verification dependency, so the editor can import it later.
//
// Offsets, lines, columns and counts are `uint` byte offsets or scalar counts,
// like Rust usize on this 64-bit target. Documents are valid UTF-8; every offset
// handed to or returned by the controller is a byte offset into that document.
//
// ---------------------------------------------------------------------------
// API for a Rust differential driver (one live VimController per case)
//
//   controller_init(&c, allocator) / controller_clone(&dst, &c, allocator) /
//   controller_destroy(&c)      new() / clone() / drop
//   mode, cursor_shape, allows_text_input, snapshot     read-only queries
//   mode_label, mode_cursor_shape, mode_allows_text_input, prompt_prefix,
//   clamp_normal_col                                    pure helpers
//   handle_escape, on_document_boundary, blur, tap_mode state-only events
//   handle_key(&c, key, ctrl, doc, sel) -> (consumed, effect, error)
//
// Errors: .Invalid_Input (key not UTF-8, or a selection endpoint past EOF or
// inside a scalar), .Overflow (a Replace effect that would grow the document past
// document.MAX_TEXT_LEN) and .Out_Of_Memory. On any error the key is reported as
// not consumed, the effect is None and ALL persistent state (including the
// message) is exactly as before the call. Rust has no equivalent; the error paths
// are outside differential comparison.
//
// Effect kinds: None, Move(selection), Replace(from, to, insert, next_sel), Undo,
// Redo, Ex_Command(name, args). Only the active payload is meaningful. Compare
// both endpoints of Move and next_sel in their directed order.
//
// Host contract for a differential trace: apply Move by setting the selection and
// Replace by one recorded input-type edit with next_sel as the explicit selection,
// then floor both selection endpoints independently with
// document_clamp_char_boundary against the resulting document (a charwise paste
// cursor is the last inserted BYTE and may be mid-scalar). Undo/Redo go to host
// history; Ex_Command is returned to the caller. Never infer typing from an
// unconsumed key: Insert/Replace mode and Ctrl keys return consumed = false.
//
// Ownership: the caller owns the Controller and the Document. Strings in a
// Snapshot or Effect are borrowed from controller storage and expire on the next
// handle_key / state event / destroy. Copy them first. The allocator given to
// controller_init must outlive the controller; never shallow-copy a live
// controller (use controller_clone). A zeroed Controller is uninitialized.
package vim

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "../document"

#assert(size_of(uint) == 8, "vim assumes 64-bit uint (Rust usize)")

// Largest count the controller will hold (Rust `.min(10_000)`).
COUNT_MAX :: uint(10_000)

Mode :: enum u8 {
	Normal,
	Insert,
	Replace,
	Visual,
	Visual_Line,
	Operator_Pending,
}

Cursor_Shape :: enum u8 {
	Bar,
	Block,
	Underline,
}

Prompt_Kind :: enum u8 {
	Ex,
	Search_Forward,
	Search_Backward,
}

Error :: enum u8 {
	None,
	Invalid_Input,
	Overflow,
	Out_Of_Memory,
}

Effect_Kind :: enum u8 {
	None,
	Move,
	Replace,
	Undo,
	Redo,
	Ex_Command,
}

// Effect is the tagged request to the host. `selection` is the Move payload;
// from/to/insert/next_sel the Replace payload; name/args the Ex_Command payload.
Effect :: struct {
	kind:      Effect_Kind,
	selection: document.Selection,
	from:      uint,
	to:        uint,
	insert:    string,
	next_sel:  document.Selection,
	name:      string,
	args:      string,
}

// Snapshot is a borrowed view of the visible controller state (Rust VimSnapshot).
Snapshot :: struct {
	mode:         Mode,
	label:        string,
	pending:      string,
	has_prompt:   bool,
	prompt_kind:  Prompt_Kind,
	prompt_text:  string,
	has_message:  bool,
	message:      string,
	cursor_shape: Cursor_Shape,
}

// Controller state. Fields are readable by tests and the Quint replay driver;
// mutate only through the procedures. Invariants: prompt_buf is empty while no
// prompt is active; count is 0 (absent) or in 1..=COUNT_MAX; pending holds ASCII
// digits and the prefix letters g/d/c/y.
Controller :: struct {
	mode:          Mode,
	pending:       [dynamic]u8,
	count:         uint, // 0 = absent
	prompt_active: bool,
	prompt_kind:   Prompt_Kind,
	prompt_buf:    [dynamic]u8,
	has_message:   bool,
	message:       [dynamic]u8,
	has_anchor:    bool,
	anchor:        uint, // raw visual anchor, may be stale after a host edit
	register:      [dynamic]u8,
	linewise:      bool,
	has_search:    bool,
	search_kind:   Prompt_Kind,
	search:        [dynamic]u8,
	scratch:       [dynamic]u8, // backing store of the last effect's strings
	allocator:     runtime.Allocator,
	ready:         bool,
}

// ---------------------------------------------------------------------------
// Pure helpers

mode_label :: proc(m: Mode) -> string {
	switch m {
	case .Normal:
		return "NORMAL"
	case .Insert:
		return "INSERT"
	case .Replace:
		return "REPLACE"
	case .Visual:
		return "VISUAL"
	case .Visual_Line:
		return "V-LINE"
	case .Operator_Pending:
		return "OP-PENDING"
	}
	return ""
}

mode_cursor_shape :: proc(m: Mode) -> Cursor_Shape {
	switch m {
	case .Insert:
		return .Bar
	case .Replace, .Operator_Pending:
		return .Underline
	case .Normal, .Visual, .Visual_Line:
		return .Block
	}
	return .Block
}

mode_allows_text_input :: proc(m: Mode) -> bool {
	return m == .Insert || m == .Replace
}

// prompt_prefix is the character shown before the prompt buffer.
prompt_prefix :: proc(kind: Prompt_Kind) -> rune {
	switch kind {
	case .Ex:
		return ':'
	case .Search_Forward:
		return '/'
	case .Search_Backward:
		return '?'
	}
	return ':'
}

// ---------------------------------------------------------------------------
// Lifetime

controller_init :: proc(c: ^Controller, allocator := context.allocator) -> Error {
	ensure(!c.ready, "controller already initialized; call controller_destroy first")
	c^ = {}
	c.allocator = allocator
	c.mode = .Normal
	c.pending = make([dynamic]u8, 0, 0, allocator)
	c.prompt_buf = make([dynamic]u8, 0, 0, allocator)
	c.message = make([dynamic]u8, 0, 0, allocator)
	c.register = make([dynamic]u8, 0, 0, allocator)
	c.search = make([dynamic]u8, 0, 0, allocator)
	c.scratch = make([dynamic]u8, 0, 0, allocator)
	c.ready = true
	return .None
}

controller_destroy :: proc(c: ^Controller) {
	release_buffers(c)
	c^ = {}
}

// controller_clone deep-copies every persistent field (optional values, anchor
// and linewise flag included) into a fresh destination. The effect scratch is not
// copied. On failure dst stays zeroed and nothing leaks.
controller_clone :: proc(dst: ^Controller, src: ^Controller, allocator := context.allocator) -> Error {
	ensure(dst != src, "cannot clone a controller onto itself")
	check_ready(src)
	ensure(!dst.ready, "destination controller already initialized; call controller_destroy first")
	out: Controller
	out.allocator = allocator
	out.mode = src.mode
	out.count = src.count
	out.prompt_active = src.prompt_active
	out.prompt_kind = src.prompt_kind
	out.has_message = src.has_message
	out.has_anchor = src.has_anchor
	out.anchor = src.anchor
	out.linewise = src.linewise
	out.has_search = src.has_search
	out.search_kind = src.search_kind
	err: Error
	out.pending, err = buf_from_bytes(src.pending[:], allocator)
	if err == .None {
		out.prompt_buf, err = buf_from_bytes(src.prompt_buf[:], allocator)
	}
	if err == .None {
		out.message, err = buf_from_bytes(src.message[:], allocator)
	}
	if err == .None {
		out.register, err = buf_from_bytes(src.register[:], allocator)
	}
	if err == .None {
		out.search, err = buf_from_bytes(src.search[:], allocator)
	}
	if err == .None {
		out.scratch, err = buf_from_bytes(nil, allocator)
	}
	if err != .None {
		release_buffers(&out)
		return err
	}
	out.ready = true
	dst^ = out
	return .None
}

@(private)
release_buffers :: proc(c: ^Controller) {
	delete(c.pending)
	delete(c.prompt_buf)
	delete(c.message)
	delete(c.register)
	delete(c.search)
	delete(c.scratch)
}

@(private)
check_ready :: proc(c: ^Controller) {
	assert(c.ready, "Controller used before controller_init")
}

// ---------------------------------------------------------------------------
// Queries

mode :: proc(c: ^Controller) -> Mode {
	check_ready(c)
	return c.mode
}

cursor_shape :: proc(c: ^Controller) -> Cursor_Shape {
	check_ready(c)
	return mode_cursor_shape(c.mode)
}

// allows_text_input: no prompt is open and the mode lets typing through.
allows_text_input :: proc(c: ^Controller) -> bool {
	check_ready(c)
	return !c.prompt_active && mode_allows_text_input(c.mode)
}

snapshot :: proc(c: ^Controller) -> Snapshot {
	check_ready(c)
	return Snapshot {
		mode = c.mode,
		label = mode_label(c.mode),
		pending = string(c.pending[:]),
		has_prompt = c.prompt_active,
		prompt_kind = c.prompt_kind,
		prompt_text = string(c.prompt_buf[:]),
		has_message = c.has_message,
		message = string(c.message[:]),
		cursor_shape = mode_cursor_shape(c.mode),
	}
}

// ---------------------------------------------------------------------------
// State-only events

// handle_escape resets mode, pending, count, prompt and the visual anchor. The
// message, register and last search survive (Emaki.Vim.escape_returns_normal).
handle_escape :: proc(c: ^Controller) {
	check_ready(c)
	c.mode = .Normal
	clear(&c.pending)
	c.count = 0
	close_prompt(c)
	c.has_anchor = false
	c.anchor = 0
}

// on_document_boundary is handle_escape plus clearing the message.
on_document_boundary :: proc(c: ^Controller) {
	handle_escape(c)
	clear_message(c)
}

// blur clears pending and count and leaves operator-pending; prompt and anchor stay.
blur :: proc(c: ^Controller) {
	check_ready(c)
	if c.mode == .Operator_Pending {
		c.mode = .Normal
	}
	clear(&c.pending)
	c.count = 0
}

// tap_mode toggles Normal <-> Insert (any non-Insert mode enters Insert); no-op
// while a prompt is open.
tap_mode :: proc(c: ^Controller) {
	check_ready(c)
	if c.prompt_active {
		return
	}
	next := Mode.Insert
	if c.mode == .Insert {
		next = .Normal
	}
	handle_escape(c)
	c.mode = next
}

// ---------------------------------------------------------------------------
// Key handling

// handle_key reduces one key press. `key` is a GPUI-style key string ("escape",
// "enter", "backspace", "h", or one scalar). Returns (consumed, effect, error);
// see the package comment for error and host contracts.
handle_key :: proc(
	c: ^Controller,
	key: string,
	ctrl: bool,
	doc: ^document.Document,
	sel: document.Selection,
) -> (
	consumed: bool,
	eff: Effect,
	err: Error,
) {
	check_ready(c)
	if !utf8.valid_string(key) {
		return false, {}, .Invalid_Input
	}
	if !is_boundary_offset(doc, sel.anchor) || !is_boundary_offset(doc, sel.head) {
		return false, {}, .Invalid_Input
	}

	if key == "escape" || (ctrl && key == "[") {
		was_insert := c.mode == .Insert
		handle_escape(c)
		if was_insert {
			line, col := document.document_offset_to_line_col(doc, sel.head)
			line_len := scalar_count(document.document_line_text(doc, line))
			next_col := clamp_normal_col(sat_sub(col, 1), line_len)
			return true, move_to(document.document_line_col_to_offset(doc, line, next_col)), .None
		}
		return true, move_to(sel.head), .None
	}

	if c.prompt_active {
		return handle_prompt_key(c, key, ctrl, doc, sel)
	}

	if c.mode == .Insert || c.mode == .Replace {
		return false, {}, .None
	}

	// Command dispatch clears the message first; restore it if the call fails.
	old_message := c.message
	old_has := c.has_message
	c.message = make([dynamic]u8, 0, 0, c.allocator)
	c.has_message = false
	consumed, eff, err = dispatch_command(c, key, ctrl, doc, sel)
	if err != .None {
		delete(c.message)
		c.message = old_message
		c.has_message = old_has
		return false, {}, err
	}
	delete(old_message)
	return consumed, eff, .None
}

@(private)
is_boundary_offset :: proc(doc: ^document.Document, off: uint) -> bool {
	return off <= document.document_len(doc) && document.document_clamp_char_boundary(doc, off) == off
}

@(private)
move_to :: proc(pos: uint) -> Effect {
	return Effect{kind = .Move, selection = document.Selection{pos, pos}}
}

// move_effect extends from the stored visual anchor when present.
@(private)
move_effect :: proc(c: ^Controller, target: uint) -> Effect {
	if c.has_anchor {
		return Effect{kind = .Move, selection = document.Selection{c.anchor, target}}
	}
	return move_to(target)
}

@(private)
clear_prefix :: proc(c: ^Controller) {
	clear(&c.pending)
	c.count = 0
}

@(private)
clear_message :: proc(c: ^Controller) {
	buf_reset(&c.message, c.allocator)
	c.has_message = false
}

@(private)
close_prompt :: proc(c: ^Controller) {
	buf_reset(&c.prompt_buf, c.allocator)
	c.prompt_active = false
	c.prompt_kind = .Ex
}

// ---------------------------------------------------------------------------
// Buffer helpers (all fallible allocation goes through these)

@(private)
buf_reset :: proc(b: ^[dynamic]u8, allocator: runtime.Allocator) {
	if cap(b^) > 0 {
		delete(b^)
		b^ = make([dynamic]u8, 0, 0, allocator)
	} else {
		clear(b)
	}
}

@(private)
buf_from_bytes :: proc(src: []u8, allocator: runtime.Allocator) -> (buf: [dynamic]u8, err: Error) {
	out, merr := make([dynamic]u8, 0, len(src), allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	append(&out, ..src)
	return out, .None
}

@(private)
buf_from_string :: proc(src: string, allocator: runtime.Allocator) -> (buf: [dynamic]u8, err: Error) {
	return buf_from_bytes(transmute([]u8)src, allocator)
}

// buf_reserve makes room for `extra` more bytes so later appends cannot fail.
@(private)
buf_reserve :: proc(b: ^[dynamic]u8, extra: int) -> Error {
	if extra < 0 || len(b^) > max(int) - extra {
		return .Overflow
	}
	if reserve(b, len(b^) + extra) != nil {
		return .Out_Of_Memory
	}
	return .None
}

// buf_replace commits a staged buffer, releasing the old one.
@(private)
buf_replace :: proc(dst: ^[dynamic]u8, staged: [dynamic]u8) {
	delete(dst^)
	dst^ = staged
}

@(private)
set_message :: proc(c: ^Controller, staged: [dynamic]u8) {
	buf_replace(&c.message, staged)
	c.has_message = true
}

@(private)
append_text :: proc(b: ^[dynamic]u8, s: string) {
	append(b, ..transmute([]u8)s)
}

@(private)
append_uint :: proc(b: ^[dynamic]u8, v: uint) {
	digits: [20]u8
	n := 0
	rest := v
	for {
		digits[n] = u8('0' + rest % 10)
		n += 1
		rest /= 10
		if rest == 0 {
			break
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		append(b, digits[i])
	}
}

@(private)
build_not_found_message :: proc(query: string, allocator: runtime.Allocator) -> (buf: [dynamic]u8, err: Error) {
	prefix := "Pattern not found: "
	if len(query) > max(int) - len(prefix) {
		return nil, .Overflow
	}
	out, merr := make([dynamic]u8, 0, len(prefix) + len(query), allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	append_text(&out, prefix)
	append_text(&out, query)
	return out, .None
}

@(private)
build_yank_message :: proc(lines: uint, allocator: runtime.Allocator) -> (buf: [dynamic]u8, err: Error) {
	out, merr := make([dynamic]u8, 0, 48, allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	append_uint(&out, lines)
	append_text(&out, " line(s) yanked")
	return out, .None
}

// ---------------------------------------------------------------------------
// Prompt keys

@(private)
handle_prompt_key :: proc(
	c: ^Controller,
	key: string,
	ctrl: bool,
	doc: ^document.Document,
	sel: document.Selection,
) -> (
	consumed: bool,
	eff: Effect,
	err: Error,
) {
	if key == "enter" {
		submitted, serr := submit_prompt(c, doc, sel)
		if serr != .None {
			return false, {}, serr
		}
		return true, submitted, .None
	}
	if key == "backspace" {
		if len(c.prompt_buf) == 0 {
			close_prompt(c) // an empty backspace closes the prompt
			return true, {}, .None
		}
		_, width := utf8.decode_last_rune_in_string(string(c.prompt_buf[:]))
		resize(&c.prompt_buf, len(c.prompt_buf) - width)
		return true, {}, .None
	}
	if !ctrl && utf8.rune_count_in_string(key) == 1 {
		rerr := buf_reserve(&c.prompt_buf, len(key))
		if rerr != .None {
			return false, {}, rerr
		}
		append_text(&c.prompt_buf, key)
		return true, {}, .None
	}
	return true, {}, .None
}

// finish_prompt closes the prompt and keeps its buffer alive as the effect
// scratch, so Ex name/args slices stay valid until the next call.
@(private)
finish_prompt :: proc(c: ^Controller) {
	delete(c.scratch)
	c.scratch = c.prompt_buf
	c.prompt_buf = make([dynamic]u8, 0, 0, c.allocator)
	c.prompt_active = false
	c.prompt_kind = .Ex
}

@(private)
submit_prompt :: proc(c: ^Controller, doc: ^document.Document, sel: document.Selection) -> (eff: Effect, err: Error) {
	kind := c.prompt_kind
	text := string(c.prompt_buf[:])
	switch kind {
	case .Ex:
		trimmed := trim_white_space(text)
		if line_num, ok := parse_usize(trimmed); ok {
			target := min(sat_sub(line_num, 1), document.document_line_count(doc) - 1)
			dest := document.document_line_col_to_offset(doc, target, 0)
			finish_prompt(c)
			return move_to(dest), .None
		}
		if trimmed == "noh" || trimmed == "nohlsearch" {
			buf_reset(&c.search, c.allocator)
			c.has_search = false
			c.search_kind = .Ex
			finish_prompt(c)
			return {}, .None
		}
		name, args := split_ex_command(trimmed)
		finish_prompt(c)
		if len(name) == 0 {
			return {}, .None
		}
		return Effect{kind = .Ex_Command, name = name, args = args}, .None
	case .Search_Forward, .Search_Backward:
		saved, serr := buf_from_string(text, c.allocator)
		if serr != .None {
			return {}, serr
		}
		found_eff, msg, has_msg, rerr := search_staged(c, kind, text, doc, sel.head)
		if rerr != .None {
			delete(saved)
			return {}, rerr
		}
		buf_replace(&c.search, saved)
		c.has_search = true
		c.search_kind = kind
		if has_msg {
			set_message(c, msg)
		}
		finish_prompt(c)
		return found_eff, .None
	}
	return {}, .None
}

// search_staged runs a search without touching controller state. On a miss it
// stages the "Pattern not found" message; the caller commits or deletes it.
@(private)
search_staged :: proc(
	c: ^Controller,
	kind: Prompt_Kind,
	query: string,
	doc: ^document.Document,
	head: uint,
) -> (
	eff: Effect,
	msg: [dynamic]u8,
	has_msg: bool,
	err: Error,
) {
	if len(query) == 0 {
		return {}, nil, false, .None
	}
	pos, found := search_find(document.document_text(doc), kind, head, query)
	if found {
		return move_to(pos), nil, false, .None
	}
	built, berr := build_not_found_message(query, c.allocator)
	if berr != .None {
		return {}, nil, false, berr
	}
	return {}, built, true, .None
}

// search_find: forward searches the suffix from the next scalar boundary and then
// the prefix; backward searches the prefix before the head (rfind) and then the
// suffix from the head. A match never spans the split point.
search_find :: proc(text: string, kind: Prompt_Kind, head: uint, query: string) -> (pos: uint, found: bool) {
	if len(query) == 0 {
		return 0, false
	}
	at := int(floor_boundary(text, head))
	switch kind {
	case .Search_Forward:
		start := at
		if start < len(text) {
			start += 1
			for start < len(text) && is_cont_byte(text[start]) {
				start += 1
			}
		}
		idx := strings.index(text[start:], query)
		if idx >= 0 {
			return uint(start + idx), true
		}
		idx = strings.index(text[:start], query)
		if idx >= 0 {
			return uint(idx), true
		}
	case .Search_Backward:
		idx := strings.last_index(text[:at], query)
		if idx >= 0 {
			return uint(idx), true
		}
		idx = strings.last_index(text[at:], query)
		if idx >= 0 {
			return uint(at + idx), true
		}
	case .Ex:
	}
	return 0, false
}

// ---------------------------------------------------------------------------
// Command dispatch

@(private)
dispatch_command :: proc(
	c: ^Controller,
	key: string,
	ctrl: bool,
	doc: ^document.Document,
	sel: document.Selection,
) -> (
	consumed: bool,
	eff: Effect,
	err: Error,
) {
	if ctrl {
		if key == "r" && c.mode == .Normal {
			clear_prefix(c)
			return true, Effect{kind = .Redo}, .None
		}
		return false, {}, .None
	}

	// Count digits: 1-9 start a count, 0 continues one.
	if len(key) == 1 && key[0] >= '0' && key[0] <= '9' && (key[0] != '0' || c.count != 0) {
		rerr := buf_reserve(&c.pending, 1)
		if rerr != .None {
			return false, {}, rerr
		}
		digit := uint(key[0] - '0')
		c.count = min(COUNT_MAX, c.count * 10 + digit) // count <= COUNT_MAX: no overflow
		append(&c.pending, key[0])
		return true, {}, .None
	}

	count := c.count
	if count == 0 {
		count = 1
	}
	head := sel.head

	// Operator-pending: the last pending byte is the operator.
	if c.mode == .Operator_Pending {
		op := u8('d')
		if len(c.pending) > 0 {
			op = c.pending[len(c.pending) - 1]
		}
		if len(key) == 1 && key[0] == op {
			line_eff, lerr := apply_line_operator(c, op, count, doc, head)
			if lerr != .None {
				return false, {}, lerr
			}
			return true, line_eff, .None
		}
		if key == "$" || key == "w" {
			target := motion_target(key, count, doc, head)
			from := min(head, target)
			to := max(head, target)
			reg, valid, serr := range_stage(c, from, to, doc)
			if serr != .None {
				return false, {}, serr
			}
			c.mode = .Normal
			clear_prefix(c)
			if !valid {
				return true, {}, .None
			}
			return true, range_commit(c, op, from, to, reg), .None
		}
		c.mode = .Normal
		clear_prefix(c)
		return true, {}, .None
	}

	// Pending g prefix.
	if len(c.pending) > 0 && c.pending[len(c.pending) - 1] == 'g' {
		clear_prefix(c)
		if key == "g" {
			target_line := min(sat_sub(count, 1), document.document_line_count(doc) - 1)
			pos := document.document_line_col_to_offset(doc, target_line, 0)
			return true, move_effect(c, pos), .None
		}
		return true, {}, .None
	}

	// Visual operators.
	if c.mode == .Visual || c.mode == .Visual_Line {
		switch key {
		case "d", "x", "c", "y":
			op := key[0]
			if key == "x" {
				op = 'd'
			}
			from, to: uint
			if c.mode == .Visual_Line {
				start_line := document.document_line_at_offset(doc, document.selection_from(sel))
				end_line := document.document_line_at_offset(doc, document.selection_to(sel))
				r_start := document.document_line_range(doc, start_line)
				r_end := document.document_line_range(doc, end_line)
				from = r_start.from
				to = min(r_end.to + 1, document.document_len(doc))
			} else {
				from = document.selection_from(sel)
				to = min(document.document_next_char_boundary(doc, document.selection_to(sel)), document.document_len(doc))
			}
			reg, valid, serr := range_stage(c, from, to, doc)
			if serr != .None {
				return false, {}, serr
			}
			c.mode = .Normal
			c.has_anchor = false
			c.anchor = 0
			clear_prefix(c)
			if !valid {
				return true, {}, .None
			}
			return true, range_commit(c, op, from, to, reg), .None
		}
	}

	return dispatch_ordinary(c, key, count, doc, sel)
}

@(private)
dispatch_ordinary :: proc(
	c: ^Controller,
	key: string,
	count: uint,
	doc: ^document.Document,
	sel: document.Selection,
) -> (
	consumed: bool,
	eff: Effect,
	err: Error,
) {
	head := sel.head
	switch key {
	case "h", "j", "k", "l", "0", "^", "$", "w", "b", "e", "G":
		clear_prefix(c)
		return true, move_effect(c, motion_target(key, count, doc, head)), .None
	case "g":
		rerr := buf_reserve(&c.pending, 1)
		if rerr != .None {
			return false, {}, rerr
		}
		c.count = 0
		append(&c.pending, 'g')
		return true, {}, .None
	case "d", "c", "y":
		rerr := buf_reserve(&c.pending, 1)
		if rerr != .None {
			return false, {}, rerr
		}
		c.count = 0
		c.mode = .Operator_Pending
		append(&c.pending, key[0])
		return true, {}, .None
	case "i":
		clear_prefix(c)
		c.mode = .Insert
		return true, move_to(head), .None
	case "a":
		clear_prefix(c)
		c.mode = .Insert
		line := document.document_line_at_offset(doc, head)
		end := document.document_line_range(doc, line).to
		next := head
		if head < end {
			next = document.document_next_char_boundary(doc, head)
		}
		return true, move_to(next), .None
	case "I":
		clear_prefix(c)
		c.mode = .Insert
		line := document.document_line_at_offset(doc, head)
		return true, move_to(indent_offset(doc, line)), .None
	case "A":
		clear_prefix(c)
		c.mode = .Insert
		line := document.document_line_at_offset(doc, head)
		return true, move_to(document.document_line_range(doc, line).to), .None
	case "o":
		line := document.document_line_at_offset(doc, head)
		end := document.document_line_range(doc, line).to
		if !growth_fits(document.document_len(doc), end, end, 1, document.MAX_TEXT_LEN) {
			return false, {}, .Overflow
		}
		clear_prefix(c)
		c.mode = .Insert
		return true, Effect{kind = .Replace, from = end, to = end, insert = "\n", next_sel = document.Selection{end + 1, end + 1}}, .None
	case "O":
		line := document.document_line_at_offset(doc, head)
		start := document.document_line_range(doc, line).from
		if !growth_fits(document.document_len(doc), start, start, 1, document.MAX_TEXT_LEN) {
			return false, {}, .Overflow
		}
		clear_prefix(c)
		c.mode = .Insert
		return true, Effect{kind = .Replace, from = start, to = start, insert = "\n", next_sel = document.Selection{start, start}}, .None
	case "v":
		clear_prefix(c)
		if c.mode == .Visual {
			handle_escape(c)
			return true, move_to(head), .None
		}
		c.mode = .Visual
		c.has_anchor = true
		c.anchor = head
		return true, Effect{kind = .Move, selection = document.Selection{head, head}}, .None
	case "V":
		clear_prefix(c)
		if c.mode == .Visual_Line {
			handle_escape(c)
			return true, move_to(head), .None
		}
		c.mode = .Visual_Line
		c.has_anchor = true
		c.anchor = head
		line := document.document_line_at_offset(doc, head)
		r := document.document_line_range(doc, line)
		return true, Effect{kind = .Move, selection = document.Selection{r.from, r.to}}, .None
	case "x":
		line := document.document_line_at_offset(doc, head)
		r := document.document_line_range(doc, line)
		if head < r.to {
			next := document.document_next_char_boundary(doc, head)
			reg, serr := buf_from_string(document.document_text(doc)[int(head):int(next)], c.allocator)
			if serr != .None {
				return false, {}, serr
			}
			clear_prefix(c)
			buf_replace(&c.register, reg)
			c.linewise = false
			return true, Effect{kind = .Replace, from = head, to = next, next_sel = document.Selection{head, head}}, .None
		}
		clear_prefix(c)
		return true, {}, .None
	case "p":
		return paste(c, doc, head)
	case "u":
		clear_prefix(c)
		return true, Effect{kind = .Undo}, .None
	case ":":
		return open_prompt(c, .Ex)
	case "/":
		return open_prompt(c, .Search_Forward)
	case "?":
		return open_prompt(c, .Search_Backward)
	case "n", "N":
		if !c.has_search {
			clear_prefix(c)
			return true, {}, .None
		}
		kind := c.search_kind
		if key == "N" {
			// Rust: SearchForward -> SearchBackward, anything else -> SearchForward.
			if c.search_kind == .Search_Forward {
				kind = .Search_Backward
			} else {
				kind = .Search_Forward
			}
		}
		found_eff, msg, has_msg, serr := search_staged(c, kind, string(c.search[:]), doc, head)
		if serr != .None {
			return false, {}, serr
		}
		clear_prefix(c)
		if has_msg {
			set_message(c, msg)
		}
		return true, found_eff, .None
	}
	clear_prefix(c)
	return true, {}, .None
}

@(private)
open_prompt :: proc(c: ^Controller, kind: Prompt_Kind) -> (consumed: bool, eff: Effect, err: Error) {
	clear_prefix(c)
	c.prompt_active = true
	c.prompt_kind = kind
	return true, {}, .None
}

@(private)
paste :: proc(c: ^Controller, doc: ^document.Document, head: uint) -> (consumed: bool, eff: Effect, err: Error) {
	if len(c.register) == 0 {
		clear_prefix(c)
		return true, {}, .None
	}
	n := document.document_len(doc)
	line := document.document_line_at_offset(doc, head)
	end := document.document_line_range(doc, line).to
	if c.linewise {
		reg := string(c.register[:])
		trimmed := reg
		for len(trimmed) > 0 && trimmed[len(trimmed) - 1] == '\n' {
			trimmed = trimmed[:len(trimmed) - 1]
		}
		if !growth_fits(n, end, end, uint(len(trimmed)) + 1, document.MAX_TEXT_LEN) {
			return false, {}, .Overflow
		}
		clear(&c.scratch)
		rerr := buf_reserve(&c.scratch, 1 + len(trimmed))
		if rerr != .None {
			return false, {}, rerr
		}
		append(&c.scratch, '\n')
		append_text(&c.scratch, trimmed)
		clear_prefix(c)
		return true, Effect{kind = .Replace, from = end, to = end, insert = string(c.scratch[:]), next_sel = document.Selection{end + 1, end + 1}}, .None
	}
	at := head
	if head < end {
		at = document.document_next_char_boundary(doc, head)
	}
	if !growth_fits(n, at, at, uint(len(c.register)), document.MAX_TEXT_LEN) {
		return false, {}, .Overflow
	}
	clear_prefix(c)
	after := at + uint(len(c.register))
	cursor := max(sat_sub(after, 1), at)
	return true, Effect{kind = .Replace, from = at, to = at, insert = string(c.register[:]), next_sel = document.Selection{cursor, cursor}}, .None
}

// ---------------------------------------------------------------------------
// Operators

// apply_line_operator is dd / cc / yy with an optional count. The register holds
// the row text without the outer LF (linewise). It stages every allocation before
// changing state.
@(private)
apply_line_operator :: proc(
	c: ^Controller,
	op: u8,
	count: uint,
	doc: ^document.Document,
	head: uint,
) -> (
	eff: Effect,
	err: Error,
) {
	start_line := document.document_line_at_offset(doc, head)
	last_line := document.document_line_count(doc) - 1
	end_line := min(sat_add(start_line, sat_sub(count, 1)), last_line)
	r_start := document.document_line_range(doc, start_line)
	r_end := document.document_line_range(doc, end_line)
	from := r_start.from
	to: uint
	if end_line < last_line {
		to = r_end.to + 1
	} else {
		if start_line > 0 {
			from -= 1
		}
		to = r_end.to
	}
	if op == 'c' {
		from = r_start.from
		to = r_end.to
	}
	reg, rerr := buf_from_string(document.document_text(doc)[int(r_start.from):int(r_end.to)], c.allocator)
	if rerr != .None {
		return {}, rerr
	}
	msg: [dynamic]u8
	if op == 'y' {
		built, merr := build_yank_message(end_line - start_line + 1, c.allocator)
		if merr != .None {
			delete(reg)
			return {}, merr
		}
		msg = built
	}
	c.mode = .Normal
	clear_prefix(c)
	if op == 'c' {
		c.mode = .Insert
	}
	buf_replace(&c.register, reg)
	c.linewise = true
	if op == 'y' {
		set_message(c, msg)
		return {}, .None
	}
	return Effect{kind = .Replace, from = from, to = to, next_sel = document.Selection{from, from}}, .None
}

// range_stage copies the register span for a characterwise operator. valid is
// false (and nothing is allocated) for an empty, unordered or out-of-range span.
@(private)
range_stage :: proc(c: ^Controller, from, to: uint, doc: ^document.Document) -> (reg: [dynamic]u8, valid: bool, err: Error) {
	if from >= to || to > document.document_len(doc) {
		return nil, false, .None
	}
	staged, serr := buf_from_string(document.document_text(doc)[int(from):int(to)], c.allocator)
	if serr != .None {
		return nil, false, serr
	}
	return staged, true, .None
}

// range_commit installs a staged register and builds the d/c/y effect.
@(private)
range_commit :: proc(c: ^Controller, op: u8, from, to: uint, reg: [dynamic]u8) -> Effect {
	buf_replace(&c.register, reg)
	c.linewise = false
	if op == 'y' {
		return move_to(from)
	}
	if op == 'c' {
		c.mode = .Insert
	}
	return Effect{kind = .Replace, from = from, to = to, next_sel = document.Selection{from, from}}
}

// ---------------------------------------------------------------------------
// Row and word motions

// indent_offset is the byte offset after the leading White_Space scalars of a row
// (the row end when the row is blank).
@(private)
indent_offset :: proc(doc: ^document.Document, line: uint) -> uint {
	r := document.document_line_range(doc, line)
	row := document.document_text(doc)[int(r.from):int(r.to)]
	pos := 0
	for pos < len(row) {
		ru, width := utf8.decode_rune_in_string(row[pos:])
		if is_white_space(ru) {
			pos += width
		} else {
			break
		}
	}
	return r.from + uint(pos)
}

// motion_target maps a motion key and count to a target offset from `head`
// (a scalar boundary of doc). Vertical motions keep the scalar column of the
// head, clamped to the destination row; no preferred column is remembered.
@(private)
motion_target :: proc(key: string, count: uint, doc: ^document.Document, head: uint) -> uint {
	line, col := document.document_offset_to_line_col(doc, head)
	switch key {
	case "h":
		return document.document_line_col_to_offset(doc, line, sat_sub(col, count))
	case "l":
		length := scalar_count(document.document_line_text(doc, line))
		return document.document_line_col_to_offset(doc, line, clamp_normal_col(sat_add(col, count), length))
	case "j":
		next_line := min(sat_add(line, count), document.document_line_count(doc) - 1)
		length := scalar_count(document.document_line_text(doc, next_line))
		return document.document_line_col_to_offset(doc, next_line, clamp_normal_col(col, length))
	case "k":
		next_line := sat_sub(line, count)
		length := scalar_count(document.document_line_text(doc, next_line))
		return document.document_line_col_to_offset(doc, next_line, clamp_normal_col(col, length))
	case "0":
		return document.document_line_col_to_offset(doc, line, 0)
	case "^":
		return indent_offset(doc, line)
	case "$":
		length := scalar_count(document.document_line_text(doc, line))
		return document.document_line_col_to_offset(doc, line, clamp_normal_col(length, length))
	case "G":
		return document.document_line_col_to_offset(doc, document.document_line_count(doc) - 1, 0)
	case "w":
		return repeat_word_motion(document.document_text(doc), head, count, next_word_start)
	case "b":
		return repeat_word_motion(document.document_text(doc), head, count, prev_word_start)
	case "e":
		return repeat_word_motion(document.document_text(doc), head, count, next_word_end)
	}
	return head
}

// repeat_word_motion applies a word motion `count` times, stopping early at a
// fixed point (the motions are pure, so further repeats cannot change anything).
@(private)
repeat_word_motion :: proc(text: string, head: uint, count: uint, step: proc(text: string, from: uint) -> uint) -> uint {
	pos := head
	for _ in 0 ..< count {
		next := step(text, pos)
		if next == pos {
			break
		}
		pos = next
	}
	return pos
}
