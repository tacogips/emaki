#+build darwin
package emaki_workspace_host

import cf "../caret_follow"
import watch "../diagram_watch"
import eh "../element_host"
import va "../view_access"

// Central workspace assembly: five core panes in one live Gekko strip window.
// The portable routing/lease decisions live in ./decision; this package owns
// the platform adapters. See design.md (frozen) and implementation.md.

import "base:runtime"
import "core:strings"
import strip "../strip"
import re "../rich_editor"
import rt "../rich_tools"
import rh "../recovery_host"
import carousel "../strip_controller"
import sw "../strip_window"
import hl "../highlight"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import paths "../../vendor/gekko/paths"
import window "../../vendor/gekko/window"
import dec "./decision"

import page "../page"

MAX_PANES :: 9
SLOTS :: 2

Error :: enum u8 {
	None,
	Invalid,
	No_Pane,
	Stale,
	Busy,
	Limit,
	Allocation,
	Component,
	Render,
	GPU,
	Timeout,
}

Kind :: enum u8 {
	Code,
	Document,
	Rich,
	Draw,
	Diagram,
	Reader,
	Catalog,
	Scans, // reader-only view of Config.scans, independent of the PDF Reader
	Stream, // composer history and input, fed by the host callbacks
}

Pane_Kind :: proc(k: Kind) -> carousel.Pane_Kind {
	switch k {
	case .Code:
		return .Code_Editor
	case .Document:
		return .Document_View
	case .Rich:
		return .Rich_Editor
	case .Draw:
		return .Draw_Canvas
	case .Reader: return .Pdf_Reader
	case .Catalog: return .Pdf_Catalog
	case .Scans: return .Page_Images
	case .Stream: return .Custom
	case .Diagram:
		return .Diagram_Canvas
	}
	return .Custom
}

// How a Document pane reads doc_text and later plain replacements.
Doc_Format :: enum u8 {Markdown, Djot}

// Pane_Spec is one ordered pane definition. Only the seed fields for its
// kind are read. Strings are copied by init.
Pane_Spec :: struct {
	kind:        Kind,
	title:       string,
	width:       strip.Width_Spec,
	code_text:   string, // Code
	language:    hl.Language_Id,
	vim:         bool, // Code: the start value
	wrap:        bool, // Code: soft wrap at start
	doc_text:    string, // Document
	doc_format:  Doc_Format, // Document
	rich_text:   string, // Rich
	diagram_libraries: []string, // Diagram: copied by init
	diagram_ops: string, // Diagram: literal apply_ops batch JSON
}

Observer :: struct {
	user: rawptr,
	// Called on the UI thread when effective focus moves to a pane.
	focus: proc(user: rawptr, index: int, key: u64),
	// Called on the UI thread for each Command-Enter delivered to a Code pane.
	// The Rust CodeEditorEvent::Submitted carried no payload and no text is
	// inserted. A repeated key submits again.
	submitted: proc(user: rawptr, index: int, key: u64),
	// Called on the UI thread for each keyboard submission the Rich editor
	// reports. The Rust RichEditorEvent::Submitted carried no payload. A repeated
	// key submits again. Do not reenter the host or mutate the workspace.
	rich_submitted: proc(user: rawptr, index: int, key: u64),
	// One committed Stream submission. text is borrowed until the callback
	// returns. Only stream_start, stream_append and stream_finish may be called
	// from here.
	stream_submitted: proc(user: rawptr, index: int, key: u64, id: u64, text: string),
	// Timed work after a submission or stream_start. Runs on the UI thread at
	// the service cadence until it returns false. now is in milliseconds. The
	// same three calls are allowed.
	stream_service: proc(user: rawptr, key: u64, now: u64) -> bool,
}

