#+build darwin
package emaki_workspace_host

import eh "../element_host"
import pb "../pdf_bridge"
import wv "./video"

import vsrc "../viewer_source"
import "base:runtime"
import sw "../strip_window"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import paths "../../vendor/gekko/paths"
import dec "./decision"
import cn "../composer/native"
import "./code_ime"
import el "../editable_lasso"
import editor "../editor"
import hp "../hop"
import editor_scene "../editor_scene"
import mv "../markup_view"
import native_doc "../document_host/native"
import doc_host "../document_host"
import rich_editor "../rich_editor"
import rich_paint "../rich_paint"
import rl "../rich_layout"
import "../code_rows"
import drawing "../drawing"
import drawing_input "../drawing_input"
import drawing_view "../drawing_view"
import graph "./diagram_pane"
import diagram_view "../diagram_view"
import ui "../../vendor/gekko/ui"

CHROME_BG :: [4]f32{0.13, 0.15, 0.20, 1}
CHROME_FOCUS :: [4]f32{0.36, 0.68, 1.0, 1}
CHROME_TEXT :: [4]f32{0.92, 0.93, 0.95, 1}
HINT_TEXT :: [4]f32{0.62, 0.66, 0.74, 1}
CHROME_INSET :: 6.0
CHROME_SIZE :: 12.0
CHROME_GAP :: 10.0
// Chrome tool buttons, shared by the Reader toolbar and the Lasso button.
TOOL_BG :: [4]f32{0.18, 0.22, 0.29, 1}
TOOL_SELECTED :: [4]f32{0.04, 0.24, 0.51, 1}
TOOL_PRESSED :: [4]f32{0.04, 0.12, 0.24, 1}
TOOL_INSET :: 2.0
TOOL_PAD :: 8.0
TOOL_SIZE :: 11.0

gesture_hint :: proc(k: Kind) -> string {
	switch k {
	case .Code:
		return "⌘⇧F format · Esc normal"
	case .Document:
		return "drag select · wheel scroll"
	case .Rich:
		return "click · type · Cmd-Z undo"
	case .Draw:
		return "drag draw · Space + drag pan · ⌘Z undo"
	case .Reader: return "↑ ↓ pages · wheel scroll"
	case .Catalog: return "Arrows select · Enter opens page"
	case .Scans: return "↑ ↓ scans · wheel scroll"
	case .Stream: return "⌘↩ send · drag select · ⌘J jump"
	case .Diagram:
		return "Space + drag · Scroll to zoom · F to fit"
	}
	return ""
}

// One physical Custom_Op slot's ticket and kind-specific frame storage.
Ticket_Slot :: struct {
	book: Book_Frame,
	box:    ^Pane_Box,
	kind:   Kind,
	serial, incarnation: u64,
	sequence: u32,
	doc_serial: u64, // Document correction presented by this attempt
	phys:   int,
	active: bool,
	// Draw (drawing_view)
	dv_frame: drawing_view.Frame,
	dv_sub:   drawing_view.Submission,
	// Diagram
	dg_sub:   diagram_view.Submission,
	// Rich
	rp_frame: rich_paint.Frame_Handle,
	rp_gen:   u64,
	rp_open:  bool,
	rp_ok:    bool,
}

// One bound Document presentation. Heap storage keeps the Surface's borrows of
// its Host stable while a replacement is staged beside it.
Doc_Pair :: struct {
	doc_host:     doc_host.Host,
	doc_markdown: eh.Markdown,
	doc_surface:  native_doc.Surface,
	doc_djot:     mv.View, // Djot panes only, borrowed by doc_surface
}

