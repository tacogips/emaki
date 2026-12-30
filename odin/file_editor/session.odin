// Package file_editor is the native replacement of the file commands and the dirty-close
// workflow of the original examples/tauri-editor (src-tauri/src/lib.rs and src/main.ts at
// 6937479). One Session owns one editor.Engine, one optional file binding and at most one
// pending save. The host supplies synchronous dialog callbacks. Every decision to read or
// write is made here, never by the host, and every file access is confined below one
// trusted root directory (see files_darwin.odin).
//
// Ownership: the caller owns the Session and an allocator that outlives it. Release with
// session_destroy. A Session must not be copied after session_init because the engine
// keeps allocator state. The borrowed engine pointer from session_engine and every string
// returned by a query expire on the next dispatch, finish_save or destroy.
//
// Threading: one owner thread. dispatch, begin_save, finish_save and destroy reject
// nested use from inside a host callback with .Reentrant.
//
// Design and limits are in design.md. Custom Vim keymaps, keymap persistence, the language
// picker and browser storage of the original frontend are not provided.
package file_editor

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "../document"
import ed "../editor"
import hl "../highlight"

Error :: enum u8 {
	None,
	Not_Permitted, // outside the trusted root, or no authorization for this operation
	Invalid_Path, // empty, relative, NUL, dot traversal, over length or not UTF-8
	Not_Found,
	Alias, // a parent component is a link or not a directory
	Symlink, // the final component is a link
	Not_Regular, // directory, FIFO or other special file
	Invalid_Utf8,
	Too_Large,
	Conflict, // create-only publication found an existing entry
	Changed, // the target no longer matches what was authorized or last known
	Replaced, // the parent directory is no longer the one captured
	Unsupported_Metadata, // hard link, ACL, protected attributes or foreign owner
	Read,
	Io,
	Write,
	Post_Publish, // the destination may have changed; saves to it stay blocked until reopened
	Allocation,
	Busy, // a save is pending
	Stale, // ticket is foreign, repeated, expired or for another document
	Reentrant,
	Closed,
	Read_Only,
	Composing,
	Callback_Missing,
	Callback_Failed,
	Engine, // the editor engine rejected the operation
}

error_text :: proc(e: Error) -> string {
	switch e {
	case .None:
		return "ok"
	case .Not_Permitted:
		return "path not permitted"
	case .Invalid_Path:
		return "invalid path"
	case .Not_Found:
		return "file not found"
	case .Alias:
		return "path crosses a link or a non-directory"
	case .Symlink:
		return "refusing a symbolic link"
	case .Not_Regular:
		return "not a regular file"
	case .Invalid_Utf8:
		return "not valid UTF-8"
	case .Too_Large:
		return "file too large"
	case .Conflict:
		return "destination already exists"
	case .Changed:
		return "file changed on disk"
	case .Replaced:
		return "parent directory changed"
	case .Unsupported_Metadata:
		return "file has metadata that replacement would lose"
	case .Read:
		return "read failed"
	case .Io:
		return "I/O error"
	case .Write:
		return "write failed"
	case .Post_Publish:
		return "write may have reached disk but could not be verified; reopen before saving"
	case .Allocation:
		return "out of memory"
	case .Busy:
		return "a save is in progress"
	case .Stale:
		return "stale save token"
	case .Reentrant:
		return "not allowed from inside a host callback"
	case .Closed:
		return "session is closed"
	case .Read_Only:
		return "document is read-only"
	case .Composing:
		return "unresolved text composition"
	case .Callback_Missing:
		return "host callback missing"
	case .Callback_Failed:
		return "host callback failed"
	case .Engine:
		return "editor engine error"
	}
	return "unknown"
}

// ---------------------------------------------------------------------------
// Host callbacks

Choice :: enum u8 {
	Decline, // zero value, also the veto
	Accept,
	Failed,
}

Pick_Status :: enum u8 {
	Cancelled,
	Picked,
	Failed,
}

// Pick.path is borrowed until the next callback. The session copies it immediately.
Pick :: struct {
	path:   string,
	status: Pick_Status,
}

// Every callback is synchronous. A nil callback is a veto or a failure, never consent.
Host :: struct {
	user:              rawptr,
	pick_open_path:    proc(user: rawptr) -> Pick,
	pick_save_path:    proc(user: rawptr, suggested: string) -> Pick,
	confirm_open_path: proc(user: rawptr, path: string) -> Choice,
	confirm_save_path: proc(user: rawptr, path: string) -> Choice,
	confirm_overwrite: proc(user: rawptr, path: string) -> Choice,
	confirm_discard:   proc(user: rawptr) -> Choice,
	set_title:         proc(user: rawptr, title: string) -> bool,
}