Config :: struct {
	recovery: rh.Config,
	code_path: string,
	// Optional immutable Markdown PDF grants, borrowed through destroy.
	// With no provider Document and Rich retain literal seed text.
	embeds: eh.Provider,
	// Borrow until destroy. Reader and Catalog must be adjacent, in that order.
	book: page.Page_Source,
	// Borrow until destroy. Required and nonempty exactly when a Scans pane exists.
	// The workspace never owns, copies or reopens it.
	scans: page.Page_Source,
	// Borrow user until destroy. Only an omitted board selects AppKit.
	// Missing operations on an explicit board remain unavailable.
	clipboard: Maybe(re.Clipboard),
	requested_title: string, // exact case-sensitive; unknown falls back to first live row
	observer:        Observer,
	// Consumer command map: Cmd+<digit> (1-based digit) returns that pane
	// title in display order, or "" to ignore. Nil selects spec order.
	title_for_digit: proc(user: rawptr, digit: int) -> string,
	user:            rawptr,
	// Optional local movie shown in the Rich pane as an inline video element.
	// init copies it. It needs a Rich pane. The caller validates the path.
	video:           string,
	// The Rich pane gets a toolbar, pictures, drawings and quotes from the Reader.
	rich_editing:    bool,
	// Borrow user until destroy. Unset selects the native file sheet in a window run.
	rich_chooser:    rt.Chooser,
}

Window_Options :: struct {
	title:  string,
	width:  f64,
	height: f64,
	smoke:  bool,
	smoke_installer: window.Class_Installer,
	smoke_frame: proc(ws: ^Workspace, frame: window.Frame) -> window.Frame,
	// Phases the fixture requires an inert observation for, unattended only.
	inert_required: dec.Inert_Phases,
	// Bounded driver hooks (smoke / offscreen), supplied by the consumer.
	tick:    proc(ws: ^Workspace, app: ^sw.App, now: u64) -> bool,
	verdict: proc(ws: ^Workspace, app: ^sw.App, r: window.Result) -> bool,
}

Report :: struct {
	window_failure: window.Failure,
	cleanup_failed: bool,
	submitted: int,
	finished:  int,
	failed:    int,
	released:  int, // pane destroy callbacks observed
	first_err: Error,
}

Observation :: struct {
	index:    int,
	key:      u64,
	host_id:  sw.Pane_Id,
	kind:     Kind,
	title:    string,
	tier:     int,
	selected: bool,
	effective_focus: bool,
	held:     bool,
	issued:   u64,
	retired:  u64,
	debt:     int,
}

Frame_Scope :: struct {
	valid:    bool,
	cmd:      ^gm.Command,
	pass:     ^gm.Pass,
	renderer: ^gm.Renderer,
	tp:       ^gtext.Painter,
	target:   paths.Target,
	metrics:  window.Metrics,
	slot:     int, // physical strip slot (0 or 1), -1 offscene
	seq:      u32,
	prior_frames: int,
}

Render_Fault :: struct {
	key: u64,
	id: sw.Pane_Id,
	slot: int,
	sequence: u32,
	incarnation: u64,
	occupancy: int,
}

Staged_Click :: struct {
	owner: ^Pane_Box,
	down: sw.Pointer_Event,
	pair: carousel.Replay_Pair,
	replay: int,
	generation, interval: u64,
}

Workspace :: struct {
	recovery: Workspace_Recovery,
	save_note: u64,
	hop_note: u64,
	follow: cf.Follow,
	book: Book,
	scans: Book,
	click: Staged_Click,
	admitted_clicks: u64,
	published_metrics: window.Metrics,
	render_fault: Render_Fault,
	refused_pane: string,
	driver: Window_Options,
	startup: Startup_State,
	allocator: runtime.Allocator,
	cfg:       Config,
	specs:     []Pane_Spec,
	middle: Middle_Pan,
	pinch_owner: Pinch_Owner,
	pinch_key: u64,
	boxes:     [MAX_PANES]^Pane_Box,
	nboxes:    int,
	dec_storage: [MAX_PANES]dec.Pane,
	dec_keys:  [MAX_PANES]u64,
	st:        dec.State,
	pointer: Pointer_State,
	modal_ok:  bool, // decision storage published

	app:        ^sw.App,
	attached:   bool,
	init_entered, close_returned: bool,
	closed:     bool,
	failed:     bool,
	first_err:  Error,
	frame:      Frame_Scope,
	metrics:    window.Metrics,
	have_metrics: bool,
	metrics_suspended: bool,
	metrics_revision: u64,
	schedule: Schedule,
	published, retry_display: bool,
	published_generation: u64,

	text_client: Text_Client,
	destroys:    int,

	// A Reader selection not yet inserted into the Rich pane, owned.
	quote: string,
	access: va.Access,
	access_dirty: bool,

	// Rich IME state.
	ime_pending_detach: bool,
	ime_registered:     bool,

	// Scripted runs never touch the shared clipboard. unattended additionally
	// means the session is driven by Gekko's service hook with no AppKit timer.
	silent, unattended: bool,
	inert: Inert,
}

