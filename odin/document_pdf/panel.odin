#+build darwin
// Package document_pdf mounts the interactive PDF embeds of pdf_embed on the native
// document host. One Panel owns a document_host Host with its native Surface and one
// pdf_embed Embeds value, lays PDF slots out in document coordinates, draws them into the
// same composited target as the text and routes pointer input. It owns no renderer, cache
// or reader registry. The caller lends them until close succeeds.
//
// Contract in design.md. Everything runs on one owner thread. A re-entrant call gets .Busy.
//
// Draw protocol, all on the owner thread:
//
//   draw      preflights the frame, encodes text and PDF into the caller's target through
//             the native Surface and returns a token. An error before the encoder opens
//             cleans up by itself and returns a zero token. An error after it returns the
//             token and the caller must discard its command, then call discard.
//   submit    registers the PDF handles with the command before the caller commits it.
//   committed tells the Surface the command was committed.
//   settle    reports the terminal status. Only a successful and current completion
//             answers display = true and enables PDF input for that frame.
package document_pdf

import "base:runtime"
import "core:math"
import "core:strings"
import dh "../document_host"
import dn "../document_host/native"
import eh "../element_host"
import page "../page"
import pc "../pdf_cache"
import pe "../pdf_embed"
import rd "../pdf_reader"
import rich "../rich"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"

Error :: enum u8 {
	None,
	Invalid, // nil receiver, bad argument or a value outside the accepted range
	Busy, // re-entry, an outstanding draw or pending GPU work
	Closed, // not open or closing
	Stale, // token, capture or frame of an older generation
	No_Frame, // no displayed current frame
	Disagree, // the Host and the embeds do not hold the same document
	Hidden,
	Host, // the document host refused
	Embed, // pdf_embed refused
	Native, // the native surface refused
	Draw, // the frame failed as a whole
	Overflow, // a counter is exhausted
	Out_Of_Memory,
	Partial, // a later registration failed. Commit solely to drain, then settle
}

Config :: struct {
	renderer:     ^gpu.Renderer,
	text_painter: ^text.Painter,
	gpu:          ^rd.Gpu,
	provider:     eh.Provider,
	cache:        ^pc.Page_Bitmap_Cache,
	registry:     ^rd.Registry,
	derive:       pe.Derive,
	allocator:    runtime.Allocator,
}

// Layout places the panel in target space. The origin and the pane are whole points.
Layout :: struct {
	width, height: i32, // pane local viewport of the document
	scale:         f32, // device pixel ratio, informational for books
	origin:        [2]i64, // target space position of the document top left
	pane:          Maybe(Irect), // target space clip, absent for the whole target
}

Slot_State :: enum u8 {
	Unresolved,
	Ready,
	Fallback, // a diagnosed missing, corrupt or out-of-range resource
}

Placement :: struct {
	full:    Irect,
	visible: Irect,
	ready:   bool, // this frame carries a PDF
}

Entry :: struct {
	id:         u64,
	kind:       string, // owned
	payload:    string, // owned
	state:      Slot_State,
	token:      pe.Token,
	vis_on:     bool,
	pre:        Placement, // the frame being drawn
	shown:      Placement, // the displayed frame
	handle:     pe.Frame_Handle,
	has_handle: bool,
	drawn:      bool,
	failed:     bool,
}

Capture_Id :: struct {
	serial, generation: u64,
}

Capture_State :: struct {
	active:   bool,
	id:       Capture_Id,
	entry_id: u64,
	token:    pe.Token,
	cap:      pe.Capture,
}

Draw_Token :: struct {
	seq:        u64,
	generation: u64,
}

Draw_State :: struct {
	active:     bool,
	in_encode:  bool,
	submitted:  bool, // the PDF handles are registered with the command
	committed:  bool,
	drain_only: bool, // a registration failed: never display
	failed:     bool,
	token:      Draw_Token,
	stamp:      dh.Stamp,
	lifetime:   u64,
	epoch:      u64,
	target:     ^gpu.Texture,
	logical:    [2]f64,
	pixels:     [2]int,
}

Stats :: struct {
	draws, displayed, refused_stale, discarded, fallbacks, provider_calls: int,
}

Panel :: struct {
	self:      ^Panel,
	cfg:       Config,
	allocator: runtime.Allocator,
	host:      dh.Host,
	surface:   dn.Surface,
	embeds:    pe.Embeds,
	eh_host:   eh.Host,
	has_eh:    bool,
	rev:       u64,
	reported:  bool,
	entries:   [dynamic]Entry,
	source:    string, // owned copy of the displayed Markdown
	layout:    Layout,
	has_layout: bool,
	bound:      bool, // a document is bound, so the native surface can take metrics
	visible:   bool,
	agree:     bool, // the Host and the embeds committed the same document
	retry:     bool, // a partial commit waits for retry
	generation: u64,
	exhausted: bool,
	shown:     bool,
	shown_stamp: dh.Stamp,
	dirty:     bool,
	redraw:    bool,
	closing:   bool,
	released:  bool,
	busy:      bool,
	cap_serial: u64,
	capture:   Capture_State,
	draw_state: Draw_State,
	stats:     Stats,
}