// Faults only make operations fail or interleave an external change. They cannot grant
// anything or report success. Intended for tests.
// Which observed metadata the meta fault may change.
Meta_Phase :: enum u8 {
	Existing, // the destination, in the guard of a replacement
	Staged, // the staged sibling before the rename
	Published, // the destination after the rename
}

Faults :: struct {
	user:          rawptr,
	write:         proc(user: rawptr, fd: i32, buf: rawptr, n: int) -> int, // may return fewer bytes
	before_rename: proc(user: rawptr), // after staging, before the final guard
	after_rename:  proc(user: rawptr), // after publication, before verification
	fail_stage:    bool,
	fail_rename:   bool,
	fail_verify:   bool,
	fail_fsync:    bool,
	meta:          proc(user: rawptr, phase: Meta_Phase, gid, flags: ^u32), // synthetic drift
}

Config :: struct {
	root:   string, // trusted absolute directory, no trailing separator
	cwd:    string, // absolute working directory for relative arguments
	argv:   []string,
	host:   Host,
	faults: Faults,
	// The editor heightmap traps when its allocator fails. A test that injects allocation
	// failures passes a separate, reliable allocator here. Zero means the main allocator.
	map_allocator: runtime.Allocator,
}

// ---------------------------------------------------------------------------
// Commands and outcomes

Cmd_New :: struct {}
Cmd_Open :: struct {}
Cmd_Open_Named :: struct {
	path: string,
}
Cmd_Save :: struct {}
Cmd_Save_As :: struct {
	suggested: string, // empty selects the current basename or untitled.txt
}
Cmd_Close :: struct {
	force: bool,
}
Cmd_Set_Vim :: struct {
	enabled: bool,
}
Cmd_Vim_Key :: struct {
	key:  string, // lowercase names such as "enter", "escape", "backspace" or one scalar
	ctrl: bool,
}
Cmd_Paste :: struct {
	text: string,
}
Cmd_Shortcut :: struct {
	key:   u8, // 'n', 'o' or 's' with the platform modifier held
	shift: bool,
}

Command :: union {
	Cmd_New,
	Cmd_Open,
	Cmd_Open_Named,
	Cmd_Save,
	Cmd_Save_As,
	Cmd_Close,
	Cmd_Set_Vim,
	Cmd_Vim_Key,
	Cmd_Paste,
	Cmd_Shortcut,
}

Outcome_Kind :: enum u8 {
	Done,
	Cancelled, // picker cancel or a declined path or overwrite confirmation
	Vetoed, // the dirty-discard guard was refused
	Unsupported,
	Failed,
	Pending, // begin_save accepted, call finish_save with the ticket
	Handled, // a Vim key was consumed with no file effect
	Ignored, // a Vim key was not consumed
}

Close_Permission :: enum u8 {
	Denied,
	Approved,
}

Ticket :: struct {
	owner: rawptr,
	id:    u64,
	gen:   u64,
}

Outcome :: struct {
	kind:   Outcome_Kind,
	err:    Error,
	close:  Close_Permission,
	status: string, // static text
	ticket: Ticket,
}

// ---------------------------------------------------------------------------
// Pure decisions. The Lean model and the Quint model are compared with these.

// Operations a grant can authorize.
Op :: enum u8 {
	Open,
	Save,
	Save_As_Existing,
	Save_As_Create,
}

// discard_permitted is the dirty-guard rule. Clean never asks. Dirty needs force or an
// explicit Accept for this request. Anything else vetoes.
discard_permitted :: proc(dirty, force: bool, choice: Choice) -> bool {
	return !dirty || force || choice == .Accept
}

// write_authorized: a request commits only with a live grant for this exact operation
// and a target that still matches what was authorized.
write_authorized :: proc(grant_live: bool, granted, requested: Op, target_matches: bool) -> bool {
	return grant_live && granted == requested && target_matches
}

// ticket_valid: tokens are single use and bound to one session, one pending save and
// one document generation.
ticket_valid :: proc(
	pending: bool,
	pending_id, pending_gen: u64,
	id, gen: u64,
	owner_matches: bool,
) -> bool {
	return pending && owner_matches && id != 0 && id == pending_id && gen == pending_gen
}