Pane_Box :: struct {
	input_viewport: ui.Rect,
	ws:         ^Workspace,
	spec_index: int,
	kind:       Kind,
	allocator:  runtime.Allocator,
	host_id:    sw.Pane_Id, // zero is a valid controller ID
	registered: bool,
	dead:       bool,

	tier:           sw.Tier,
	has_tier:       bool,
	focused:        bool,
	ime_held:       bool,
	placement:      sw.Placement,
	has_placement:  bool,
	chrome:         dec.Rect,
	status_rect:    dec.Rect,
	body:           dec.Rect,
	body_clip:      dec.Rect,
	layout_gen:     u64,

	lease_debt:  int,
	releasable:  bool,
	retiring, cleanup_failed: bool,
	destroyed:   bool,
	video:       ^wv.Mount, // Rich pane with Config.video only
	video_inserted: bool,
	kit:         ^Rich_Kit, // Rich pane with Config.rich_editing only
	slots:      [2]Ticket_Slot,
	renderer:    ^gm.Renderer,
	tp:          ^gtext.Painter,
	paths_painter: paths.Painter,
	has_pp:      bool,

	// Code
	shape_fault: Code_Shape_Fault, // zero in production
	eng:        editor.Engine,
	format_note: [128]u8,
	format_note_len: int,
	format_rev: u64,
	code_ready: bool,
	hop:        hp.Session,
	adapter:    editor_scene.Adapter,
	ui_win:     ui.Window,
	ui_ready:   bool,
	rows:       [dynamic]editor.Visible_Row,
	lines:      Code_Lines, // shaped layouts of drawn and queried lines
	wrap:       Code_Wrap,
	hl_rev:     u64,
	lasso:      Lasso_State, // optional editable lasso attachment (lasso.odin)
	ime:        code_ime.Binding, // Code text session and projection
	code_plan:       rl.Plan, // lasso publication of the displayed Code engine
	code_work:       rl.Workspace, // initialized on the first Code lasso projection
	code_work_ready: bool,

	// Document
	using shown: ^Doc_Pair, // Document panes only, replaced whole by reload_document
	doc_ready:  bool,
	doc_reload: vsrc.State, // producer version and retained scroll correction
	embeds: [2]^pb.Bridge,
	doc_source_text: string, // owned copy
	doc_drag:   bool,
	doc_lasso_done: bool, // the Surface pick holds an emitted stroke
	doc_pages: [dynamic]pb.Media_Page,
	doc_hop_refused: bool,
	doc_press: Page_Press,

	// Rich
	panel:      rich_editor.Panel,
	panel_ready: bool,
	bridge:     rich_editor.Bridge,
	bridge_up:  bool,
	session_attached: bool,
	rich_style: rich_editor.Style,
	rich_painters: [2]rich_paint.Painter,
	rp_ready:   [2]bool,

	// Draw
	doc:        drawing.Canvas_Doc,
	draw_ready: bool,
	ctrl:       drawing_input.Controller,
	draw_seeded: bool,

	stream: ^Stream_Box, // Stream panes only

	// Diagram
	graph: graph.Pane,

	// Draw and Diagram
	gesture: Canvas_Gesture,
	tools: Canvas_Tools,
	tool_rect: dec.Rect,

	capture_token, capture_interval: u64,
	space: Space_Arm,

}

box_new :: proc(ws: ^Workspace, index: int) -> (^Pane_Box, Error) {
	a := ws.allocator
	b, aerr := new(Pane_Box, a)
	if aerr != nil || b == nil {
		return nil, .Allocation
	}
	b.ws = ws
	b.spec_index = index
	b.kind = ws.specs[index].kind
	b.allocator = a
	b.slots[0].phys = 0
	b.slots[1].phys = 1
	for i in 0 ..< 2 {
		b.slots[i].box = b
		b.slots[i].kind = b.kind
	}
	b.rows = make([dynamic]editor.Visible_Row, 0, 32, a)
	spec := ws.specs[index]
	err: Error
	switch b.kind {
	case .Code:
		err = code_init(b, spec)
	case .Document:
		err = document_init(b, spec)
	case .Rich:
		err = rich_init(b, spec)
		if err == .None {err = video_attach(b)}
	case .Draw:
		err = draw_init(b, spec)
	case .Reader, .Catalog, .Scans:
	case .Stream:
		err = stream_init(b)
	case .Diagram:
		if !graph.init(&b.graph, spec.diagram_ops, ws.dec_keys[index], a, libraries = spec.diagram_libraries) {err = .Component}
	}
	if err == .None && !canvas_tools_init(b) {err = .Component}
	if err != .None {
		box_destroy_local(b)
		return nil, err
	}
	return b, .None
}