fail :: proc(ws: ^Workspace, e: Error) {
	if ws == nil {
		return
	}
	if !ws.failed {
		ws.first_err = e
	}
	ws.failed = true
	if ws.app != nil {
		sw.host_fail(&ws.app.host)
	}
}

// init validates specs (at most one of each core kind, titles present),
// copies retained strings and creates stable pane boxes. The caller keeps
// ws at a stable address until destroy; no copy after init.
init :: proc(ws: ^Workspace, cfg: Config, specs: []Pane_Spec, allocator := context.allocator) -> Error {
	if ws == nil || allocator.procedure == nil {
		return .Invalid
	}
	if ws.modal_ok {
		return .Busy
	}
	if (cfg.embeds.acquire == nil) != (cfg.embeds.drop == nil) {return .Invalid}
	if len(specs) == 0 || len(specs) > MAX_PANES {
		return .Invalid
	}
	seen: bit_set[Kind; u16]
	for s in specs {
		if len(s.title) == 0 || !utf8_valid(s.title) {
			return .Invalid
		}
		if int(s.kind) > int(Kind.Stream) {
			return .Invalid
		}
		if s.kind == .Scans && (cfg.scans.table == nil || page.page_source_page_count(cfg.scans) == 0) {
			return .Invalid
		}
		if s.kind in seen {
			return .Invalid
		}
		seen += {s.kind}
		if s.kind == .Diagram && len(s.diagram_ops) == 0 {
			return .Invalid
		}
		if len(s.diagram_libraries) > 0 {
			if s.kind != .Diagram || len(s.diagram_libraries) > watch.MAX_PATHS {return .Invalid}
			for path, i in s.diagram_libraries {
				if watch.validate_path(path) != .None {return .Invalid}
				for previous in s.diagram_libraries[:i] {
					if path == previous {return .Invalid}
				}
			}
		}
		if err := width_ok(s.width); err != .None {
			return err
		}
	}
	for s, i in specs {
		if s.kind == .Reader && (cfg.book.table == nil || i+1 >= len(specs) || specs[i+1].kind != .Catalog) {return .Invalid}
		if s.kind == .Catalog && (i == 0 || specs[i-1].kind != .Reader) {return .Invalid}
	}
	if cfg.video != "" && .Rich not_in seen {return .Invalid}
	ws^ = Workspace{allocator = allocator, cfg = cfg}
	// Replaced by an owned copy below. Unwind must never free the caller string.
	ws.cfg.video = ""
	completed := false
	defer if !completed {
		init_unwind(ws)
	}
	allocated, alloc_err := make([]Pane_Spec, len(specs), allocator)
	if alloc_err != nil {
		return .Allocation
	}
	ws.specs = allocated
	video, video_ok := clone_str(cfg.video, allocator)
	if !video_ok {
		return .Allocation
	}
	ws.cfg.video = video
	for &dst, i in ws.specs {
		src := specs[i]
		// Do not put borrowed strings in the owned array: a later clone can
		// fail, and unwind must only free allocations made by this workspace.
		dst.kind = src.kind
		dst.width = src.width
		dst.language = src.language
		dst.vim = src.vim
		dst.wrap = src.wrap
		dst.doc_format = src.doc_format
		ok: bool
		dst.title, ok = clone_str(src.title, allocator)
		if !ok {
			return .Allocation
		}
		dst.code_text, ok = clone_str(src.code_text, allocator)
		if !ok {
			return .Allocation
		}
		dst.doc_text, ok = clone_str(src.doc_text, allocator)
		if !ok {
			return .Allocation
		}
		dst.rich_text, ok = clone_str(src.rich_text, allocator)
		if !ok {
			return .Allocation
		}
		if len(src.diagram_libraries) != 0 {
			paths, err := make([]string, len(src.diagram_libraries), allocator)
			if err != nil {return .Allocation}
			dst.diagram_libraries = paths
			for path, j in src.diagram_libraries {
				paths[j], ok = clone_str(path, allocator)
				if !ok {return .Allocation}
			}
		}
		dst.diagram_ops, ok = clone_str(src.diagram_ops, allocator)
		if !ok {
			return .Allocation
		}
	}
	// Decision storage: keys 1..n in spec order, first selected.
	for i in 0 ..< len(specs) {
		ws.dec_keys[i] = u64(i + 1)
	}
	sel: u64 = 1 if len(specs) > 0 else 0
	ws.st = dec.init(ws.dec_storage[:len(specs)], ws.dec_keys[:len(specs)], sel)
	for &p, i in ws.st.panes {p.bridge_gone = specs[i].kind != .Rich && specs[i].kind != .Code && specs[i].kind != .Stream}
	ws.modal_ok = true
	// Initial focus choice (before any driver cycles).
	if len(specs) > 0 {
		row_storage: [MAX_PANES]dec.Row
		rows := row_storage[:len(specs)]
		for &r, i in rows {
			r = dec.Row{ws.dec_keys[i], ws.specs[i].title}
		}
		chosen := dec.choose(cfg.requested_title, rows)
		ws.st.selected = chosen
	}
	for i in 0 ..< len(specs) {
		box, err := box_new(ws, i)
		if err != .None {
			return err
		}
		ws.boxes[ws.nboxes] = box
		ws.nboxes += 1
	}
	workspace_recovery_bind(ws)
	completed = true
	return .None
}