// Pointer_Result reports one routed pointer event. A selection is owned by the caller,
// who runs page.selection_destroy.
Pointer_Result :: struct {
	consumed:     bool,
	redraw:       bool,
	capture:      Capture_Id, // set by a consumed down that starts a gesture
	selection:    Maybe(page.Selection_Extracted),
	activated:    Maybe(u32),
	page_changed: Maybe(u32),
	host:         dh.Result,
	err:          Error,
}

// ---------------------------------------------------------------------------
// Lifecycle

// enter takes the single owner flag. A closing panel still lets an outstanding draw
// finish, which is why the draw protocol passes draining.
@(private)
enter :: proc(p: ^Panel, draining := false) -> Error {
	if p == nil {
		return .Invalid
	}
	if p.self != p {
		return .Closed
	}
	if p.busy {
		return .Busy
	}
	if p.closing && !draining {
		return .Closed
	}
	if p.exhausted {
		return .Overflow
	}
	p.busy = true
	return .None
}

@(private)
leave :: proc(p: ^Panel) {
	p.busy = false
}

// open composes the Host, its native Surface and the embeds. A failure unwinds every
// earlier step in reverse and leaves p zero.
open :: proc(p: ^Panel, cfg: Config) -> Error {
	if p == nil {
		return .Invalid
	}
	if p.self != nil {
		return .Busy
	}
	if cfg.renderer == nil || cfg.text_painter == nil || cfg.gpu == nil || cfg.allocator.procedure == nil || cfg.provider.acquire == nil || cfg.provider.drop == nil {
		return .Invalid
	}
	p^ = {}
	p.cfg = cfg
	p.allocator = cfg.allocator
	if dh.host_init(&p.host) != .None {
		p^ = {}
		return .Host
	}
	if dn.surface_init(&p.surface, &p.host, dn.Providers{user = p, custom = custom_draw}) != .None {
		dh.host_destroy(&p.host)
		p^ = {}
		return .Native
	}
	if dn.surface_attach(&p.surface, cfg.renderer, cfg.text_painter) != .None {
		dn.surface_destroy(&p.surface)
		dh.host_destroy(&p.host)
		p^ = {}
		return .Native
	}
	if pe.init(&p.embeds, cfg.allocator, cfg.provider, cfg.cache, cfg.registry, cfg.derive, cfg.gpu) != .None {
		dn.surface_destroy(&p.surface)
		dh.host_destroy(&p.host)
		p^ = {}
		return .Embed
	}
	h, herr := pe.open(&p.embeds)
	if herr != .None {
		pe.destroy(&p.embeds)
		dn.surface_destroy(&p.surface)
		dh.host_destroy(&p.host)
		p^ = {}
		return .Embed
	}
	p.eh_host, p.has_eh = h, true
	p.entries = make([dynamic]Entry, 0, 0, cfg.allocator)
	p.visible = true
	p.generation = 1
	p.self = p
	return .None
}

@(private)
entry_free :: proc(p: ^Panel, e: ^Entry) {
	delete(e.kind, p.allocator)
	delete(e.payload, p.allocator)
}

@(private)
entries_free :: proc(p: ^Panel, list: ^[dynamic]Entry) {
	for &e in list {
		entry_free(p, &e)
	}
	delete(list^)
	list^ = nil
}

@(private)
cancel_capture :: proc(p: ^Panel) {
	if p.capture.active {
		pe.cancel(&p.embeds, p.capture.token)
	}
	p.capture = {}
}

// invalidate retires every displayed frame, gesture and receipt of the previous
// generation at once and asks for a redraw. The counter never wraps.
@(private)
invalidate :: proc(p: ^Panel) {
	cancel_capture(p)
	p.shown = false
	p.dirty = false
	p.redraw = true
	g, ok := advance_generation(p.generation)
	if !ok {
		p.exhausted = true
		return
	}
	p.generation = g
}

@(private)
fresh :: proc(p: ^Panel, generation: u64, stamp: dh.Stamp) -> bool {
	if p.self != p || p.closing || !p.agree || !p.visible || p.exhausted {
		return false
	}
	if !receipt_valid(Receipt{generation = generation}, Receipt{generation = p.generation}) {
		return false
	}
	_, ok := dh.frame(&p.host, stamp)
	return ok
}

// generation returns the current panel generation.
generation :: proc(p: ^Panel) -> u64 {
	return p.generation if p != nil else 0
}

// redraw_requested reports and clears the redraw request.
redraw_requested :: proc(p: ^Panel) -> bool {
	if p == nil || p.self != p {
		return false
	}
	r := p.redraw
	p.redraw = false
	return r
}