// is_dirty is byte inequality between the live text and the clean snapshot.
is_dirty :: proc(live, snapshot: string) -> bool {
	return live != snapshot
}

// ---------------------------------------------------------------------------
// Session

@(private)
Pending :: struct {
	active:       bool,
	id:           u64,
	gen:          u64,
	op:           Op,
	save_as:      bool,
	bound_dest:   bool, // may write the bound file, decided before publication
	rel:          string, // owned
	dir:          Ident,
	expect:       Ident,
	expect_bytes: string, // owned, Save As over an existing target only
	data:         string, // owned snapshot of the document bytes
}

Session :: struct {
	allocator:      runtime.Allocator,
	map_allocator:  runtime.Allocator,
	ready:          bool,
	closed:         bool,
	in_dispatch:    bool,
	root_fd:        i32,
	root:           string, // owned
	cwd:            string, // owned
	host:           Host,
	faults:         Faults,
	engine:         ^ed.Engine,
	bound:          bool,
	rel:            string, // owned, valid when bound
	dir:            Ident,
	ident:          Ident,
	save_blocked:   bool,
	generation:     u64,
	pending:        Pending,
	initial_path:   string, // owned, empty when absent
	startup_error:  Error,
	status:         string, // static
	title:          string, // owned, last title published
	title_failed:   bool,
}

@(private)
done :: proc(status: string) -> Outcome {
	return Outcome{kind = .Done, status = status}
}

@(private)
failed :: proc(err: Error) -> Outcome {
	return Outcome{kind = .Failed, err = err, status = error_text(err)}
}

@(private)
new_engine :: proc(
	allocator, map_allocator: runtime.Allocator,
	text: string,
	vim_on: bool,
	lang: hl.Language_Id,
) -> (
	e: ^ed.Engine,
	err: Error,
) {
	eng, merr := new(ed.Engine, allocator)
	if merr != nil {
		return nil, .Allocation
	}
	cfg := ed.config_default()
	cfg.vim_enabled = vim_on
	cfg.language = lang
	if ierr := ed.engine_init(eng, text, cfg, allocator, map_allocator); ierr != .None {
		free(eng, allocator)
		if ierr == .Out_Of_Memory {
			return nil, .Allocation
		}
		return nil, .Engine
	}
	return eng, .None
}

@(private)
drop_engine :: proc(s: ^Session, e: ^ed.Engine) {
	if e != nil {
		ed.engine_destroy(e)
		free(e, s.allocator)
	}
}

@(private)
free_pending :: proc(s: ^Session, p: ^Pending) {
	delete(p.rel, s.allocator)
	delete(p.expect_bytes, s.allocator)
	delete(p.data, s.allocator)
	p^ = {}
}

@(private)
basename :: proc(path: string) -> string {
	i := strings.last_index_any(path, "/\\")
	if i < 0 {
		return path
	}
	return path[i + 1:]
}

// join_cwd adds a separator only when the absolute working directory lacks one, as "/"
// does not. The argument is not normalized: rel_path still rejects empty and dot components.
@(private)
join_cwd :: proc(cwd, arg: string, allocator: runtime.Allocator) -> (string, runtime.Allocator_Error) {
	sep := "" if strings.has_suffix(cwd, "/") else "/"
	return strings.concatenate({cwd, sep, arg}, allocator)
}