// Local teardown before host registration (or after host destroy callback).
box_destroy_local :: proc(b: ^Pane_Box) {
	if b == nil {
		return
	}
	middle_cancel(b)
	a := b.allocator
	switch b.kind {
	case .Code:
		lasso_teardown(b)
		if b.session_attached {
			// Best effort; native close detaches first in the live path.
			if !code_detach_session(b) {return}
		}
		if !code_ime.destroy(&b.ime) {return}
		code_lines_destroy(b)
		code_rows.destroy(&b.wrap.index)
		rl.plan_destroy(&b.code_plan)
		if b.code_work_ready {
			rl.workspace_destroy(&b.code_work)
			b.code_work_ready = false
		}
		if b.ui_ready {
			ui.window_close(&b.ui_win)
			b.ui_ready = false
		}
		hp.session_destroy(&b.hop)
		if b.code_ready {
			editor.engine_destroy(&b.eng)
			b.code_ready = false
		}
	case .Document:
		rich_destroy_painters(b)
		delete(b.doc_pages)
		if b.shown != nil {
			doc_pair_destroy(b, b.shown)
			b.shown, b.doc_ready, b.doc_lasso_done = nil, false, false
		}
		delete(b.doc_source_text, a)
	case .Rich:
		lasso_teardown(b)
		if b.session_attached {
			// Best effort; native close detaches first in the live path.
			if !rich_detach_session(b) {return}
		}
		if b.bridge_up {
			_ = rich_editor.bridge_destroy(&b.bridge)
			b.bridge_up = false
		}
		// The panel stays alive while the movie still has outstanding work.
		if !video_release(b, true) {return}
		if !kit_close(b) {return}
		rich_destroy_painters(b)
		if b.panel_ready {
			_ = rich_editor.destroy(&b.panel)
			b.panel_ready = false
		}
	case .Draw:
		for i in 0 ..< 2 {
			_ = drawing_view.frame_destroy(&b.slots[i].dv_frame)
		}
		if b.has_pp {
			paths.painter_destroy(&b.paths_painter)
			b.has_pp = false
		}
		if b.draw_ready {
			drawing_input.destroy(&b.ctrl)
			drawing.canvas_destroy(&b.doc)
			b.draw_ready = false
		}
	case .Reader, .Catalog, .Scans:
	case .Stream:
		if !stream_destroy_box(b) {return}
	case .Diagram:
		graph.destroy(&b.graph)

	}
	delete(b.rows)
	when TEARDOWN_FIXTURE {
		p := probe_of(b.ws)
		i := b.spec_index
		if p.permission[i] != 1 || p.released[i] != 1 || !b.ws.app.up_tp || b.lease_debt != 0 || !b.destroyed || b.host_id != p.ids[i] {p.bad = true}
		p.destroyed[i] += 1
		ws,id := b.ws,b.host_id
		teardown_trace("WORKSPACE_OBS destroy index=%d id=%d debt=%d",i,id,b.lease_debt)
		err := free(b,a)
		teardown_trace("WORKSPACE_OBS freed index=%d id=%d detached=%v",i,id,err == nil && ws.boxes[i] == nil)
	} else {
		free(b,a)
	}
}

pane_ops :: proc() -> sw.Pane_Ops {
	return sw.Pane_Ops {
		before_cancel = prepare_cancel,
		visibility = pane_visibility,
		layout     = pane_layout_cb,
		draw       = pane_draw,
		focus      = pane_focus,
		event      = pane_event,
		destroy    = pane_destroy_cb,
	}
}

// The strip enumerates Active first. The verified state uses zero for
// Offscreen, including unregistered panes.
decision_tier :: proc(tier: sw.Tier) -> int {
	switch tier {
	case .Active: return 2
	case .Overscan: return 1
	case .Offscreen: return 0
	}
	return 0
}