// has_frame tells whether a displayed current frame can receive PDF input.
has_frame :: proc(p: ^Panel) -> bool {
	return p != nil && p.self == p && p.shown && fresh(p, p.generation, p.shown_stamp)
}

// capturing tells whether a consumed PDF gesture is in progress.
capturing :: proc(p: ^Panel) -> bool {
	return p != nil && p.self == p && p.capture.active
}

// draw_outstanding tells whether a draw waits for settle or discard.
draw_outstanding :: proc(p: ^Panel) -> bool {
	return p != nil && p.self == p && p.draw_state.active
}

// is_open tells whether the panel is open and not yet destroyed.
is_open :: proc(p: ^Panel) -> bool {
	return p != nil && p.self == p
}

// is_visible reports the panel visibility.
is_visible :: proc(p: ^Panel) -> bool {
	return p != nil && p.self == p && p.visible
}

stats :: proc(p: ^Panel) -> Stats {
	return p.stats if p != nil else {}
}

// ---------------------------------------------------------------------------
// Document and geometry

@(private)
embed_err :: proc(e: pe.Error) -> Error {
	#partial switch e {
	case .None:
		return .None
	case .Busy:
		return .Busy
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Overflow:
		return .Overflow
	case .Stale:
		return .Stale
	}
	return .Embed
}

@(private)
build_keys :: proc(p: ^Panel, list: []Entry) -> []eh.Key {
	keys := make([]eh.Key, len(list), context.temp_allocator)
	for e, i in list {
		keys[i] = eh.Key{e.id, e.kind, e.payload}
	}
	return keys
}

// report_entries reports every anchored key, including offscreen ones and the empty set,
// at a fresh embed revision.
@(private)
report_entries :: proc(p: ^Panel) -> Error {
	if p.rev == max(u64) {
		p.exhausted = true
		return .Overflow
	}
	p.rev += 1
	if err := pe.report(&p.embeds, p.eh_host, p.rev, build_keys(p, p.entries[:])); err != .None {
		return embed_err(err)
	}
	p.reported = true
	if !p.visible {
		// A report keeps the host visibility of the embeds: forward the hidden state.
		pe.set_host_visible(&p.embeds, p.eh_host, p.rev, false)
	}
	return .None
}

// replace stages Markdown, binds it to the Host and reports its PDF keys. Edits and undo
// are replacement snapshots. A rejected staging keeps the old pair. When only one owner
// commits, publication and input stay suppressed until retry succeeds from the owned input.
replace :: proc(p: ^Panel, markdown: string) -> Error {
	if err := enter(p); err != .None {
		return err
	}
	defer leave(p)
	md: eh.Markdown
	if merr := eh.markdown_init(&md, markdown, p.allocator); merr != .None {
		return .Invalid if merr == .Invalid else (.Overflow if merr == .Overflow else .Out_Of_Memory)
	}
	defer eh.markdown_destroy(&md)
	staged: [dynamic]Entry
	staged.allocator = p.allocator
	ok := false
	defer if !ok {
		entries_free(p, &staged)
	}
	for el in eh.markdown_elements(&md) {
		custom, is_custom := el.media.(rich.Custom)
		if !is_custom {
			return .Invalid
		}
		e := Entry{id = el.id}
		e.kind = strings.clone(custom.kind, p.allocator)
		e.payload = strings.clone(custom.payload, p.allocator)
		if _, aerr := append(&staged, e); aerr != nil {
			entry_free(p, &e)
			return .Out_Of_Memory
		}
	}
	source := strings.clone(markdown, p.allocator)
	committed := false
	defer if !committed {
		delete(source, p.allocator)
	}
	was_agree := p.agree
	r := dh.bind(&p.host, eh.markdown_source(&md))
	if r.err != .None {
		p.agree = was_agree
		return .Host
	}
	// The Host committed. The embeds still hold the old report until the next step.
	cancel_capture(p)
	// Frames prepared for an outstanding draw belong to the old entries. Abort them
	// now, since discard only reaches the entries that remain.
	abort_handles(p)
	old := p.entries
	p.entries = staged
	delete(p.source, p.allocator)
	p.source = source
	committed = true
	ok = true
	entries_free(p, &old)
	if !p.bound {
		p.bound = true
		if p.has_layout && dn.surface_resize(&p.surface, p.layout.width, p.layout.height, p.layout.scale) != .None {
			return .Native
		}
	}
	p.agree = false
	p.retry = true
	invalidate(p)
	if err := report_entries(p); err != .None {
		return err
	}
	p.agree = true
	p.retry = false
	return .None
}