// session_init binds the trusted root, builds an empty untitled engine and, when the
// arguments name a file, opens it as the one authorized initial selection. A failed
// initial open is reported in startup_error and leaves a usable untitled session.
session_init :: proc(s: ^Session, cfg: Config, allocator := context.allocator) -> Error {
	ensure(!s.ready, "Session already initialized; call session_destroy first")
	s^ = {}
	rfd, rerr := open_root(cfg.root)
	if rerr != .None {
		return rerr
	}
	if len(cfg.root) > 1 && cfg.root[len(cfg.root) - 1] == '/' {
		close_fd(rfd)
		return .Invalid_Path
	}
	s.allocator = allocator
	root, root_err := strings.clone(cfg.root, allocator)
	cwd, cwd_err := strings.clone(cfg.cwd, allocator)
	s.map_allocator = cfg.map_allocator
	eng, eerr := new_engine(allocator, cfg.map_allocator, "", false, .PlainText)
	if root_err != nil || cwd_err != nil || eerr != .None {
		close_fd(rfd)
		delete(root, allocator)
		delete(cwd, allocator)
		drop_engine(s, eng)
		s^ = {}
		return eerr if eerr != .None else .Allocation
	}
	s.root_fd = i32(rfd)
	s.root = root
	s.cwd = cwd
	s.host = cfg.host
	s.faults = cfg.faults
	s.engine = eng
	s.ready = true
	s.generation = 1
	s.status = "Ready"
	publish_title(s)
	// First argument after argv[0] that does not start with a dash.
	for arg, i in cfg.argv {
		if i == 0 || strings.has_prefix(arg, "-") {
			continue
		}
		abs: string
		aerr: runtime.Allocator_Error
		switch {
		case strings.has_prefix(arg, "/"):
			abs, aerr = strings.clone(arg, allocator)
		case strings.has_prefix(cfg.cwd, "/"):
			abs, aerr = join_cwd(cfg.cwd, arg, allocator)
		case:
			s.startup_error = .Invalid_Path // a relative argument needs an absolute working directory
		}
		s.initial_path = abs
		if aerr != nil {
			s.startup_error = .Allocation
			break
		}
		if len(abs) == 0 {
			break
		}
		s.in_dispatch = true
		out := open_abs(s, abs, .Startup)
			publish_title(s)
		s.in_dispatch = false
		s.startup_error = out.err
		if out.kind != .Done {
			s.status = out.status
		}
		break
	}
	return .None
}

// session_destroy cancels any pending save, releases every owner once and tolerates
// repetition. It is rejected from inside a callback.
session_destroy :: proc(s: ^Session) -> Error {
	if !s.ready {
		return .None
	}
	if s.in_dispatch {
		return .Reentrant
	}
	free_pending(s, &s.pending)
	drop_engine(s, s.engine)
	close_fd(s.root_fd)
	delete(s.root, s.allocator)
	delete(s.cwd, s.allocator)
	delete(s.rel, s.allocator)
	delete(s.initial_path, s.allocator)
	delete(s.title, s.allocator)
	s^ = {}
	return .None
}

// ---------------------------------------------------------------------------
// Queries (borrowed until the next mutation)

session_engine :: proc(s: ^Session) -> ^ed.Engine {
	return s.engine
}

session_dirty :: proc(s: ^Session) -> bool {
	return ed.engine_is_dirty(s.engine)
}

session_path :: proc(s: ^Session) -> (rel: string, bound: bool) {
	return s.rel, s.bound
}

session_initial_path :: proc(s: ^Session) -> string {
	return s.initial_path
}

session_startup_error :: proc(s: ^Session) -> Error {
	return s.startup_error
}

session_status :: proc(s: ^Session) -> string {
	return s.status
}

session_generation :: proc(s: ^Session) -> u64 {
	return s.generation
}

session_closed :: proc(s: ^Session) -> bool {
	return s.closed
}

session_pending :: proc(s: ^Session) -> bool {
	return s.pending.active
}

session_save_blocked :: proc(s: ^Session) -> bool {
	return s.save_blocked
}

session_title :: proc(s: ^Session) -> string {
	return s.title
}

session_title_failed :: proc(s: ^Session) -> bool {
	return s.title_failed
}

// session_faults exposes the fault injection record so a test can change it between
// operations. Faults can only make operations fail or interleave an external change.
session_faults :: proc(s: ^Session) -> ^Faults {
	return &s.faults
}

// session_position is the one-based line and column of the selection head, in scalars.
session_position :: proc(s: ^Session) -> (line, col: uint) {
	doc := ed.engine_doc(s.engine)
	head := ed.engine_selection(s.engine).head
	l, _ := document.document_offset_to_line_col(doc, head)
	start := document.document_line_col_to_offset(doc, l, 0)
	text := document.document_text(doc)
	return l + 1, uint(utf8.rune_count_in_string(text[start:head])) + 1
}

// session_sync refreshes the title after the host edited the borrowed engine directly.
session_sync :: proc(s: ^Session) {
	if s.ready {
		publish_title(s)
	}
}

@(private)
publish_title :: proc(s: ^Session) {
	name := "Untitled"
	if s.bound {
		name = basename(s.rel)
	}
	dirty := ed.engine_is_dirty(s.engine)
	t, _ := strings.concatenate({name, " •" if dirty else "", " — emaki"}, s.allocator)
	if len(t) == 0 {
		return
	}
	if t == s.title {
		delete(t, s.allocator)
		return
	}
	delete(s.title, s.allocator)
	s.title = t
	if s.host.set_title != nil {
		was := s.in_dispatch
		s.in_dispatch = true
		s.title_failed = !s.host.set_title(s.host.user, s.title)
		s.in_dispatch = was
	}
}

