package emaki_terminal

import "base:runtime"
import "core:strings"
import "../document"
import "../vim"

// ---------------------------------------------------------------------------
// Output staging

// Stream budget before the diagnostic headroom. The decoded text of one
// submission never exceeds MAX_CLEAN_BYTES plus the prompt.
@(private)
STREAM_LIMIT :: uint(MAX_CLEAN_BYTES - 3 * MAX_DIAGNOSTIC_BYTES - len(TRUNCATION_MARKER) - 2)

// build_output decodes `lead`, stdout, stderr, the diagnostic and the truncation
// marker into `d`, then appends `prompt` (when nonempty). stdout always finishes
// before stderr, each with a fresh pen; stderr and diagnostics start with the error
// pen. A missing final LF is added when the output is nonempty. The decoder must
// be freshly initialized with max_out = STREAM_LIMIT.
@(private)
build_output :: proc(
	d: ^Decoder,
	lead: string,
	stdout, stderr, diagnostic: string,
	flagged_truncation: bool,
	prompt: string,
) -> Error {
	truncated := flagged_truncation
	out_s := stdout
	if len(out_s) > MAX_STREAM_BYTES {
		out_s = out_s[:MAX_STREAM_BYTES]
		truncated = true
	}
	err_s := stderr
	if len(err_s) > MAX_STREAM_BYTES {
		err_s = err_s[:MAX_STREAM_BYTES]
		truncated = true
	}
	diag := diagnostic
	if len(diag) > MAX_DIAGNOSTIC_BYTES {
		diag = diag[:MAX_DIAGNOSTIC_BYTES]
		truncated = true
	}

	if lead != "" {
		decoder_literal(d, lead, Pen{})
	}
	decoder_begin(d, Pen{})
	decoder_feed(d, transmute([]u8)out_s)
	decoder_finish(d)
	decoder_begin(d, pen_error())
	decoder_feed(d, transmute([]u8)err_s)
	decoder_finish(d)

	// A partial scalar seals the streams. Reserve separate space for the
	// diagnostic (up to three bytes per input byte), marker and final LF.
	stream_cut := d.truncated
	d.truncated = false
	d.max_out = uint(MAX_CLEAN_BYTES)
	if diag != "" {
		decoder_literal(d, diag, pen_error())
	}
	if truncated || stream_cut || d.truncated || d.runs_truncated {
		if len(d.out) > 0 && d.out[len(d.out) - 1] != '\n' {
			decoder_literal(d, "\n", Pen{})
		}
		decoder_literal(d, TRUNCATION_MARKER, pen_error())
	}
	if len(d.out) > 0 && d.out[len(d.out) - 1] != '\n' {
		decoder_literal(d, "\n", Pen{})
	}
	if d.failed {
		return .Out_Of_Memory
	}
	d.truncated = d.truncated || stream_cut
	if prompt != "" {
		if _, aerr := append(&d.out, ..transmute([]u8)prompt); aerr != nil {
			return .Out_Of_Memory
		}
	}
	return .None
}

@(private)
new_decoder :: proc(d: ^Decoder, allocator: runtime.Allocator) {
	decoder_init(d, STREAM_LIMIT, MAX_SPANS_PER_SUBMISSION, allocator)
}

// append_output publishes the staged output at EOF: it reserves span storage,
// extends the document (the last fallible step) and then records the spans with
// absolute offsets. P and the caret move to the new EOF. On error nothing changed.
@(private)
append_output :: proc(s: ^Session, d: ^Decoder) -> Error {
	if d.failed {
		return .Out_Of_Memory
	}
	if s.revision == max(u64) {
		return .Overflow
	}
	if rerr := reserve(&s.spans, len(s.spans) + len(d.runs)); rerr != nil {
		return .Out_Of_Memory
	}
	n := document.document_len(&s.doc)
	applied, derr := document.document_apply_edit(&s.doc, document.edit_make(n, n, string(d.out[:])))
	if derr != .None {
		return from_doc_error(derr)
	}
	if !applied {
		return .Invalid_Input
	}
	for r in d.runs {
		append(&s.spans, Span{n + r.from, n + r.to, r.pen})
	}
	s.revision += 1
	s.prompt_start = document.document_len(&s.doc)
	s.selection = document.selection_cursor(s.prompt_start)
	return .None
}

// Return to Ready Insert at EOF with transient input reset.
@(private)
finish_request :: proc(s: ^Session) {
	force_insert(s)
	drop_browse(s)
	s.owner = .Ordinary
	s.phase = .Ready
	s.live_kind = .None
	s.accepted += 1
}

// ---------------------------------------------------------------------------
// Submission

@(private)
Submit_Plan :: enum u8 {
	Empty,
	Clear,
	Local_Error,
	Run,
	Change_Dir,
}

@(private)
Submit_Stage :: struct {
	hist:   string,
	req:    Request,
	prompt: string,
	dec:    Decoder,
	dec_ok: bool,
	newdoc: document.Document,
}