// retry reports the owned entries again after a partial commit.
retry :: proc(p: ^Panel) -> Error {
	if err := enter(p); err != .None {
		return err
	}
	defer leave(p)
	if !p.retry {
		return .None
	}
	if err := report_entries(p); err != .None {
		return err
	}
	for &e in p.entries {
		e.state, e.token, e.vis_on = .Unresolved, {}, false
	}
	p.agree = true
	p.retry = false
	invalidate(p)
	return .None
}

// configure sets the viewport, scale, origin and pane. It invalidates every frame.
configure :: proc(p: ^Panel, l: Layout) -> Error {
	if err := enter(p); err != .None {
		return err
	}
	defer leave(p)
	if l.width < 1 || l.height < 1 || !(l.scale > 0) || l.scale > 16 || math.is_nan(l.scale) || math.is_inf(l.scale) {
		return .Invalid
	}
	if l.origin.x < -COORD_LIMIT || l.origin.x > COORD_LIMIT || l.origin.y < -COORD_LIMIT || l.origin.y > COORD_LIMIT {
		return .Invalid
	}
	if pane, has := l.pane.?; has && (!irect_valid(pane) || irect_empty(pane)) {
		return .Invalid
	}
	// The Host cannot accept metrics before a document is bound. replace applies them.
	if p.bound && dn.surface_resize(&p.surface, l.width, l.height, l.scale) != .None {
		return .Native
	}
	dn.surface_set_fit(&p.surface, true)
	p.layout, p.has_layout = l, true
	invalidate(p)
	return .None
}

// set_visible hides or shows the whole panel. Hide invalidates immediately and forwards
// host visibility. Show needs a fresh layout and draw.
set_visible :: proc(p: ^Panel, visible: bool) -> Error {
	if err := enter(p); err != .None {
		return err
	}
	defer leave(p)
	if p.visible == visible {
		return .None
	}
	p.visible = visible
	invalidate(p)
	// A host visibility change advances the input generation of every mounted slot, so
	// the tokens held so far are stale. The next draw resolves the keys again.
	for &e in p.entries {
		if e.state == .Ready {
			e.state, e.vis_on = .Unresolved, false
		}
	}
	if p.reported {
		if err := pe.set_host_visible(&p.embeds, p.eh_host, p.rev, visible); err != .None {
			return embed_err(err)
		}
	}
	return .None
}

// poll drains finished GPU work and reports the number of leases still pending.
poll :: proc(p: ^Panel) -> (left: int, err: Error) {
	if p == nil {
		return 0, .Invalid
	}
	if p.self != p {
		return 0, .Closed
	}
	if p.busy {
		return 0, .Busy
	}
	p.busy = true
	defer leave(p)
	n, perr := pe.poll(&p.embeds)
	return n, embed_err(perr)
}

// close closes admission, cancels any gesture, releases the embed host once and destroys
// the owners dependents first. A busy close keeps every owner for a retry.
close :: proc(p: ^Panel) -> Error {
	if p == nil {
		return .Invalid
	}
	if p.self != p {
		return .None
	}
	if p.busy {
		return .Busy
	}
	p.busy = true
	defer if p.self == p {
		p.busy = false
	}
	p.closing = true
	cancel_capture(p)
	p.shown = false
	if p.draw_state.active {
		return .Busy
	}
	if p.has_eh && !p.released {
		if err := pe.release(&p.embeds, p.eh_host); err != .None && err != .Stale {
			return embed_err(err)
		}
		p.released = true
	}
	left, perr := pe.poll(&p.embeds)
	if perr != .None || left > 0 {
		return .Busy
	}
	if dn.surface_destroy(&p.surface) != .None {
		return .Busy
	}
	if pe.destroy(&p.embeds) != .None {
		return .Busy
	}
	dh.host_destroy(&p.host)
	entries_free(p, &p.entries)
	delete(p.source, p.allocator)
	p^ = {}
	return .None
}

// ---------------------------------------------------------------------------
// Draw

@(private)
to_rect :: proc(r: Irect) -> gpu.Rect {
	return gpu.Rect{f64(r.x0), f64(r.y0), f64(r.x1 - r.x0), f64(r.y1 - r.y0)}
}

@(private)
to_embed_rect :: proc(r: Irect) -> pe.Rect {
	return pe.Rect{f32(r.x0), f32(r.y0), f32(r.x1 - r.x0), f32(r.y1 - r.y0)}
}

@(private)
find_entry :: proc(p: ^Panel, id: u64) -> ^Entry {
	for &e in p.entries {
		if e.id == id {
			return &e
		}
	}
	return nil
}

@(private)
abort_handles :: proc(p: ^Panel) {
	for &e in p.entries {
		if e.has_handle {
			pe.abort(&p.embeds, e.handle)
			e.has_handle = false
		}
	}
}

@(private)
reset_pre :: proc(p: ^Panel) {
	for &e in p.entries {
		e.pre = {}
		e.drawn, e.failed = false, false
	}
}

@(private)
hide_entry :: proc(p: ^Panel, e: ^Entry) {
	if e.state == .Ready && e.vis_on {
		pe.set_visible(&p.embeds, e.token, false)
		e.vis_on = false
	}
}