pane_visibility :: proc(id: sw.Pane_Id, user: rawptr, tier: sw.Tier) {
	b := (^Pane_Box)(user)
	if b == nil || b.host_id != id {
		return
	}
	key := b.ws.dec_keys[b.spec_index]
	if tier == .Offscreen && b.ws.st.held == key && !validate_held_capture(b.ws) {
		fail(b.ws,.Component)
		return
	}
	book_visibility(b, tier != .Offscreen)
	b.tier = tier
	b.has_tier = true
	b.ws.access_dirty = true
	_ = dec.apply(&b.ws.st,.tier,key,i128(decision_tier(tier)),0,0)
	if tier == .Offscreen {
		for slot,i in b.slots {if !slot.active {embed_drop(b,i)}}
		if b.ws.click.owner == b {b.ws.click = {}}
		if b.ws.st.authorization.key != key {
			pane_cancel_local(b)
		}
		if holding_mark(b) || !settle_pane_mark(b) {
			b.ime_held = true
			return
		}
		if b.kind == .Code && b.code_ready {
			editor.engine_on_blur(&b.eng)
			hp.session_cancel(&b.hop)
			// Revoke before releasing the binding.
			code_ime.revoke(&b.ime)
			request_text_detach(b)
		}
		if b.kind == .Rich && b.panel_ready {
			request_text_detach(b)
		}
		if b.kind == .Document && b.doc_ready {document_hop_end(b)}
		if b.kind == .Stream && b.stream != nil && b.stream.open {
			request_text_detach(b)
		}
	}
}

pane_cancel_local :: proc(b: ^Pane_Box) {
	middle_cancel(b)
	switch b.kind {
	case .Draw, .Diagram:
		canvas_cancel(b)
		space_disarm(b,b.dead || !b.focused || b.tier == .Offscreen || !b.ws.st.active)
	case .Reader, .Catalog, .Scans: book_cancel(b)
	case .Stream:
		if b.stream != nil && b.stream.open {
			context.allocator = b.allocator
			b.stream.drag, b.stream.history_drag = false, false
			cn.history_cancel(&b.stream.adapter)
		}
	case .Rich:
		rich_tools_blur(b)
		b.lasso.pressed = false
		if b.lasso.up {_ = el.blur(&b.lasso.att)}
		if b.panel_ready && !b.dead && !text_pinned(b) {
			rich_editor.cancel_gestures(&b.panel)
		}
	case .Code:
		b.lasso.pressed = false
		if b.lasso.up {_ = el.blur(&b.lasso.att)}
		if b.code_ready {editor_scene.adapter_pointer_cancel(&b.adapter,code_engine(b),code_shaper(b),&b.ui_win)}
	case .Document:
		document_lasso_cancel(b)
		b.doc_press = {}
		if b.shown != nil {b.doc_surface.has_anchor = false}
	}
	b.doc_drag = false
}