@(private)
stage_free :: proc(st: ^Submit_Stage, a: runtime.Allocator) {
	delete(st.hist, a)
	if st.req.allocator.procedure != nil {
		request_destroy(&st.req)
	}
	delete(st.prompt, a)
	if st.dec_ok {
		decoder_destroy(&st.dec)
	}
	if st.newdoc.ready {
		document.document_destroy(&st.newdoc)
	}
	st^ = {}
}

// session_submit is the only way to accept the editable tail. `delivery` is a fresh
// strictly increasing serial minted by the host for one unmodified, non-repeat
// Return command event; it is consumed whether or not the submit is accepted.
//
// It succeeds only from a focused Ready session in Insert mode with ordinary input
// ownership and no Vim prompt. Atomic outcomes (design.md): blank line, exact
// `clear`, bare `cd` without a home directory, or one owned Request. The Request
// must be released with request_destroy (or handed to a runner that does).
session_submit :: proc(s: ^Session, delivery: u64) -> (req: Request, status: Submit_Status, err: Error) {
	check(s)
	fresh := delivery > s.last_delivery
	if fresh {
		s.last_delivery = delivery
	}
	if !fresh {
		return {}, .Rejected_Delivery, .None
	}
	if s.phase != .Ready {
		return {}, .Rejected_Phase, .None
	}
	if !s.focused {
		return {}, .Rejected_Focus, .None
	}
	if s.owner != .Ordinary {
		return {}, .Rejected_Owner, .None
	}
	snap := vim.snapshot(&s.vim)
	if snap.has_prompt {
		return {}, .Rejected_Prompt, .None
	}
	if snap.mode != .Insert {
		return {}, .Rejected_Mode, .None
	}

	a := s.allocator
	cmd := trim_command(session_input(s))
	if len(cmd) > MAX_COMMAND_BYTES || s.revision == max(u64) {
		return {}, .Failed, .Overflow
	}

	plan: Submit_Plan
	path := ""
	switch {
	case cmd == "":
		plan = .Empty
	case cmd == "clear":
		plan = .Clear
	case cmd == "cd":
		if s.home != "" {
			plan = .Change_Dir
			path = s.home
		} else {
			plan = .Local_Error
		}
	case strings.has_prefix(cmd, "cd "):
		plan = .Change_Dir
		path = strings.trim_space(cmd[3:])
	case:
		plan = .Run
	}
	// Dispatch needs one revision for the submit and one for its eventual result.
	if (plan == .Run || plan == .Change_Dir) && (s.next_serial == max(u64) || s.revision > max(u64) - 2) {
		return {}, .Failed, .Overflow
	}
	if plan == .Clear && s.epoch == max(u64) {
		return {}, .Failed, .Overflow
	}

	st: Submit_Stage
	staged := false
	defer if !staged {
		stage_free(&st, a)
	}
	e: Error

	if plan != .Empty {
		st.hist, e = clone_str(cmd, a)
		if e != .None {
			return {}, .Failed, e
		}
		if rerr := reserve(&s.history, len(s.history) + 1); rerr != nil {
			return {}, .Failed, .Out_Of_Memory
		}
	}
	switch plan {
	case .Run, .Change_Dir:
		st.req.allocator = a
		st.req.kind = .Run if plan == .Run else .Change_Dir
		st.req.generation = s.generation
		st.req.serial = s.next_serial
		if st.req.command, e = clone_str(cmd, a); e != .None {
			return {}, .Failed, e
		}
		if st.req.cwd, e = clone_str(s.cwd, a); e != .None {
			return {}, .Failed, e
		}
		if plan == .Change_Dir {
			if st.req.path, e = clone_str(path, a); e != .None {
				return {}, .Failed, e
			}
		}
		new_decoder(&st.dec, a)
		st.dec_ok = true
		if e = build_output(&st.dec, "\n", "", "", "", false, ""); e != .None {
			return {}, .Failed, e
		}
	case .Empty, .Local_Error:
		if st.prompt, e = make_prompt(s.cwd, a); e != .None {
			return {}, .Failed, e
		}
		new_decoder(&st.dec, a)
		st.dec_ok = true
		diag := "cd: HOME not set" if plan == .Local_Error else ""
		if e = build_output(&st.dec, "\n", "", "", diag, false, st.prompt); e != .None {
			return {}, .Failed, e
		}
	case .Clear:
		if st.prompt, e = make_prompt(s.cwd, a); e != .None {
			return {}, .Failed, e
		}
		if derr := document.document_init(&st.newdoc, st.prompt, a); derr != .None {
			return {}, .Failed, from_doc_error(derr)
		}
	}

	// Commit. Only the last fallible step (document growth) can still fail.
	if plan == .Clear {
		document.document_swap_contents(&s.doc, &st.newdoc)
		clear(&s.spans)
		s.revision += 1
		s.epoch += 1
		s.prompt_start = document.document_len(&s.doc)
		s.selection = document.selection_cursor(s.prompt_start)
	} else {
		if aerr := append_output(s, &st.dec); aerr != .None {
			return {}, .Failed, aerr
		}
	}
	if st.hist != "" {
		append(&s.history, st.hist)
		st.hist = ""
	}
	drop_browse(s)
	switch plan {
	case .Run, .Change_Dir:
		req = st.req
		st.req = {}
		s.next_serial += 1
		s.issued += 1
		s.live_serial = req.serial
		s.live_kind = req.kind
		s.phase = .Running
		status = .Dispatched
	case .Empty:
		status = .Empty
	case .Clear:
		status = .Cleared
	case .Local_Error:
		status = .Local_Error
	}
	staged = true
	stage_free(&st, a)
	return req, status, .None
}