// diagnosed tells whether a prepare or layout error describes the resource itself, which
// draws the clipped placeholder instead of failing the frame.
@(private)
diagnosed :: proc(err: pe.Error) -> bool {
	#partial switch err {
	case .Backend, .Out_Of_Range, .Invalid, .No_Layout:
		return true
	}
	return false
}

// draw encodes the document into the caller's private target. See the package comment for
// the protocol that follows.
draw :: proc(p: ^Panel, dst: dn.Target, clear: gpu.Clear_Color) -> (tok: Draw_Token, err: Error) {
	if err = enter(p); err != .None {
		return
	}
	defer leave(p)
	if !p.agree || !p.has_layout {
		return {}, .Disagree
	}
	if !p.visible {
		return {}, .Hidden
	}
	if p.draw_state.active {
		return {}, .Busy
	}
	if dst.renderer != p.cfg.renderer || dst.pixels.x < 1 || dst.pixels.y < 1 || !(dst.logical.x >= 1) || !(dst.logical.y >= 1) ||
	   dst.logical.x != math.floor(dst.logical.x) || dst.logical.y != math.floor(dst.logical.y) || dst.logical.x > f64(COORD_LIMIT) || dst.logical.y > f64(COORD_LIMIT) {
		return {}, .Invalid
	}
	stamp, perr := dn.surface_prepare_published(&p.surface)
	if perr != .None {
		return {}, .Native
	}
	target_box := Irect{0, 0, i64(dst.logical.x), i64(dst.logical.y)}
	pane := p.layout.pane.? or_else target_box
	frame_clip := irect_intersect(pane, target_box)
	frame := dn.Panel_Frame {
		origin   = {f64(p.layout.origin.x), f64(p.layout.origin.y)},
		clip     = to_rect(frame_clip),
		has_clip = true,
	}
	panels, ferr := dn.surface_published_panels(&p.surface, frame)
	if ferr != .None {
		return {}, .Native
	}
	reset_pre(p)
	snap, snap_ok := dh.snapshot(&p.host)
	if !snap_ok {
		return {}, .Host
	}
	keep_clean := false
	defer if !keep_clean {
		abort_handles(p)
	}
	// Join raw and clipped media by unique ID.
	view := panels[len(panels) - 1].view
	for raw, i in view.raw_media {
		for other in view.raw_media[:i] {
			if other.id == raw.id {
				return {}, .Draw
			}
		}
		pub_found := false
		pub: Irect
		for m in view.media {
			if m.id == raw.id {
				if pub_found {
					return {}, .Draw
				}
				pub_found = true
				pub = Irect{i64(m.rect.x), i64(m.rect.y), i64(m.rect.x) + i64(m.rect.w), i64(m.rect.y) + i64(m.rect.h)}
			}
		}
		e := find_entry(p, raw.id)
		if e == nil {
			continue // a non PDF custom or another media element: the native host draws it
		}
		if !pub_found {
			continue
		}
		slot := Irect{i64(raw.rect.x), i64(raw.rect.y), i64(raw.rect.x) + i64(raw.rect.w), i64(raw.rect.y) + i64(raw.rect.h)}
		adm := admit_slot(slot, pub, pane, target_box, p.layout.origin.x, p.layout.origin.y)
		if !adm.ok {
			return {}, .Draw
		}
		e.pre = Placement{full = adm.full, visible = adm.visible}
	}
	// Prepare every visible slot before the encoder opens.
	for &e in p.entries {
		if irect_empty(e.pre.visible) {
			hide_entry(p, &e)
			continue
		}
		ctx := eh.Context{p.eh_host, p.rev, eh.Key{e.id, e.kind, e.payload}}
		if e.state == .Unresolved {
			res := pe.resolve(&p.embeds, ctx, 0)
			if res.ok {
				e.state, e.token = .Ready, res.resolved.token
			} else {
				e.state = .Fallback
			}
		}
		if e.state != .Ready {
			continue
		}
		if !e.vis_on {
			if serr := pe.set_visible(&p.embeds, e.token, true); serr != .None {
				return {}, embed_err(serr)
			}
			e.vis_on = true
		}
		slot_r, clip_r := to_embed_rect(e.pre.full), to_embed_rect(e.pre.visible)
		lerr: pe.Error
		if e.kind == "pdf-book" {
			ratio := f64(dst.pixels.x) / dst.logical.x
			ht := pe.Host_Target {
				logical = dst.logical,
				pixels = dst.pixels,
				clip = to_embed_rect(frame_clip),
			}
			lerr = pe.layout(&p.embeds, e.token, slot_r, clip_r, ratio, ht)
		} else {
			lerr = pe.layout(&p.embeds, e.token, slot_r, clip_r)
		}
		if lerr != .None {
			if diagnosed(lerr) {
				continue
			}
			return {}, embed_err(lerr)
		}
		v := e.pre.visible
		params := rd.Frame_Params {
			logical = dst.logical,
			pixels = dst.pixels,
			clip = gpu.Rect{f64(v.x0), f64(v.y0), f64(v.x1 - v.x0), f64(v.y1 - v.y0)},
		}
		h, herr := pe.prepare(&p.embeds, e.token, ctx, params)
		if herr != .None {
			if diagnosed(herr) || herr == .Pending {
				continue
			}
			return {}, embed_err(herr)
		}
		e.handle, e.has_handle, e.pre.ready = h, true, true
	}
	target := gpu.color_target(dst.pass)
	p.draw_state = Draw_State {
		active    = true,
		in_encode = true,
		token     = Draw_Token{generation = p.generation},
		stamp     = stamp,
		lifetime  = dh.lifetime(&p.host),
		epoch     = snap.source_epoch,
		target    = target,
		logical   = dst.logical,
		pixels    = dst.pixels,
	}
	seq, eerr := dn.surface_encode_published(&p.surface, dst, clear, 0, frame)
	p.draw_state.in_encode = false
	if eerr != .None {
		// Commands may already be encoded: the caller discards its command, then discard.
		p.draw_state.token.seq = 0
		p.draw_state.failed = true
		keep_clean = true
		return Draw_Token{generation = p.generation}, .Native if eerr != .Busy else .Busy
	}
	p.draw_state.token.seq = seq
	keep_clean = true
	for &e in p.entries {
		if e.pre.ready && !e.drawn {
			p.draw_state.failed = true
		}
		if e.failed {
			p.draw_state.failed = true
		}
	}
	p.stats.draws += 1
	if p.draw_state.failed {
		return p.draw_state.token, .Draw
	}
	return p.draw_state.token, .None
}