pane_focus :: proc(id: sw.Pane_Id, user: rawptr, active: bool) {
	b := (^Pane_Box)(user)
	if b == nil || b.host_id != id {
		return
	}
	was := b.focused
	b.focused = active
	if !active && was {middle_cancel(b)}
	if !active && was && (b.kind == .Draw || b.kind == .Diagram || b.kind == .Reader || b.kind == .Catalog || b.kind == .Scans) {pane_cancel_local(b)}
	key := b.ws.dec_keys[b.spec_index]
	// The Document host admits keys only while focused. Blur ends a live stroke
	// and keeps the selection.
	if b.kind == .Document && b.doc_ready {
		context.allocator = b.allocator
		if !active {document_lasso_cancel(b)}
		_ = doc_host.dispatch(&b.doc_host, doc_host.Focus(active))
	}
	if active {
		if b.ws.save_note != key do clear_save_note(b.ws)
		_ = dec.apply(&b.ws.st,.select,key,0,0,0)
		if b.kind == .Stream && b.stream != nil && b.stream.open {
			_ = cn.embedded_set_focus(&b.stream.adapter, true)
		}
		if b.kind == .Code && b.code_ready && !was {
			// caret visibility follows placement.focused at draw time
		}
		if !was && b.ws.cfg.observer.focus != nil {
			b.ws.cfg.observer.focus(b.ws.cfg.observer.user, b.spec_index, key)
		}
	} else {
		if holding_mark(b) && !b.ws.st.active {
			pane_cancel_local(b)
			return
		}
		b.lasso.pressed = false
		if b.kind == .Code && b.code_ready {
			editor.engine_on_blur(&b.eng)
			hp.session_cancel(&b.hop)
			if b.lasso.up {_ = el.blur(&b.lasso.att)}
			code_ime.revoke(&b.ime)
			request_text_detach(b)
		}
		if b.kind == .Rich && b.panel_ready {
			rich_tools_blur(b)
			if b.lasso.up {_ = el.blur(&b.lasso.att)}
			if b.session_attached {request_text_detach(b)} else {
				rich_editor.cancel_gestures(&b.panel)
			}
		}
		if b.kind == .Stream && b.stream != nil && b.stream.open {
			b.stream.drag, b.stream.history_drag = false, false
			if b.session_attached {request_text_detach(b)} else {_ = cn.embedded_set_focus(&b.stream.adapter, false)}
		}
	}
}

pane_destroy_cb :: proc(id: sw.Pane_Id, user: rawptr) {
	b := (^Pane_Box)(user)
	if b == nil || b.host_id != id {
		return
	}
	ws := b.ws
	if b.spec_index < 0 || b.spec_index >= ws.nboxes || ws.boxes[b.spec_index] != b {return}
	key := ws.dec_keys[b.spec_index]
	if !b.registered || b.dead {return}
	if ws.click.owner == b {ws.click = {}}
	when TEARDOWN_FIXTURE {
		p := probe_of(ws)
		p.permission[b.spec_index] += 1
		teardown_trace("WORKSPACE_OBS permission index=%d id=%d",b.spec_index,id)
		expected := 8 if p.fault == "early" && b.spec_index == 1 else 9
		if p.step != expected || !ws.app.up_tp || p.ids[b.spec_index] != id || dec.blocked(&ws.st) {p.bad = true}
	}
	when STARTUP_FIXTURE {ws.startup.permissions[b.spec_index] += 1}
	book_visibility(b,false)
	middle_cancel(b)
	b.dead = true
	_ = dec.apply(&ws.st,.close,key,0,0,0)
	if b.space.active {space_disarm(b,true)}
	record_release(b, dec.apply(&ws.st,.permit,key,0,0,0))
	service_retirement(b)
	// Pane removal can be the last host event. A pinned bridge still
	// needs an independent retry even when all frame slots are free.
	service_ensure(ws)
}

// Permission, callback unwind, bridge cleanup and retirement may occur in
// any order. The decision emits release once, even if native cleanup waits.
record_release :: proc(b: ^Pane_Box, fx: dec.Outcome) {
	if fx.release != 0 && fx.release == b.ws.dec_keys[b.spec_index] {
		when TEARDOWN_FIXTURE {
			p := probe_of(b.ws)
			p.released[b.spec_index] += 1
			teardown_trace("WORKSPACE_OBS release index=%d id=%d debt=%d",b.spec_index,b.host_id,b.lease_debt)
		}
		b.releasable = true
	}
}

