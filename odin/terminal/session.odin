package emaki_terminal

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "../document"
import "../vim"

// ---------------------------------------------------------------------------
// Lifetime

// session_init builds the banner transcript and the first prompt in place and
// starts in Insert mode at EOF, unfocused. The allocator must outlive the session.
// On failure `s` is zeroed and nothing leaks.
session_init :: proc(s: ^Session, config: Config, allocator := context.allocator) -> Error {
	ensure(!s.ready, "session already initialized; call session_destroy first")
	s^ = {}
	if !valid_cwd(config.cwd) || !valid_text(config.home) {
		return .Invalid_Input
	}
	out: Session
	out.allocator = allocator
	out.generation = config.generation
	out.accept_row = config.accept_row
	out.next_serial = 1
	cleanup := true
	defer if cleanup {
		release(&out)
	}

	err: Error
	out.cwd, err = clone_str(config.cwd, allocator)
	if err != .None {
		return err
	}
	out.home, err = clone_str(config.home, allocator)
	if err != .None {
		return err
	}
	prompt: string
	prompt, err = make_prompt(out.cwd, allocator)
	if err != .None {
		return err
	}
	defer delete(prompt, allocator)
	if out.accept_row != nil && !out.accept_row(prompt, "", "", "") {
		return .Invalid_Input
	}
	text, cerr := strings.concatenate({BANNER, prompt}, allocator)
	if cerr != nil {
		return .Out_Of_Memory
	}
	defer delete(text, allocator)
	if derr := document.document_init(&out.doc, text, allocator); derr != .None {
		return from_doc_error(derr)
	}
	if verr := vim.controller_init(&out.vim, allocator); verr != .None {
		return from_vim_error(verr)
	}
	vim.tap_mode(&out.vim) // Normal -> Insert
	out.spans = make([dynamic]Span, 0, 0, allocator)
	out.history = make([dynamic]string, 0, 0, allocator)
	out.prompt_start = document.document_len(&out.doc)
	out.selection = document.selection_cursor(out.prompt_start)
	out.ready = true
	cleanup = false
	s^ = out
	return .None
}

// session_destroy releases everything with the allocator given to session_init.
// It is safe in any phase: it is the caller's duty to have stopped any worker.
session_destroy :: proc(s: ^Session) {
	if !s.ready {
		return
	}
	release(s)
	s^ = {}
}

@(private)
release :: proc(s: ^Session) {
	a := s.allocator
	if s.doc.ready {
		document.document_destroy(&s.doc)
	}
	if s.vim.ready {
		vim.controller_destroy(&s.vim)
	}
	delete(s.spans)
	for h in s.history {
		delete(h, a)
	}
	delete(s.history)
	delete(s.draft, a)
	delete(s.cwd, a)
	delete(s.home, a)
}

// ---------------------------------------------------------------------------
// Queries (borrowed views expire on the next successful mutation)

session_text :: proc(s: ^Session) -> string {
	check(s)
	return document.document_text(&s.doc)
}

session_len :: proc(s: ^Session) -> uint {
	check(s)
	return document.document_len(&s.doc)
}

// The document owned by the session, for read-only scans (Hop, rendering).
// The caller must not mutate it.
session_document :: proc(s: ^Session) -> ^document.Document {
	check(s)
	return &s.doc
}

session_prompt_start :: proc(s: ^Session) -> uint {
	check(s)
	return s.prompt_start
}

session_selection :: proc(s: ^Session) -> document.Selection {
	check(s)
	return s.selection
}

// The editable tail [P, N) (Rust current_input).
session_input :: proc(s: ^Session) -> string {
	check(s)
	text := document.document_text(&s.doc)
	return text[int(s.prompt_start):]
}

// Exact bytes of the directed selection.
session_selected_text :: proc(s: ^Session) -> string {
	check(s)
	text := document.document_text(&s.doc)
	return text[int(document.selection_from(s.selection)):int(document.selection_to(s.selection))]
}

session_spans :: proc(s: ^Session) -> []Span {
	check(s)
	return s.spans[:]
}

session_phase :: proc(s: ^Session) -> Phase {
	check(s)
	return s.phase
}

session_focused :: proc(s: ^Session) -> bool {
	check(s)
	return s.focused
}

session_owner :: proc(s: ^Session) -> Owner {
	check(s)
	return s.owner
}

session_mode :: proc(s: ^Session) -> vim.Mode {
	check(s)
	return vim.mode(&s.vim)
}

session_vim_snapshot :: proc(s: ^Session) -> vim.Snapshot {
	check(s)
	return vim.snapshot(&s.vim)
}

session_cursor_shape :: proc(s: ^Session) -> vim.Cursor_Shape {
	check(s)
	return vim.cursor_shape(&s.vim)
}

session_cwd :: proc(s: ^Session) -> string {
	check(s)
	return s.cwd
}

session_revision :: proc(s: ^Session) -> u64 {
	check(s)
	return s.revision
}

session_epoch :: proc(s: ^Session) -> u64 {
	check(s)
	return s.epoch
}

session_generation :: proc(s: ^Session) -> u64 {
	check(s)
	return s.generation
}

session_history_len :: proc(s: ^Session) -> uint {
	check(s)
	return uint(len(s.history))
}