// custom_draw is the native Custom provider. It checks the preflight, calls pdf_embed
// exactly once per ready slot with the supplied encoder and color target, and answers
// Unsupported for diagnosed resource faults so the native placeholder appears.
@(private)
custom_draw :: proc(user: rawptr, request: ^dn.Block_Request, custom: rich.Custom) -> dn.Provider_Result {
	p := (^Panel)(user)
	if p == nil || p.self != p || request == nil {
		return .Failed
	}
	p.stats.provider_calls += 1
	d := &p.draw_state
	if !d.active || !d.in_encode {
		return .Failed
	}
	if custom.kind != "pdf-page" && custom.kind != "pdf-book" {
		return .Unsupported
	}
	if request.host_lifetime != d.lifetime || request.source_epoch != d.epoch || request.target == nil || request.target != d.target {
		return .Failed
	}
	e := find_entry(p, request.id)
	if e == nil || e.kind != custom.kind || e.payload != custom.payload || d.token.generation != p.generation {
		return .Failed
	}
	if request.media.slot != to_rect(e.pre.full) || request.media.clip != to_rect(e.pre.visible) || request.media.logical != d.logical || request.media.pixels != d.pixels {
		e.failed = true
		return .Failed
	}
	if !e.pre.ready || !e.has_handle {
		p.stats.fallbacks += 1
		return .Unsupported
	}
	if e.drawn {
		e.failed = true
		return .Failed
	}
	eerr, _ := pe.encode(&p.embeds, e.handle, request.encoder, request.target)
	if eerr != .None {
		e.failed = true
		if eerr == .Stale {
			e.has_handle = false
		}
		return .Failed
	}
	e.drawn = true
	return .Drawn
}

@(private)
token_ok :: proc(p: ^Panel, tok: Draw_Token) -> bool {
	d := &p.draw_state
	return d.active && !d.in_encode && tok.seq == d.token.seq && tok.generation == d.token.generation
}

// submit registers the PDF handles with the command before the caller commits it. A stale
// frame answers .Stale and the caller discards. When a later registration fails after an
// earlier one succeeded the answer is .Partial: commit the command only to drain the work
// registered so far, then settle. That target is never displayed.
submit :: proc(p: ^Panel, tok: Draw_Token, cmd: ^gpu.Command) -> Error {
	if err := enter(p, true); err != .None {
		return err
	}
	defer leave(p)
	d := &p.draw_state
	if !token_ok(p, tok) || d.committed || d.failed || d.submitted {
		return .Stale
	}
	if !fresh(p, d.token.generation, d.stamp) {
		p.stats.refused_stale += 1
		return .Stale
	}
	registered := 0
	for &e in p.entries {
		if !e.has_handle || !e.drawn {
			continue
		}
		if err := pe.submit(&p.embeds, e.handle, cmd); err != .None {
			if registered > 0 {
				d.drain_only = true
				d.submitted = true
				return .Partial
			}
			return embed_err(err) if err != .Stale else .Stale
		}
		e.has_handle = false
		registered += 1
	}
	d.submitted = true
	return .None
}