service_retirement :: proc(b: ^Pane_Box) {
	if !b.dead || !b.registered || b.retiring || b.cleanup_failed {return}
	ws := b.ws
	key := ws.dec_keys[b.spec_index]
	p := dec.pane_of(&ws.st,key)
	if !p.permitted || p.ime_pinned || ws.st.callback_borrow.key == key ||
	   ws.st.authorization.key == key {return}
	if (b.kind == .Rich || b.kind == .Code || b.kind == .Stream) && !p.bridge_gone {
		b.retiring = true
		ok: bool
		#partial switch b.kind {
		case .Rich: ok = rich_retire(b)
		case .Code: ok = code_retire(b)
		case .Stream: ok = stream_retire(b)
		}
		b.retiring = false
		if !ok {return}
		record_release(b, dec.apply(&ws.st,.bridgeGone,key,1,0,0))
	}
	if !b.releasable || b.lease_debt != 0 {return}
	ws.boxes[b.spec_index] = nil
	when STARTUP_FIXTURE {
		app := ws.app
		if b.kind == .Rich && b.panel_ready && app != nil && app.up_tp && app.renderer != nil &&
		   app.native.view != nil && !ws.close_returned {ws.startup.released_live += 1}
	}
	ws.destroys += 1
	b.destroyed = true
	box_destroy_local(b)
}

service_retirements :: proc(ws: ^Workspace) {
	for b in ws.boxes[:ws.nboxes] {
		if b != nil {service_retirement(b)}
	}
}

compute_bands :: proc(b: ^Pane_Box, pl: sw.Placement) {
	vim_present := false
	if b.kind == .Code && b.code_ready {
		_, vim_present = editor.engine_vim_snapshot(&b.eng)
	}
	bounds := dec.Rect{pl.bounds.x, pl.bounds.y, pl.bounds.width, pl.bounds.height}
	chrome, status, body := dec.pane_bands(bounds, vim_present)
	b.chrome = chrome
	b.status_rect = status
	b.body = body
	canvas_bands(b)
	if b.kit != nil {kit_band(b)}
	clip := dec.Rect{pl.clip.x, pl.clip.y, pl.clip.width, pl.clip.height}
	b.body_clip = dec.rect_intersect(b.body, clip)
	b.layout_gen = pl.generation
}

pane_layout_cb :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement) {
	b := (^Pane_Box)(user)
	if b == nil || b.host_id != id {
		return
	}
	b.placement = pl
	b.has_placement = true
	before := b.body
	compute_bands(b, pl)
	if before != b.body {middle_cancel(b)}
	switch b.kind {
	case .Code:
		// A resize moves the text band, so the published layout is void. An
		// unchanged placement keeps it and does no shaping.
		if before.w != b.body.w || before.h != b.body.h {rl.invalidate(&b.code_plan)}
		if b.code_ready {
			editor.engine_set_viewport_height(&b.eng, f32(max(b.body.h, 1)))
			if b.ime.preview.ready {editor.engine_set_viewport_height(&b.ime.preview, f32(max(b.body.h, 1)))}
		}
	case .Document:
		document_layout(b, pl)
	case .Rich:
		rich_layout_pane(b, pl)
	case .Draw:
		if before.w != b.body.w || before.h != b.body.h {canvas_cancel(b)}
		if b.draw_ready && b.body.w > 0 && b.body.h > 0 {
			bnds := drawing_input.Bounds{origin = {0, 0}, size = {f32(b.body.w), f32(b.body.h)}}
			_ = drawing_input.dispatch(&b.ctrl, drawing_input.Set_Bounds{bounds = drawing.Opt(drawing_input.Bounds){present = true, value = bnds}})
		}
	case .Reader, .Catalog, .Scans:
	case .Stream:
		_ = stream_layout(b)
	case .Diagram:
		// Camera fitting happens on first layout / fit requests.
		if before.w != b.body.w || before.h != b.body.h {canvas_cancel(b)}
	}
}

// Record the reservation before prepare. Its incarnation survives local
// settlement so the same pane cannot pin twice during a single attempt.
// The strip defers capacity pressure before composing. Once a visible pane
// has a reservation, the strip can contain a missing ticket in this pane.
pin_for_draw :: proc(b: ^Pane_Box, phys: int) -> ^Ticket_Slot {
	if slot := ticket_pin(b,phys,true); slot != nil {return slot}
	ws := b.ws
	key := ws.dec_keys[b.spec_index]
	ws.render_fault = {key=key, id=b.host_id, slot=phys, sequence=ws.frame.seq,
	                   occupancy=dec.debt(dec.pane_of(&ws.st,key))}
	if ws.app != nil && phys >= 0 && phys < len(ws.app.host.lc.slots) {
		ws.render_fault.incarnation = ws.app.host.lc.slots[phys].inc
	}
	pane_note(b, "no ticket")
	return nil
}