// ---------------------------------------------------------------------------
// Host calls

@(private)
ask :: proc(s: ^Session, f: proc(user: rawptr, path: string) -> Choice, path: string) -> Choice {
	if f == nil {
		return .Failed
	}
	return f(s.host.user, path)
}

@(private)
ask_discard :: proc(s: ^Session) -> Choice {
	if s.host.confirm_discard == nil {
		return .Failed
	}
	return s.host.confirm_discard(s.host.user)
}

// guard_discard applies the dirty rule before any picker or path confirmation.
@(private)
guard_discard :: proc(s: ^Session, force := false) -> (ok: bool, out: Outcome) {
	dirty := ed.engine_is_dirty(s.engine)
	choice := Choice.Decline
	if dirty && !force {
		choice = ask_discard(s)
	}
	if discard_permitted(dirty, force, choice) {
		return true, {}
	}
	out = Outcome{kind = .Vetoed, status = "Unsaved changes kept"}
	if choice == .Failed {
		out.err = .Callback_Failed if s.host.confirm_discard != nil else .Callback_Missing
	}
	return false, out
}

@(private)
decline_outcome :: proc(choice: Choice, missing: bool) -> Outcome {
	if choice == .Failed {
		return failed(.Callback_Missing if missing else .Callback_Failed)
	}
	return Outcome{kind = .Cancelled, status = "Cancelled"}
}

// ---------------------------------------------------------------------------
// Replacement of the document

// install replaces the engine and binding as one step. Nothing here can fail.
@(private)
install :: proc(s: ^Session, e: ^ed.Engine, rel: string, bound: bool, dir, ident: Ident) {
	drop_engine(s, s.engine)
	s.engine = e
	delete(s.rel, s.allocator)
	s.rel = rel
	s.bound = bound
	s.dir = dir
	s.ident = ident
	s.save_blocked = false
	s.generation += 1
	free_pending(s, &s.pending)
}

@(private)
do_new :: proc(s: ^Session) -> Outcome {
	e, err := new_engine(s.allocator, s.map_allocator, "", ed.engine_vim_enabled(s.engine), .PlainText)
	if err != .None {
		return failed(err)
	}
	install(s, e, "", false, {}, {})
	return done("New document")
}

@(private)
Open_Mode :: enum u8 {
	Picked,
	Named,
	Startup,
}

@(private)
open_abs :: proc(s: ^Session, abs: string, mode: Open_Mode) -> Outcome {
	rel, rerr := rel_path(s.root, abs)
	if rerr != .None {
		return failed(rerr)
	}
	cand, perr := probe_target(s.root_fd, rel) // captured before any confirmation
	if perr != .None {
		return failed(perr)
	}
	if mode == .Named {
		choice := ask(s, s.host.confirm_open_path, abs)
		if choice != .Accept {
			return decline_outcome(choice, s.host.confirm_open_path == nil)
		}
		again, aerr := probe_target(s.root_fd, rel)
		if aerr != .None {
			return failed(aerr)
		}
		if !probe_same(again, cand) {
			return failed(.Changed)
		}
	}
	if !cand.exists {
		return failed(.Not_Found)
	}
	data, derr := read_target(s.root_fd, rel, cand.dir, cand.ident, s.allocator)
	if derr != .None {
		return failed(derr)
	}
	defer delete(data, s.allocator)
	text := string(data)
	if !utf8.valid_string(text) {
		return failed(.Invalid_Utf8)
	}
	owned_rel, cerr := strings.clone(rel, s.allocator)
	if cerr != nil {
		return failed(.Allocation)
	}
	lang := hl.language_from_filename(basename(rel))
	e, eerr := new_engine(s.allocator, s.map_allocator, text, ed.engine_vim_enabled(s.engine), lang)
	if eerr != .None {
		delete(owned_rel, s.allocator)
		return failed(eerr)
	}
	install(s, e, owned_rel, true, cand.dir, cand.ident)
	return done("Opened")
}

