// Package terminal is the headless shell editor core: one append-only transcript
// document with an editable tail, directed selection, Vim controller, SGR spans,
// command history with a draft, a per-session working directory, focus, input
// ownership and a single-request submission state machine.
//
// Port of crates/emaki-core/src/term.rs at 6937479 with the deliberate changes
// recorded in design.md. It imports only ../document and ../vim plus portable
// core: packages. It never executes a command, touches the filesystem, reads a
// clipboard, starts a worker or draws. A host (the process adapter, the Metal
// view, a replay driver) supplies those through the plain-data transitions below.
//
// Ownership. The caller owns a Session. Initialize in place with session_init and
// release with session_destroy; never copy a live Session. Strings returned by
// queries (text, input, cwd, history entries, selected text) are borrowed and
// expire on the next successful mutation or on destruction. Request values are
// owned by the caller (request_destroy). Completion values are borrowed by the
// call and never retained: the session copies what it keeps.
//
// Failure model. Every operation distinguishes a rejection (a status value, the
// state is unchanged) from a resource error (Error, the state is unchanged and the
// caller keeps ownership of every input). A rejected or failed call issues no
// effect and changes no field.
package emaki_terminal

import "base:runtime"
import "../document"
import "../vim"

#assert(size_of(uint) == 8, "terminal assumes 64-bit uint (Rust usize)")

// Per-submission bounds. Capture is bounded by the adapter before allocation and
// again here at ingress. They do not bound the retained history or transcript,
// which grow until the session is destroyed (clear resets the transcript).
MAX_STREAM_BYTES :: 512 * 1024
MAX_DIAGNOSTIC_BYTES :: 4096
MAX_CLEAN_BYTES :: 3 * 2 * MAX_STREAM_BYTES + 4 * MAX_DIAGNOSTIC_BYTES
MAX_SPANS_PER_SUBMISSION :: 4096
MAX_SGR_PARAMS :: 32
MAX_SGR_VALUE :: u32(0xFFFFFF)
MAX_COMMAND_BYTES :: 64 * 1024

TRUNCATION_MARKER :: "[output truncated]"
CANCEL_DIAGNOSTIC :: "[cancelled]"

BANNER :: "emaki-term (Ghostty/Lean VT mode) — Vim + Hop navigation, shell-line-only input\n" +
	"Tips: Esc -> Normal mode (hjkl/w/b/gg/G), `f` -> Hop jump across scrollback, `i` -> snap to shell line\n"

// Error reports a resource or argument failure. `.None` means success.
Error :: enum u8 {
	None,
	Invalid_Input, // malformed configuration or argument (not UTF-8, relative cwd, NUL)
	Overflow, // a size, revision or serial would not be representable
	Out_Of_Memory,
}

Phase :: enum u8 {
	Ready,
	Running,
	Cancelling, // authority revoked, waiting for the worker retirement acknowledgment
	Closed, // absorbing
}

// Owner of the input stream. Only Ordinary may submit.
Owner :: enum u8 {
	Ordinary,
	Hop,
	Composing,
}

Request_Kind :: enum u8 {
	None,
	Run,
	Change_Dir,
}

Hop_Request :: enum u8 {
	None,
	Word,
	Line,
}

Edit_Status :: enum u8 {
	Applied,
	Rejected_Phase,
	Rejected_Focus,
	Rejected_Owner,
	Rejected_Mode,
	Rejected_Range, // outside [P,N], reversed or crossing a protected byte
	Rejected_Boundary, // endpoint inside a scalar
	Rejected_Input, // insertion is not UTF-8 or holds CR, LF or NUL
	Failed, // see Error
}

Submit_Status :: enum u8 {
	Dispatched, // an owned Request was returned
	Empty, // blank line: LF and a fresh prompt, no history, no request
	Cleared, // exact `clear`
	Local_Error, // bare `cd` without a home directory
	Rejected_Delivery,
	Rejected_Phase,
	Rejected_Focus,
	Rejected_Mode,
	Rejected_Owner,
	Rejected_Prompt, // a Vim prompt owns Return
	Failed,
}

Complete_Status :: enum u8 {
	Applied,
	Closed,
	Wrong_Phase,
	Stale, // generation or serial does not match the live request
	Wrong_Kind,
	Failed,
}

// Optional pure admission policy. All four strings are borrowed for this call.
// The last three segments form the proposed editable tail.
Row_Admission :: #type proc(prompt, before, insert, after: string) -> bool

// Config is copied by session_init. `cwd` must be an absolute path without NUL.
// `home` may be empty (bare `cd` then reports a diagnostic).
Config :: struct {
	accept_row: Row_Admission,
	cwd:        string,
	home:       string,
	generation: u64,
}

// Request is the only value that leaves the core toward a runner. All strings
// are owned copies (allocator). `path` is the literal `cd` target for Change_Dir.
Request :: struct {
	kind:       Request_Kind,
	generation: u64,
	serial:     u64,
	command:    string,
	cwd:        string,
	path:       string,
	allocator:  runtime.Allocator,
}

// Completion reports the outcome of one request. All strings are borrowed for the
// duration of the call. `cwd` is the canonical directory of a successful Change_Dir.
// `diagnostic` is plain text rendered in the error pen (spawn failure, cd error).
Completion :: struct {
	generation:       u64,
	serial:           u64,
	kind:             Request_Kind,
	stdout:           string,
	stderr:           string,
	diagnostic:       string,
	cwd:              string,
	stdout_truncated: bool,
	stderr_truncated: bool,
}

// Stop asks the runner to stop the identified request.
Stop :: struct {
	active:     bool,
	generation: u64,
	serial:     u64,
}

Key_Result :: struct {
	consumed: bool,
	changed:  bool, // document, selection or mode changed
	redraw:   bool,
	hop:      Hop_Request,
	stop:     Stop,
	err:      Error,
}

// Outcome of select/focus/owner transitions.
Transition :: struct {
	changed:         bool,
	owner_cancelled: bool, // a non-ordinary input owner was reset to Ordinary
	lost:            Owner, // which owner was lost (Hop: cancel the Hop session)
}

Jump_Status :: enum u8 {
	Applied,
	Rejected_Owner,
	Rejected_Focus,
	Stale, // revision changed: the labels no longer describe the document
	Rejected_Range,
}

// A styled run of committed output, in absolute document bytes.
Span :: struct {
	from: uint,
	to:   uint,
	pen:  Pen,
}

Session :: struct {
	accept_row:    Row_Admission,
	allocator:     runtime.Allocator,
	doc:           document.Document,
	vim:           vim.Controller,
	prompt_start:  uint, // P
	selection:     document.Selection,
	spans:         [dynamic]Span,
	history:       [dynamic]string, // owned
	browsing:      bool,
	browse_index:  uint,
	draft:         string, // owned; valid while browsing
	cwd:           string, // owned, absolute
	home:          string, // owned, may be empty
	focused:       bool,
	phase:         Phase,
	owner:         Owner,
	generation:    u64,
	next_serial:   u64,
	live_serial:   u64,
	live_kind:     Request_Kind, // None while no request is live
	revision:      u64,
	epoch:         u64, // increments on clear so views reset scroll and caches
	last_delivery: u64,
	issued:        u64,
	accepted:      u64,
	ready:         bool,
}