ticket_pin :: proc(b: ^Pane_Box, phys: int, clip_nonempty: bool) -> ^Ticket_Slot {
	ws := b.ws
	if phys < 0 || phys >= len(b.slots) || ws.app == nil || !ws.frame.valid || !clip_nonempty {return nil}
	res := ws.app.host.lc.slots[phys]
	s := &b.slots[phys]
	if s.active || res.state != .Reserved || res.inc == 0 || res.seq != ws.frame.seq ||
	   s.incarnation == res.inc || (ws.frame.slot >= 0 && ws.frame.slot != phys) {return nil}
	key := ws.dec_keys[b.spec_index]
	p := dec.pane_of(&ws.st,key)
	if b.lease_debt != dec.debt(p) {fail(ws,.GPU); return nil}
	for other in b.slots {
		if other.active && dec.classify(p, other.serial, other.incarnation, 1) != 1 {
			fail(ws,.GPU)
			return nil
		}
	}
	fx := dec.apply(&ws.st, .draw, key, 1, res.inc, 0)
	if fx.limit {fail(ws,.Limit)}
	if fx.pin == 0 {return nil}
	// The native frame starts before strip_window chooses its reservation.
	ws.frame.slot = phys
	s.serial, s.incarnation, s.sequence = fx.pin, res.inc, res.seq
	s.active, s.phys, s.box = true, phys, b
	b.lease_debt += 1
	return s
}

// host_complete validates the incarnation before publishing Success or
// Failure. Discard includes synchronous append refusal inside canvas_custom.
ticket_observation :: proc(b: ^Pane_Box, s: ^Ticket_Slot) -> sw.Retirement {
	ws := b.ws
	if !s.active || ws.app == nil || s.box != b || s.phys < 0 || s.phys >= len(b.slots) ||
	   s != &b.slots[s.phys] || ws.boxes[b.spec_index] != b {return .Pending}
	h := &ws.app.host
	slot := &h.slots[s.phys]
	if !slot.live || slot.meta.seq != s.sequence || slot.inc != s.incarnation {return .Pending}
	lc := h.lc.slots[s.phys]
	if slot.sub {
		if lc.state != .Free {return .Pending}
		return slot.retiring
	}
	// A cleared reservation may outlive with_frame. Only slot_retire
	// publishes this witness, scoped to the matching attempt above.
	if lc.state == .Free && slot.retiring == .Discard {return .Discard}
	if ws.frame.valid && ws.frame.seq == s.sequence && ws.frame.slot == s.phys &&
	   lc.state == .Reserved && lc.inc == s.incarnation {
		return .Discard
	}
	return .Pending
}

ticket_finish :: proc(b: ^Pane_Box, s: ^Ticket_Slot) {
	if s == nil || !s.active {return}
	key := b.ws.dec_keys[b.spec_index]
	outcome := ticket_observation(b,s)
	fx := dec.apply(&b.ws.st,.retire,key,i128(s.serial),s.incarnation,u64(outcome))
	if fx.done != 1 {fail(b.ws,.GPU); return}
	b.lease_debt -= 1
	when TEARDOWN_FIXTURE {
		p := probe_of(b.ws)
		if p.seq != 0 && b.spec_index == 1 {
			p.retired += 1
			teardown_trace("WORKSPACE_OBS retire seq=%d inc=%d slot=%d id=%d result=%v",s.sequence,s.incarnation,s.phys,b.host_id,outcome)
			observe_step(p,9,s.sequence == p.seq && s.incarnation == p.inc && s.phys == p.slot &&
			             b.lease_debt == 0 && b.ws.destroys == 0 && b.ws.app.up_tp &&
			             outcome == (.Discard if p.discard else .Success))
		}
	}
	record_release(b,fx)
	s.active, s.serial = false, 0
	service_retirement(b)
}