@(private)
do_open_picked :: proc(s: ^Session) -> Outcome {
	if s.host.pick_open_path == nil {
		return failed(.Callback_Missing)
	}
	pick := s.host.pick_open_path(s.host.user)
	switch pick.status {
	case .Cancelled:
		return Outcome{kind = .Cancelled, status = "Cancelled"}
	case .Failed:
		return failed(.Callback_Failed)
	case .Picked:
	}
	abs, cerr := strings.clone(pick.path, s.allocator)
	if cerr != nil {
		return failed(.Allocation)
	}
	defer delete(abs, s.allocator)
	return open_abs(s, abs, .Picked)
}

@(private)
do_open_named :: proc(s: ^Session, path: string) -> Outcome {
	abs: string
	if strings.has_prefix(path, "/") {
		abs = strings.clone(path, s.allocator) or_else ""
	} else if strings.has_prefix(s.cwd, "/") && len(path) > 0 {
		abs = join_cwd(s.cwd, path, s.allocator) or_else ""
	} else {
		return failed(.Invalid_Path)
	}
	if len(abs) == 0 {
		return failed(.Allocation)
	}
	defer delete(abs, s.allocator)
	return open_abs(s, abs, .Named)
}

// ---------------------------------------------------------------------------
// Save

Save_Kind :: enum u8 {
	Save,
	Save_As,
}

// begin_save runs every authorization step of a save and captures the exact document
// bytes. Nothing is written. Edits made before finish_save stay unsaved and dirty.
begin_save :: proc(s: ^Session, kind: Save_Kind, suggested := "") -> (t: Ticket, out: Outcome) {
	if !s.ready || s.closed {
		return {}, failed(.Closed)
	}
	if s.in_dispatch {
		return {}, failed(.Reentrant)
	}
	s.in_dispatch = true
	defer s.in_dispatch = false
	t, out = begin_save_inner(s, kind, suggested)
	publish_title(s)
	return
}

@(private)
begin_save_inner :: proc(s: ^Session, kind: Save_Kind, suggested: string) -> (t: Ticket, out: Outcome) {
	if s.pending.active {
		return {}, failed(.Busy)
	}
	if ed.engine_is_read_only(s.engine) {
		return {}, failed(.Read_Only)
	}
	if _, composing := ed.engine_composition(s.engine); composing {
		return {}, failed(.Composing)
	}
	p: Pending
	as := kind == .Save_As || !s.bound
	if !as {
		if s.save_blocked {
			return {}, failed(.Post_Publish)
		}
		rel, cerr := strings.clone(s.rel, s.allocator)
		if cerr != nil {
			return {}, failed(.Allocation)
		}
		p = Pending {
			op         = .Save,
			bound_dest = true,
			rel        = rel,
			dir        = s.dir,
			expect     = s.ident,
		}
	} else {
		name := suggested
		if len(name) == 0 {
			name = basename(s.rel) if s.bound else "untitled.txt"
		}
		if s.host.pick_save_path == nil {
			return {}, failed(.Callback_Missing)
		}
		pick := s.host.pick_save_path(s.host.user, name)
		switch pick.status {
		case .Cancelled:
			return {}, Outcome{kind = .Cancelled, status = "Cancelled"}
		case .Failed:
			return {}, failed(.Callback_Failed)
		case .Picked:
		}
		abs, aerr := strings.clone(pick.path, s.allocator)
		if aerr != nil {
			return {}, failed(.Allocation)
		}
		defer delete(abs, s.allocator)
		rel, rerr := rel_path(s.root, abs)
		if rerr != .None {
			return {}, failed(rerr)
		}
		cand, perr := probe_target(s.root_fd, rel) // bound on return
		if perr != .None {
			return {}, failed(perr)
		}
		// Decided now: after a publication the old names and inodes no longer tell.
		bound_dest := s.bound && same_destination(s.root_fd, rel, cand, s.rel, s.dir)
		// An unverified binding is only usable again after a reopen, also as a chosen destination.
		if s.save_blocked && bound_dest {
			return {}, failed(.Post_Publish)
		}
		if c := ask(s, s.host.confirm_save_path, abs); c != .Accept {
			return {}, decline_outcome(c, s.host.confirm_save_path == nil)
		}
		if cand.exists {
			if c := ask(s, s.host.confirm_overwrite, abs); c != .Accept {
				return {}, decline_outcome(c, s.host.confirm_overwrite == nil)
			}
		}
		again, gerr := probe_target(s.root_fd, rel)
		if gerr != .None {
			return {}, failed(gerr)
		}
		if !probe_same(again, cand) {
			return {}, failed(.Changed)
		}
		owned, oerr := strings.clone(rel, s.allocator)
		if oerr != nil {
			return {}, failed(.Allocation)
		}
		p = Pending {
			op         = .Save_As_Existing if cand.exists else .Save_As_Create,
			save_as    = true,
			bound_dest = bound_dest,
			rel        = owned,
			dir        = cand.dir,
			expect     = cand.ident,
		}
		if cand.exists {
			// Authorization is complete. Only now are the target contents read, and these
			// bytes are the only ones the replacement is compared with.
			bytes, rd := read_target(s.root_fd, rel, cand.dir, cand.ident, s.allocator)
			if rd != .None {
				delete(p.rel, s.allocator)
				return {}, failed(rd)
			}
			p.expect_bytes = string(bytes)
		}
	}
	text := ed.engine_text(s.engine)
	if len(text) > MAX_FILE_BYTES {
		free_pending(s, &p)
		return {}, failed(.Too_Large)
	}
	data, derr := strings.clone(text, s.allocator)
	if derr != nil {
		free_pending(s, &p)
		return {}, failed(.Allocation)
	}
	id := next_save_ticket()
	if id == 0 {
		delete(data, s.allocator)
		free_pending(s, &p)
		return {}, failed(.Stale)
	}
	p.active = true
	p.id = id
	p.gen = s.generation
	p.data = data
	s.pending = p
	t = Ticket{owner = s, id = p.id, gen = p.gen}
	return t, Outcome{kind = .Pending, status = "Saving", ticket = t}
}