// committed tells the Surface that the command was committed.
committed :: proc(p: ^Panel, tok: Draw_Token) -> Error {
	if err := enter(p, true); err != .None {
		return err
	}
	defer leave(p)
	if !token_ok(p, tok) || p.draw_state.committed || !p.draw_state.submitted {
		return .Stale
	}
	if dn.surface_submitted(&p.surface, tok.seq) != .None {
		return .Native
	}
	p.draw_state.committed = true
	return .None
}

// discard drops an uncommitted frame. Call it after the caller discarded its command.
discard :: proc(p: ^Panel, tok: Draw_Token) -> Error {
	if p == nil || p.self != p {
		return .Closed
	}
	if p.busy {
		return .Busy
	}
	d := &p.draw_state
	if !d.active || d.in_encode || d.committed || tok.generation != d.token.generation || tok.seq != d.token.seq {
		return .Stale
	}
	p.busy = true
	defer leave(p)
	abort_handles(p)
	if tok.seq != 0 {
		dn.surface_abandoned(&p.surface, tok.seq)
	}
	p.draw_state = {}
	p.stats.discarded += 1
	return .None
}

// settle reports the terminal command status. It answers display = true only for a
// successful completion of a fully registered frame that is still current. Only then the
// caller exposes the target and PDF input is accepted for it.
settle :: proc(p: ^Panel, tok: Draw_Token, status: dn.Terminal) -> (display: bool, err: Error) {
	if err = enter(p, true); err != .None {
		return
	}
	defer leave(p)
	if !token_ok(p, tok) || !p.draw_state.committed {
		return false, .Stale
	}
	d := p.draw_state
	rerr := dn.surface_settle(&p.surface, tok.seq, status)
	abort_handles(p)
	p.draw_state = {}
	if rerr != .None && !(rerr == .Metal && status == .Failed) {
		return false, .Native
	}
	if status != .Completed || d.drain_only || d.failed {
		return false, .None
	}
	if !fresh(p, d.token.generation, d.stamp) {
		p.stats.refused_stale += 1
		return false, .None
	}
	for &e in p.entries {
		e.shown = e.pre
	}
	p.shown, p.shown_stamp, p.dirty = true, d.stamp, false
	p.stats.displayed += 1
	return true, .None
}

// ---------------------------------------------------------------------------
// Input

@(private)
input_ready :: proc(p: ^Panel) -> bool {
	return p.shown && fresh(p, p.generation, p.shown_stamp)
}

@(private)
local_point :: proc(p: ^Panel, x, y: f64) -> (lx, ly: f64, ok: bool) {
	if math.is_nan(x) || math.is_inf(x) || math.is_nan(y) || math.is_inf(y) {
		return 0, 0, false
	}
	return x - f64(p.layout.origin.x), y - f64(p.layout.origin.y), true
}

// hit finds the displayed ready PDF slot under a target point. The native media hit
// confirms the slot before text sees the point.
@(private)
hit :: proc(p: ^Panel, x, y: f64) -> ^Entry {
	lx, ly, ok := local_point(p, x, y)
	if !ok {
		return nil
	}
	slot, has := dn.surface_media_at_point(&p.surface, lx, ly)
	if !has {
		return nil
	}
	e := find_entry(p, slot.id)
	if e == nil || !e.shown.ready || e.state != .Ready {
		return nil
	}
	v := e.shown.visible
	if !irect_contains(v, i64(math.floor(x)), i64(math.floor(y))) {
		return nil
	}
	return e
}

@(private)
fill_input :: proc(p: ^Panel, res: ^Pointer_Result, in_: pe.Input) {
	res.consumed = in_.consumed
	res.activated = in_.activated
	res.page_changed = in_.page_changed
	res.selection = in_.selection
	if in_.dirty {
		p.dirty = true
		res.redraw = true
		p.redraw = true
	}
	if in_.err != .None {
		res.err = .Embed
	}
}