paint_chrome :: proc(b: ^Pane_Box, c: ^sw.Canvas, pl: sw.Placement) -> (bool, f64) {
	// Temporarily narrow the canvas clip per band, restoring on every exit.
	saved_clip := c.clip
	ok := true
	hint_at: f64
	// Chrome band.
	ch := dec.rect_intersect(b.chrome, dec.Rect{pl.clip.x, pl.clip.y, pl.clip.width, pl.clip.height})
	if !dec.rect_empty(ch) {
		c.clip = sw.Rect{ch.x, ch.y, ch.w, ch.h}
		accent := CHROME_FOCUS if pl.focused else CHROME_BG
		ok = sw.canvas_fill(c, sw.Rect{ch.x, ch.y, ch.w, ch.h}, accent) && ok
		// Numbered shortcut + title, then the gesture hint after it; the
		// chrome clip truncates hints before titles at narrow widths.
		// Laid out from the unclipped pane origin with measured advances, so a
		// partly panned pane only crops its chrome.
		label := shortcut_label(b)
		title := b.ws.specs[b.spec_index].title
		label_x := b.chrome.x + CHROME_INSET
		title_x := label_x + measure_text(label, CHROME_SIZE)
		ink := CHROME_BG if pl.focused else CHROME_TEXT
		_, lok := sw.canvas_text(c, label, label_x, b.chrome.y, b.chrome.h, CHROME_SIZE, ink)
		ok = lok && ok
		_, tok := sw.canvas_text(c, title, title_x, b.chrome.y, b.chrome.h, CHROME_SIZE, ink)
		ok = tok && ok
		hint := gesture_hint(b.kind)
		color := CHROME_BG if pl.focused else HINT_TEXT
		// The hint and any feedback start after the Lasso button.
		hint_at = title_x + measure_text(title, CHROME_SIZE) + CHROME_GAP
		if button := lasso_button(b); !dec.rect_empty(button) {
			ok = paint_lasso_button(b, c, button) && ok
			hint_at = max(hint_at, button.x + button.w + CHROME_GAP)
		}
		feedback: [LASSO_FEEDBACK_BYTES]u8
		if note := lasso_feedback(b, feedback[:]); len(note) > 0 {hint = note}
		if b.kind == .Code {
			if note := code_format_note(b); len(note) > 0 {
				hint, color = note, [4]f32{0.26,0.08,0.05,1} if pl.focused else [4]f32{1,0.74,0.47,1}
			}
		}
		if b.kind == .Diagram {
			if warning := graph.libraries_warning(&b.graph); warning != "" {
				hint, color = warning, [4]f32{0.26,0.08,0.05,1} if pl.focused else [4]f32{1,0.74,0.47,1}
			}
		}
		if book_is_reader(b) {
		ok = book_toolbar(b,c) && ok
		if b.chrome.w >= 270 {hint = ""}
		}
		key := b.ws.dec_keys[b.spec_index]
		save_note := b.ws.save_note == key && pl.focused
		hop_note := b.ws.hop_note == key && pl.focused && !save_note
		if save_note {
			hint, color = NOT_SAVED, [4]f32{0.26,0.08,0.05,1}
		}
		if !hop_note && len(hint) > 0 && (ch.w > 200 || save_note) {
			_, _ = sw.canvas_text(c, hint, hint_at, b.chrome.y, b.chrome.h, 11, color)
		}
		c.clip = saved_clip
	}
	return ok && !c.failed, hint_at
}

shortcut_label :: proc(b: ^Pane_Box) -> string {
	// Titles are exact; the digit equals display order (spec order here).
	switch b.spec_index {
	case 0:
		return "1 "
	case 1:
		return "2 "
	case 2:
		return "3 "
	case 3:
		return "4 "
	case 4:
		return "5 "
	case 5: return "6 "
	case 6: return "7 "
	case 7: return "8 "
	case 8: return "9 "
	}
	return ""
}

to_sw_rect :: proc(r: dec.Rect) -> sw.Rect {
	return sw.Rect{r.x, r.y, r.w, r.h}
}