// finish_save validates the ticket, then commits the captured bytes. A rejected ticket
// has no effect at all. Any ticket that reaches the disk step is consumed.
finish_save :: proc(s: ^Session, t: Ticket) -> Outcome {
	if !s.ready || s.closed {
		return failed(.Closed)
	}
	if s.in_dispatch {
		return failed(.Reentrant)
	}
	s.in_dispatch = true
	defer s.in_dispatch = false
	out := finish_inner(s, t)
	publish_title(s)
	s.status = out.status
	return out
}

@(private)
finish_inner :: proc(s: ^Session, t: Ticket) -> Outcome {
	pd := &s.pending
	if !ticket_valid(pd.active, pd.id, pd.gen, t.id, t.gen, t.owner == rawptr(s)) {
		return failed(.Stale)
	}
	p := pd^
	pd^ = {}
	defer free_pending(s, &p)
	replace := p.op != .Save_As_Create
	requested := Op.Save
	if p.save_as {
		requested = .Save_As_Existing if replace else .Save_As_Create
	}
	// A current-binding save also needs the binding it was authorized for to be intact.
	target_ok := p.save_as || (s.bound && s.rel == p.rel && s.ident == p.expect && s.dir == p.dir && !s.save_blocked)
	if !write_authorized(true, p.op, requested, target_ok) {
		return failed(.Not_Permitted)
	}
	// Everything fallible except the disk step happens first.
	fresh, ferr := strings.clone(p.data, s.engine.allocator)
	if ferr != nil {
		return failed(.Allocation)
	}
	staged: ^ed.Engine
	if p.save_as {
		lang := hl.language_from_filename(basename(p.rel))
		if lang != ed.engine_language(s.engine) {
			staged = new(ed.Engine, s.allocator) or_else nil
			if staged == nil {
				delete(fresh, s.engine.allocator)
				return failed(.Allocation)
			}
			if e := ed.engine_clone(staged, s.engine, s.allocator, s.map_allocator); e != .None {
				free(staged, s.allocator)
				delete(fresh, s.engine.allocator)
				return failed(.Allocation if e == .Out_Of_Memory else .Engine)
			}
			if e := ed.engine_set_language(staged, lang); e != .None {
				drop_engine(s, staged)
				delete(fresh, s.engine.allocator)
				return failed(.Engine)
			}
		}
	}
	plan := Plan {
		rel          = p.rel,
		dir          = p.dir,
		replace      = replace,
		expect       = p.expect,
		expect_bytes = p.expect_bytes if p.op == .Save_As_Existing else ed.engine_clean_baseline(s.engine),
	}
	ident, werr := publish_target(s.root_fd, plan, p.data, &s.faults, s.allocator)
	if werr != .None {
		drop_engine(s, staged)
		delete(fresh, s.engine.allocator)
		if werr == .Post_Publish && p.bound_dest {
			s.save_blocked = true
		}
		return failed(werr)
	}
	// Publish. No allocation or fallible step remains.
	if staged != nil {
		drop_engine(s, s.engine)
		s.engine = staged
	}
	e := s.engine
	if len(e.clean_baseline) > 0 {
		delete(e.clean_baseline, e.allocator)
	}
	e.clean_baseline = fresh
	if p.save_as {
		delete(s.rel, s.allocator)
		s.rel = p.rel
		p.rel = ""
		s.bound = true
		s.save_blocked = false
	}
	s.dir = p.dir
	s.ident = ident
	if is_dirty(ed.engine_text(e), e.clean_baseline) {
		return done("Saved (newer edits unsaved)")
	}
	return done("Saved")
}