session_history_at :: proc(s: ^Session, i: uint) -> (entry: string, ok: bool) {
	check(s)
	if i >= uint(len(s.history)) {
		return "", false
	}
	return s.history[int(i)], true
}

// browsing is true while a recalled history entry is shown; index is its position.
session_history_browse :: proc(s: ^Session) -> (browsing: bool, index: uint) {
	check(s)
	return s.browsing, s.browse_index
}

// The saved draft while browsing (the exact tail before the first Up).
session_draft :: proc(s: ^Session) -> string {
	check(s)
	return s.draft
}

// The live request identity. kind is None when nothing is live.
session_live :: proc(s: ^Session) -> (kind: Request_Kind, serial: u64) {
	check(s)
	return s.live_kind, s.live_serial
}

// The serial the next dispatched request will carry (never reused, never reset).
session_next_serial :: proc(s: ^Session) -> u64 {
	check(s)
	return s.next_serial
}

// The highest submit delivery serial seen (accepted or rejected).
session_last_delivery :: proc(s: ^Session) -> u64 {
	check(s)
	return s.last_delivery
}

session_issued :: proc(s: ^Session) -> u64 {
	check(s)
	return s.issued
}

session_accepted :: proc(s: ^Session) -> u64 {
	check(s)
	return s.accepted
}

// The prompt for the current working directory, borrowed storage not retained.
session_prompt_text :: proc(s: ^Session, allocator := context.allocator) -> (prompt: string, err: Error) {
	check(s)
	return make_prompt(s.cwd, allocator)
}

// Release an owned request.
request_destroy :: proc(r: ^Request) {
	delete(r.command, r.allocator)
	delete(r.cwd, r.allocator)
	delete(r.path, r.allocator)
	r^ = {}
}

// ---------------------------------------------------------------------------
// Private helpers shared by the other files

@(private)
check :: proc(s: ^Session) {
	assert(s.ready, "Session used before session_init")
}

@(private)
valid_text :: proc(t: string) -> bool {
	if !utf8.valid_string(t) {
		return false
	}
	for i in 0 ..< len(t) {
		if t[i] == 0 {
			return false
		}
	}
	return true
}

@(private)
valid_cwd :: proc(t: string) -> bool {
	return len(t) > 0 && t[0] == '/' && valid_text(t)
}

// Shell input forbids CR, LF and NUL anywhere, including whole multiline pastes.
@(private)
valid_input :: proc(t: string) -> bool {
	if !utf8.valid_string(t) {
		return false
	}
	for i in 0 ..< len(t) {
		c := t[i]
		if c == 0 || c == '\r' || c == '\n' {
			return false
		}
	}
	return true
}

@(private)
clone_str :: proc(t: string, allocator: runtime.Allocator) -> (out: string, err: Error) {
	if len(t) == 0 {
		return "", .None
	}
	buf, merr := make([]u8, len(t), allocator)
	if merr != nil {
		return "", .Out_Of_Memory
	}
	copy(buf, transmute([]u8)t)
	return string(buf), .None
}

@(private)
from_doc_error :: proc(e: document.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Input
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Input
}

@(private)
from_vim_error :: proc(e: vim.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Input:
		return .Invalid_Input
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Input
}

// Basename of the working directory: the part after the last '/', root stays "/".
// Control characters are replaced by '?' so a hostile directory name cannot
// forge lines in the protected prompt.
@(private)
prompt_dir :: proc(cwd: string) -> string {
	end := len(cwd)
	for end > 1 && cwd[end - 1] == '/' {
		end -= 1
	}
	trimmed := cwd[:end]
	idx := strings.last_index_byte(trimmed, '/')
	base := trimmed[idx + 1:] if idx >= 0 else trimmed
	if len(base) == 0 {
		return "/"
	}
	return base
}

@(private)
make_prompt :: proc(cwd: string, allocator: runtime.Allocator) -> (prompt: string, err: Error) {
	dir := prompt_dir(cwd)
	buf, merr := make([dynamic]u8, 0, len(dir) + 16, allocator)
	if merr != nil {
		return "", .Out_Of_Memory
	}
	append(&buf, "emaki:")
	for i in 0 ..< len(dir) {
		c := dir[i]
		if c < 0x20 || c == 0x7F {
			append(&buf, '?')
		} else {
			append(&buf, c)
		}
	}
	append(&buf, "$ ")
	// The replacement above cannot split a scalar: every replaced byte is ASCII.
	return string(buf[:]), .None
}

// Floor an offset to a scalar boundary inside [0, N].
@(private)
floor_boundary :: proc(s: ^Session, off: uint) -> uint {
	return document.document_clamp_char_boundary(&s.doc, off)
}

@(private)
bump_revision :: proc(s: ^Session) -> bool {
	if s.revision == max(u64) {
		return false
	}
	s.revision += 1
	return true
}

// Force the controller to Insert and drop pending state (completion, retirement).
@(private)
force_insert :: proc(s: ^Session) {
	vim.handle_escape(&s.vim)
	vim.tap_mode(&s.vim)
}

@(private)
drop_browse :: proc(s: ^Session) {
	if s.draft != "" {
		delete(s.draft, s.allocator)
	}
	s.draft = ""
	s.browsing = false
	s.browse_index = 0
}