// Called only before publication to the host, including partial string and
// component initialization. Resetting permits a subsequent init attempt.
init_unwind :: proc(ws: ^Workspace) {
	for b in ws.boxes[:ws.nboxes] {
		if b != nil {
			when STARTUP_FIXTURE {ws.startup.local[b.spec_index] += 1}
			box_destroy_local(b)
		}
	}
	for &s in ws.specs {
		delete(s.title, ws.allocator)
		delete(s.code_text, ws.allocator)
		delete(s.doc_text, ws.allocator)
		delete(s.rich_text, ws.allocator)
		delete(s.diagram_ops, ws.allocator)
		for path in s.diagram_libraries {delete(path, ws.allocator)}
		delete(s.diagram_libraries, ws.allocator)
	}
	delete(ws.specs, ws.allocator)
	delete(ws.cfg.video, ws.allocator)
	quote_release(ws)
	ws^ = Workspace{}
}

width_ok :: proc(w: strip.Width_Spec) -> Error {
	switch w.kind {
	case .Fixed:
		if w.fixed == 0 {
			return .Invalid
		}
	case .Proportion:
		if w.den == 0 || w.num == 0 {
			return .Invalid
		}
	case:
		return .Invalid
	}
	return .None
}

utf8_valid :: proc(s: string) -> bool {
	// core:unicode/utf8 is imported lazily by helpers below.
	return utf8_valid_str(s)
}

clone_str :: proc(s: string, a: runtime.Allocator) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	c := strings.clone(s, a)
	return c, len(c) == len(s)
}

// destroy frees detached, drained storage. Harmless on zero storage;
// Busy while attached or while any pane still owes a lease.
destroy :: proc(ws: ^Workspace) -> Error {
	if ws == nil || !ws.modal_ok {
		return .None
	}
	if ws.attached {
		return .Busy
	}
	service_retirements(ws)
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && (b.registered || b.lease_debt > 0) {
			return .Busy
		}
	}
	if !workspace_recovery_destroy(ws) {return .Busy}
	for b in ws.boxes[:ws.nboxes] {
		if b != nil {
			when STARTUP_FIXTURE {ws.startup.local[b.spec_index] += 1}
			box_destroy_local(b)
		}
	}
	for &s in ws.specs {
		delete(s.title, ws.allocator)
		delete(s.code_text, ws.allocator)
		delete(s.doc_text, ws.allocator)
		delete(s.rich_text, ws.allocator)
		delete(s.diagram_ops, ws.allocator)
		for path in s.diagram_libraries {delete(path, ws.allocator)}
		delete(s.diagram_libraries, ws.allocator)
	}
	delete(ws.specs, ws.allocator)
	delete(ws.cfg.video, ws.allocator)
	quote_release(ws)
	ws^ = Workspace{}
	return .None
}