// pointer routes one pointer event given in target logical points. A down on a displayed
// PDF slot binds the consumed gesture to its capture and the panel generation. Move and
// up must name that capture, also outside the slot. Everything else goes to the native
// Surface with the panel origin subtracted.
pointer :: proc(p: ^Panel, phase: dh.Pointer_Phase, x, y: f64, shift := false, cap := Capture_Id{}) -> (res: Pointer_Result) {
	if err := enter(p); err != .None {
		res.err = err
		return
	}
	defer leave(p)
	if !p.agree {
		res.err = .Disagree
		return
	}
	if !input_ready(p) {
		res.err = .No_Frame
		return
	}
	if cap != (Capture_Id{}) || p.capture.active {
		if !p.capture.active || cap != p.capture.id || p.capture.id.generation != p.generation || phase == .Down {
			if p.capture.active && p.capture.id.generation != p.generation {
				cancel_capture(p)
			}
			res.err = .Stale
			return
		}
		in_: pe.Input
		if phase == .Drag {
			in_ = pe.move(&p.embeds, p.capture.token, p.capture.cap, f32(x), f32(y))
		} else {
			in_ = pe.up(&p.embeds, p.capture.token, p.capture.cap, f32(x), f32(y))
			p.capture = {}
		}
		fill_input(p, &res, in_)
		if in_.err != .None {
			cancel_capture(p)
		}
		return
	}
	lx, ly, ok := local_point(p, x, y)
	if !ok {
		res.err = .Invalid
		return
	}
	if phase == .Down {
		if e := hit(p, x, y); e != nil {
			in_ := pe.down(&p.embeds, e.token, f32(x), f32(y))
			fill_input(p, &res, in_)
			if in_.consumed && in_.capture != (pe.Capture{}) && in_.err == .None {
				if p.cap_serial == max(u64) {
					p.exhausted = true
					res.err = .Overflow
					pe.cancel(&p.embeds, e.token)
					return
				}
				p.cap_serial += 1
				p.capture = Capture_State{active = true, id = Capture_Id{p.cap_serial, p.generation}, entry_id = e.id, token = e.token, cap = in_.capture}
				res.capture = p.capture.id
			}
			if in_.consumed || in_.err != .None {
				return
			}
		}
	}
	r := dn.surface_pointer(&p.surface, phase, lx, ly, shift)
	res.host = r
	res.consumed = r.consumed
	if r.err != .None {
		res.err = .Host
	}
	if r.selection_changed || r.redraw {
		invalidate(p)
		res.redraw = true
	}
	return
}

// wheel forwards a vertical delta to a book under the point while it can scroll, then pans
// the document. A pan invalidates the frame.
wheel :: proc(p: ^Panel, x, y: f64, delta: f32) -> (res: Pointer_Result) {
	if err := enter(p); err != .None {
		res.err = err
		return
	}
	defer leave(p)
	if !p.agree {
		res.err = .Disagree
		return
	}
	if !input_ready(p) {
		res.err = .No_Frame
		return
	}
	if math.is_nan(f64(delta)) || math.is_inf(f64(delta)) {
		res.err = .Invalid
		return
	}
	if p.capture.active {
		res.err = .Stale
		return
	}
	if e := hit(p, x, y); e != nil && e.kind == "pdf-book" {
		dir: rd.Scroll_Dir = .Down if delta > 0 else .Up
		if pe.can_scroll(&p.embeds, e.token, dir) {
			in_ := pe.scroll(&p.embeds, e.token, delta, .Pixels)
			fill_input(p, &res, in_)
			if in_.consumed {
				p.dirty, p.redraw, res.redraw = true, true, true
				return
			}
		}
	}
	if derr := dn.surface_scroll(&p.surface, delta); derr != .None {
		res.err = .Host
		return
	}
	invalidate(p)
	res.consumed, res.redraw = true, true
	return
}

// choose_page selects the local page of a resolved book and requests a redraw. A choice
// that must wait for visibility or layout is kept by pdf_embed.
choose_page :: proc(p: ^Panel, id: u64, local: u32) -> Error {
	if err := enter(p); err != .None {
		return err
	}
	defer leave(p)
	e := find_entry(p, id)
	if e == nil || e.state != .Ready {
		return .Invalid
	}
	if p.capture.active {
		return .Stale
	}
	_, cerr := pe.choose_page(&p.embeds, e.token, local)
	if cerr != .None {
		return embed_err(cerr)
	}
	p.dirty, p.redraw = true, true
	return .None
}

// displayed_slot reports the index-th displayed PDF slot of the current frame, in target
// logical points. ready is false for a placeholder.
displayed_slot :: proc(p: ^Panel, index: int) -> (id: u64, visible: Irect, ready: bool, ok: bool) {
	if p == nil || p.self != p || !p.shown || index < 0 {
		return
	}
	n := 0
	for e in p.entries {
		if irect_empty(e.shown.visible) {
			continue
		}
		if n == index {
			return e.id, e.shown.visible, e.shown.ready, true
		}
		n += 1
	}
	return
}

// set_tool selects the pointer tool of a resolved slot of the displayed frame.
set_tool :: proc(p: ^Panel, id: u64, tool: rd.Tool) -> Error {
	if err := enter(p); err != .None {
		return err
	}
	defer leave(p)
	e := find_entry(p, id)
	if e == nil || e.state != .Ready {
		return .Invalid
	}
	return embed_err(pe.set_tool(&p.embeds, e.token, tool))
}

// displayed_slots reports the displayed PDF slot count, for hosts and tests.
displayed_slots :: proc(p: ^Panel) -> (n: int) {
	if p == nil || p.self != p {
		return 0
	}
	for e in p.entries {
		if e.shown.ready && p.shown {
			n += 1
		}
	}
	return
}