// ---------------------------------------------------------------------------
// Dispatch

dispatch :: proc(s: ^Session, cmd: Command) -> Outcome {
	if !s.ready || s.closed {
		return failed(.Closed)
	}
	if s.in_dispatch {
		return failed(.Reentrant)
	}
	s.in_dispatch = true
	defer s.in_dispatch = false
	out := dispatch_inner(s, cmd)
	if out.err != .None || out.kind != .Pending {
		s.status = out.status
	}
	publish_title(s)
	return out
}

// Commands that replace the document or write are rejected while a save is pending.
@(private)
needs_idle :: proc(cmd: Command) -> bool {
	switch _ in cmd {
	case Cmd_New, Cmd_Open, Cmd_Open_Named, Cmd_Save, Cmd_Save_As, Cmd_Shortcut:
		return true
	case Cmd_Close, Cmd_Set_Vim, Cmd_Vim_Key, Cmd_Paste:
		return false
	}
	return false
}

@(private)
dispatch_inner :: proc(s: ^Session, cmd: Command) -> Outcome {
	if s.pending.active && needs_idle(cmd) {
		return failed(.Busy)
	}
	switch c in cmd {
	case Cmd_New:
		return run_new(s)
	case Cmd_Open:
		return run_open(s)
	case Cmd_Open_Named:
		return run_open_named(s, c.path)
	case Cmd_Save:
		return run_save(s, .Save, "")
	case Cmd_Save_As:
		return run_save(s, .Save_As, c.suggested)
	case Cmd_Close:
		return run_close(s, c.force)
	case Cmd_Set_Vim:
		if err := ed.engine_set_vim_enabled(s.engine, c.enabled); err != .None {
			return failed(.Engine)
		}
		return done("Vim on" if c.enabled else "Vim off")
	case Cmd_Vim_Key:
		return run_vim_key(s, c.key, c.ctrl)
	case Cmd_Paste:
		return run_paste(s, c.text)
	case Cmd_Shortcut:
		switch c.key {
		case 'n':
			return run_new(s)
		case 'o':
			return run_open(s)
		case 's':
			return run_save(s, .Save_As if c.shift else .Save, "")
		}
		return Outcome{kind = .Unsupported, status = "Unsupported shortcut"}
	}
	return Outcome{kind = .Unsupported, status = "Unsupported command"}
}

@(private)
run_new :: proc(s: ^Session) -> Outcome {
	if ok, out := guard_discard(s); !ok {
		return out
	}
	return do_new(s)
}

@(private)
run_open :: proc(s: ^Session) -> Outcome {
	if ok, out := guard_discard(s); !ok {
		return out
	}
	return do_open_picked(s)
}

@(private)
run_open_named :: proc(s: ^Session, path: string) -> Outcome {
	if ok, out := guard_discard(s); !ok {
		return out
	}
	return do_open_named(s, path)
}

@(private)
run_save :: proc(s: ^Session, kind: Save_Kind, suggested: string) -> Outcome {
	// The caller already holds the dispatch flag, so the inner halves of begin_save and
	// finish_save run back to back with no host edit in between.
	t, out := begin_save_inner(s, kind, suggested)
	if out.kind != .Pending {
		return out
	}
	return finish_inner(s, t)
}

@(private)
run_close :: proc(s: ^Session, force: bool) -> Outcome {
	// Pending work is judged against live bytes. Approval cancels it, a veto keeps it.
	if ok, out := guard_discard(s, force); !ok {
		return out
	}
	free_pending(s, &s.pending)
	s.closed = true
	return Outcome{kind = .Done, close = .Approved, status = "Closing"}
}