// ---------------------------------------------------------------------------
// Completion, cancellation, retirement and close

// session_complete accepts the result of the live request. Only Running with the
// exact generation, serial and kind is accepted. Anything else is released by the
// caller and changes nothing. A resource failure leaves the session Running and the
// Completion untouched so the host may retry without redispatching.
session_complete :: proc(s: ^Session, c: Completion) -> (Complete_Status, Error) {
	check(s)
	if s.phase == .Closed {
		return .Closed, .None
	}
	if s.phase != .Running {
		return .Wrong_Phase, .None
	}
	if c.generation != s.generation || c.serial != s.live_serial {
		return .Stale, .None
	}
	if c.kind != s.live_kind {
		return .Wrong_Kind, .None
	}

	a := s.allocator
	diagnostic := c.diagnostic
	new_cwd := ""
	if c.kind == .Change_Dir {
		if c.cwd != "" && valid_cwd(c.cwd) {
			cerr: Error
			new_cwd, cerr = clone_str(c.cwd, a)
			if cerr != .None {
				return .Failed, cerr
			}
		} else if diagnostic == "" {
			diagnostic = "cd: failed"
		}
	}
	cleanup := true
	defer if cleanup {
		delete(new_cwd, a)
	}

	prompt_cwd := new_cwd if new_cwd != "" else s.cwd
	prompt, perr := make_prompt(prompt_cwd, a)
	if perr != .None {
		return .Failed, perr
	}
	// A replacement cwd must leave the next prompt usable. Retain the old
	// directory and finish the request with the normal invalid-cwd result.
	if new_cwd != "" && s.accept_row != nil && !s.accept_row(prompt, "", "", "") {
		delete(prompt, a)
		delete(new_cwd, a)
		new_cwd = ""
		if diagnostic == "" {
			diagnostic = "cd: failed"
		}
		prompt, perr = make_prompt(s.cwd, a)
		if perr != .None {
			return .Failed, perr
		}
	}
	defer delete(prompt, a)

	d: Decoder
	new_decoder(&d, a)
	defer decoder_destroy(&d)
	truncated := c.stdout_truncated || c.stderr_truncated
	if e := build_output(&d, "", c.stdout, c.stderr, diagnostic, truncated, prompt); e != .None {
		return .Failed, e
	}
	if e := append_output(s, &d); e != .None {
		return .Failed, e
	}

	if new_cwd != "" {
		delete(s.cwd, a)
		s.cwd = new_cwd
		cleanup = false
	}
	finish_request(s)
	return .Applied, .None
}

// session_cancel revokes the live request's authority and asks the runner to stop
// it (the returned Stop). From Ready, Cancelling or Closed it does nothing.
session_cancel :: proc(s: ^Session) -> (stop: Stop, changed: bool) {
	check(s)
	if s.phase != .Running {
		return {}, false
	}
	s.phase = .Cancelling
	return Stop{true, s.generation, s.live_serial}, true
}

// session_retire acknowledges that the cancelled worker has retired. It appends the
// cancellation diagnostic and exactly one prompt and returns to Ready Insert.
// Racing results from the cancelled request are not accepted by session_complete.
session_retire :: proc(s: ^Session, generation, serial: u64) -> (Complete_Status, Error) {
	check(s)
	if s.phase == .Closed {
		return .Closed, .None
	}
	if s.phase != .Cancelling {
		return .Wrong_Phase, .None
	}
	if generation != s.generation || serial != s.live_serial {
		return .Stale, .None
	}
	a := s.allocator
	prompt, perr := make_prompt(s.cwd, a)
	if perr != .None {
		return .Failed, perr
	}
	defer delete(prompt, a)
	d: Decoder
	new_decoder(&d, a)
	defer decoder_destroy(&d)
	if e := build_output(&d, "", "", "", CANCEL_DIAGNOSTIC, false, prompt); e != .None {
		return .Failed, e
	}
	if e := append_output(s, &d); e != .None {
		return .Failed, e
	}
	finish_request(s)
	return .Applied, .None
}

// session_close is absorbing and idempotent. It invalidates the live identity and
// returns the Stop the runner must honor (active only if a request was live). No
// prompt or redraw follows. The caller then drains and joins the worker.
session_close :: proc(s: ^Session) -> Stop {
	check(s)
	if s.phase == .Closed {
		return {}
	}
	stop: Stop
	if s.phase == .Running || s.phase == .Cancelling {
		stop = Stop{true, s.generation, s.live_serial}
	}
	s.phase = .Closed
	s.live_kind = .None
	s.owner = .Ordinary
	s.focused = false
	vim.blur(&s.vim)
	return stop
}