// close requests shutdown once. Native close drains and destroys panes.
close :: proc(ws: ^Workspace) {
	if ws == nil || !ws.modal_ok || ws.closed {
		return
	}
	// A failed host asks to close once, so a refused commit may not hold it open.
	forced := ws.failed || (ws.app != nil && ws.app.host.failed)
	if owner := ws.text_client.owner; owner != nil && !text_pinned(owner) && !settle_mark(ws) && !forced {return}
	rh.end(&ws.recovery.guard)
	middle_stop(ws)
	ws.closed = true
	ws.ime_pending_detach = true
	if !validate_held_capture(ws) {fail(ws,.Component)}
	_ = dec.apply(&ws.st,.shutdown,0,0,0,0)
	if ws.app != nil {
		sw.host_close(&ws.app.host)
		drain_pointer(ws,sw.now_ms(ws.app))
		if ws.app.win != nil {
			window.request_close(ws.app.win)
		}
	}
}

box_index_of_key :: proc(ws: ^Workspace, key: u64) -> int {
	for b, i in ws.boxes[:ws.nboxes] {
		if b != nil && b.spec_index == i && ws.dec_keys[i] == key {
			return i
		}
	}
	return -1
}

box_of_key :: proc(ws: ^Workspace, key: u64) -> ^Pane_Box {
	i := box_index_of_key(ws, key)
	if i < 0 {
		return nil
	}
	return ws.boxes[i]
}

rich_box :: proc(ws: ^Workspace) -> ^Pane_Box {
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && b.kind == .Rich {
			return b
		}
	}
	return nil
}

// Before attachment, spec order is display order. Exclude closed and
// destroyed panes so a title lookup cannot select a stale entry.
rows_now :: proc(ws: ^Workspace, buf: []dec.Row) -> []dec.Row {
	n := 0
	for b, i in ws.boxes[:ws.nboxes] {
		if n == len(buf) {
			break
		}
		if b == nil || b.spec_index != i || !dec.live(&ws.st, ws.dec_keys[i]) {
			continue
		}
		buf[n] = dec.Row{ws.dec_keys[i], ws.specs[i].title}
		n += 1
	}
	return buf[:n]
}

observe :: proc(ws: ^Workspace, out: []Observation) -> int {
	if ws == nil || !ws.modal_ok {
		return 0
	}
	n := min(len(out), ws.nboxes)
	for i in 0 ..< n {
		b := ws.boxes[i]
		p := dec.pane_of(&ws.st, ws.dec_keys[i])
		out[i] = Observation {
			index           = i,
			key             = ws.dec_keys[i],
			host_id         = b.host_id if b != nil else 0,
			kind            = ws.specs[i].kind,
			title           = ws.specs[i].title,
			tier            = p.tier,
			selected        = ws.st.selected == ws.dec_keys[i],
			effective_focus = dec.focus(&ws.st) == ws.dec_keys[i],
			held            = ws.st.held == ws.dec_keys[i],
			issued          = p.issued,
			retired         = p.retired,
			debt            = dec.debt(p),
		}
	}
	return n
}

// focus resolves the pane location immediately, focuses its column and
// steps within the column stack if needed. Never uses host_open_pane.
focus :: proc(ws: ^Workspace, key: u64, now: u64) -> Error {
	if ws == nil || !ws.modal_ok {
		return .Invalid
	}
	idx := box_index_of_key(ws, key)
	if idx < 0 {
		return .No_Pane
	}
	b := ws.boxes[idx]
	if ws.closed || !dec.live(&ws.st, key) {
		return .Stale
	}
	if ws.app == nil && !b.registered {
		// Pre-attach: remember the choice for attach.
		ws.st.selected = key
		return .None
	}
	if ws.app == nil || !b.registered {
		return .Stale
	}
	h := &ws.app.host
	loc, ok := carousel.pane_location(&h.ctl, b.host_id)
	if !ok {
		return .Stale
	}
	if owner := ws.text_client.owner; owner != nil && owner != b && !text_pinned(owner) && !settle_mark(ws) {return .Busy}
	if st := sw.host_command(h, strip.cmd_focus_column(loc.column), now); st != .Ok {
		return .Component
	}
	// If the focused pane of that column is not this pane, step to it.
	snap, sok := carousel.snapshot(&h.ctl)
	if !sok || !snap.has_focus_pane {
		return .Stale
	}
	if snap.focus_pane != b.host_id {
		count, cok := carousel.column_panes(&h.ctl, loc.column)
		if !cok {
			return .Stale
		}
		have: i64 = -1
		for ci in 0 ..< count {
			if id, iok := carousel.column_pane(&h.ctl, loc.column, ci); iok && id == snap.focus_pane {
				have = i64(ci)
			}
		}
		step := i64(loc.index) - have
		if have < 0 {
			return .Stale
		}
		if step != 0 && sw.host_command(h, strip.cmd_focus_pane_step(step), now) != .Ok {
			return .Component
		}
	}
	snap, sok = carousel.snapshot(&h.ctl)
	if !sok || !snap.has_focus_pane || snap.focus_pane != b.host_id {
		return .Stale
	}
	_ = dec.apply(&ws.st,.select,key,0,0,0)
	sw.host_damage(h)
	return .None
}

// focus_title resolves an exact title (first match wins, fallback first).
focus_title :: proc(ws: ^Workspace, title: string, now: u64) -> Error {
	if ws == nil || !ws.modal_ok {
		return .Invalid
	}
	row_buf: [MAX_PANES]dec.Row
	rows := rows_now(ws, row_buf[:])
	key := dec.choose(title, rows)
	if key == 0 {
		return .No_Pane
	}
	return focus(ws, key, now)
}

// with_frame is handled by native wrappers; this validates and installs
// the scope for one synchronous draw encode on both paths.
frame_begin :: proc(ws: ^Workspace, cmd: ^gm.Command, pass: ^gm.Pass, renderer: ^gm.Renderer, tp: ^gtext.Painter, target: paths.Target, m: window.Metrics, slot: int, seq: u32) -> bool {
	if ws.frame.valid {
		return false
	}
	if ws.app == nil || !ws.have_metrics || ws.metrics != m {return false}
	ws.frame = Frame_Scope{prior_frames=ws.app.host.cnt.frames, valid = true, cmd = cmd, pass = pass, renderer = renderer, tp = tp, target = target, metrics = m, slot = slot, seq = seq}
	return true
}

frame_end :: proc(ws: ^Workspace) {
	scope := ws.frame
	ws.frame = Frame_Scope{slot = -1}
	if ws.app == nil || !scope.valid || !ws.have_metrics || scope.metrics != ws.metrics {return}
	h := &ws.app.host
	if h.cnt.frames == scope.prior_frames {return}
	ws.published = false
	if !h.hits_ok || h.failed || ws.failed || ws.closed {return}
	for b in ws.boxes[:ws.nboxes] {
		if b == nil || !b.registered || b.dead {continue}
		i := sw.find_rec(h,b.host_id)
		if i < 0 {continue}
		rec := &h.recs[i]
		if !rec.used || rec.dying || rec.user != b || !rec.has_tier || !rec.has_placed || rec.tier == .Offscreen {continue}
		pl := rec.placed
		if pl.generation != h.hits_gen || pl.id != b.host_id {return}
		b.placement, b.has_placement = pl,true
		compute_bands(b,pl)
		if b.kind == .Code && rec.drawn && pl.visible && !dec.rect_empty(b.body_clip) && !code_layout_adapter(b,pl) {
			pane_note(b, "Code layout rejected")
			sw.host_refuse_pane(h, b.host_id, sw.now_ms(ws.app))
			return
		}
		if b.kind == .Rich && rec.drawn && pl.visible && !dec.rect_empty(rich_clip(b, pl)) && b.panel.vp.metrics != ws.metrics {
			if text_pinned(b) {return}
			if !rich_configure(b,pl) {
				sw.host_refuse_pane(h, b.host_id, sw.now_ms(ws.app))
				return
			}
		}
	}
	ws.published, ws.published_generation, ws.published_metrics = true,h.hits_gen,ws.metrics
	if !h.anim {ws.access_dirty = true}
}

// current_metrics returns the last validated window metrics, if any.
current_metrics :: proc(ws: ^Workspace) -> (window.Metrics, bool) {
	return ws.metrics, ws.have_metrics && !ws.metrics_suspended
}

validate_window_metrics :: proc(m: window.Metrics) -> (ok: bool, zero: bool) {
	if m.pixel_w < 0 || m.pixel_h < 0 || !finite64(m.width) || !finite64(m.height) ||
	   !finite64(m.scale) || m.width < 0 || m.height < 0 {return false, false}
	if m.pixel_w == 0 || m.pixel_h == 0 || m.width == 0 || m.height == 0 {
		return false, true
	}
	ok = sw.metrics_ok(sw.metrics_in(m)) && dec.metrics_bounds_ok(m.width, m.height, m.scale, m.pixel_w, m.pixel_h, {f64(m.pixel_w) / m.width, f64(m.pixel_h) / m.height})
	return ok, false
}
