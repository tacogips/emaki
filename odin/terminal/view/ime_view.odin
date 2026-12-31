#+build darwin
package terminal_view

import cf "../../caret_follow"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "../../document"
import "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"
import term ".."

// IME projection. Only the editable tail [P,N) is projected into an ime.Session, so
// every UTF-16 endpoint the text system sends is resolved by the session's own index
// table against tail bytes and can never address protected text; adding P maps it back
// to a document offset. While a composition is active the provisional text lives only
// in the session and is painted from `live`; the core is untouched until the single
// commit, which is one guarded term.session_replace. A rejected or stale change marks
// the projection dirty and it is rebuilt from the core after the callback unwinds.

Projection :: struct {
	sess:      ime.Session,
	up:        bool,
	synced:    bool,
	dirty:     bool, // rebuild from the core once callbacks unwind
	composing: bool,
	has_mark:  bool,
	rev:       u64, // core revision the projection was built or last committed at
	prompt:    uint, // P at that time
	sel:       [2]int, // projected selection at that time (tail-relative)
	live:      [dynamic]u8, // the session text while composing (copied)
	live_sel:  [2]int,
	mark_lo:   int,
	mark_hi:   int,
	in_hook:   int,
	commits:   u64,
	rejects:   u64,
	resyncs:   u64,
	cancels:   u64,
	last:      term.Edit_Status,
}

// ---------------------------------------------------------------------------
// Pure helpers

// text_diff returns the single changed region between `a` (before) and `b` (after):
// a[start:a_end] was replaced by b[start:b_end]. Endpoints are scalar boundaries of
// both strings, so a replacement never splits a scalar.
text_diff :: proc(a, b: string) -> (start, a_end, b_end: int) {
	n := min(len(a), len(b))
	i := 0
	for i < n && a[i] == b[i] {
		i += 1
	}
	for i > 0 && ((i < len(a) && !utf8.rune_start(a[i])) || (i < len(b) && !utf8.rune_start(b[i]))) {
		i -= 1
	}
	k := 0
	maxk := min(len(a), len(b)) - i
	for k < maxk && a[len(a) - 1 - k] == b[len(b) - 1 - k] {
		k += 1
	}
	for k > 0 && ((len(a) - k < len(a) && !utf8.rune_start(a[len(a) - k])) || (len(b) - k < len(b) && !utf8.rune_start(b[len(b) - k]))) {
		k -= 1
	}
	return i, len(a) - k, len(b) - k
}

// proj_target is the projection the core currently implies: the tail bytes and the
// selection clamped into [P,N] and expressed relative to P.
@(private)
proj_target :: proc(v: ^View) -> (tail: string, lo, hi: int) {
	s := v.s
	tail = term.session_input(s)
	p := term.session_prompt_start(s)
	n := term.session_len(s)
	sel := term.session_selection(s)
	from := clamp(document.selection_from(sel), p, n)
	to := clamp(document.selection_to(sel), p, n)
	return tail, int(from - p), int(to - p)
}

// ---------------------------------------------------------------------------
// Lifecycle

// view_proj_start builds the session from the core's tail. Call before attaching the
// text client. Idempotent.
view_proj_start :: proc(v: ^View) -> bool {
	p := &v.proj
	if p.up {
		return true
	}
	tail, lo, hi := proj_target(v)
	hooks := ime.Hooks {
		changed = proj_changed,
		command = proj_command,
		caret   = proj_caret,
		hit     = proj_hit,
	}
	if ime.session_init(&p.sess, tail, lo, hi, hooks, v, v.allocator) != .None {
		return false
	}
	p.up = true
	p.live = make([dynamic]u8, 0, 64, v.allocator)
	view_proj_note(v, lo, hi)
	return true
}

@(private)
view_proj_note :: proc(v: ^View, lo, hi: int) {
	p := &v.proj
	p.synced = true
	p.dirty = false
	p.rev = term.session_revision(v.s)
	p.prompt = term.session_prompt_start(v.s)
	p.sel = {lo, hi}
}

// view_proj_destroy cancels a composition and releases the session. The text client
// must have been detached first; a bound session refuses with Busy and stays alive.
view_proj_destroy :: proc(v: ^View) -> bool {
	p := &v.proj
	if !p.up {
		return true
	}
	if ime.has_marked_text(&p.sess) {
		ime.cancel(&p.sess)
	}
	if ime.session_destroy(&p.sess) == .None {
		delete(p.live)
		p^ = {}
		return true
	}
	return false // still bound: the projection stays valid under the text client
}

// view_ime_session exposes the session for ime.attach.
view_ime_session :: proc(v: ^View) -> ^ime.Session {
	return &v.proj.sess if v.proj.up else nil
}

// view_proj_valid: the projection describes the current revision, prompt and selection.
view_proj_valid :: proc(v: ^View) -> bool {
	p := &v.proj
	if !p.up || !p.synced || p.dirty {
		return false
	}
	if p.composing {
		return true
	}
	_, lo, hi := proj_target(v)
	return p.rev == term.session_revision(v.s) && p.prompt == term.session_prompt_start(v.s) && p.sel == [2]int{lo, hi}
}

// view_proj_ensure rebuilds a stale projection from the core. Never nests inside a
// text-client callback and never rebuilds over an active composition.
view_proj_ensure :: proc(v: ^View) -> bool {
	p := &v.proj
	if !p.up {
		return false
	}
	if p.composing || p.in_hook > 0 {
		return view_proj_valid(v)
	}
	if view_proj_valid(v) {
		return true
	}
	tail, lo, hi := proj_target(v)
	if ime.session_reset(&p.sess, tail, lo, hi) != .None {
		p.dirty = true
		return false
	}
	p.resyncs += 1
	view_proj_note(v, lo, hi)
	return true
}

// view_proj_flush runs after every native text callback has unwound.
view_proj_flush :: proc(v: ^View) {
	view_proj_ensure(v)
}

// view_proj_cancel discards a composition (blur, close, owner cancelled by the core).
view_proj_cancel :: proc(v: ^View) {
	p := &v.proj
	if p.in_hook > 0 {
		// Inside an ime.Session notification: mutating the session here would be reentrant.
		// Leave composition state untouched; the unwind path cancels and destroys it.
		p.dirty = true
		return
	}
	if p.up && ime.has_marked_text(&p.sess) {
		p.cancels += 1
		ime.cancel(&p.sess)
	}
	if p.composing {
		p.composing, p.has_mark = false, false
		clear(&p.live)
	}
	if term.session_owner(v.s) == .Composing {
		term.session_end_owner(v.s)
	}
	p.dirty = true // resynchronize before accepting input
}

// view_text_permitted gates every native text callback before it reaches the text
// client: focused, Ready, no Hop, Insert with no Vim prompt, and a synchronized
// projection (or a live composition).
view_text_permitted :: proc(v: ^View) -> bool {
	s := v.s
	if term.session_phase(s) != .Ready || !term.session_focused(s) || term.session_owner(s) == .Hop {
		return false
	}
	snap := term.session_vim_snapshot(s)
	if snap.mode != .Insert || snap.has_prompt {
		return false
	}
	return v.proj.composing || view_proj_valid(v)
}

// ---------------------------------------------------------------------------
// Hooks (called from inside ime session mutations: never reset or destroy the session)

proj_changed :: proc(user: rawptr, kind: ime.Change_Kind, _: ime.View, new: ime.View) {
	v := (^View)(user)
	p := &v.proj
	s := v.s
	p.in_hook += 1
	defer p.in_hook -= 1

	if new.has_mark {
		if !p.composing {
			if !term.session_begin_owner(s, .Composing) {
				p.dirty = true // cannot own the stream; nothing reaches the core
				return
			}
			p.composing = true
		}
		clear(&p.live)
		append(&p.live, ..transmute([]u8)new.text)
		p.has_mark = true
		p.mark_lo, p.mark_hi = new.mark_lo, new.mark_hi
		p.live_sel = {new.sel_lo, new.sel_hi}
		return
	}

	was_composing := p.composing
	// Gekko clears its rollback snapshot before notifying Commit and Unmark.
	// Its old view contains marked bytes that never entered the core. Compare
	// against the unchanged core tail, rejecting a stale revision before edits.
	start_off := term.session_prompt_start(s)
	rejected := p.dirty || p.rev != term.session_revision(s) || p.prompt != start_off
	if !rejected && kind != .Cancel {
		a, be, ne := text_diff(term.session_input(s), new.text)
		if be > a || ne > a {
			st, err := term.session_replace(s, start_off + uint(a), start_off + uint(be), new.text[a:ne])
			p.last = st
			if st != .Applied || err != .None {
				rejected = true
			} else {
				p.commits += 1
			}
		}
		if !rejected {
			want := document.Selection{start_off + uint(new.sel_lo), start_off + uint(new.sel_hi)}
			if term.session_selection(s) != want {
				term.session_select(s, want.anchor, want.head)
			}
		}
	}
	if was_composing || term.session_owner(s) == .Composing {
		term.session_end_owner(s)
	}
	p.composing, p.has_mark = false, false
	clear(&p.live)
	if rejected {
		p.rejects += 1
		p.dirty = true
	} else {
		view_proj_note(v, new.sel_lo, new.sel_hi)
	}
}

proj_command :: proc(user: rawptr, sel: rawptr) -> bool {
	if user == nil || sel == nil {
		return false
	}
	v := (^View)(user)
	v.proj.in_hook += 1
	defer v.proj.in_hook -= 1
	switch string(ObjC.sel_getName(NS.SEL(sel))) {
	case "insertNewline:", "insertLineBreak:", "insertNewlineIgnoringFieldEditor:", "insertTab:", "insertBacktab:":
		return true // consumed: a selector carries no event provenance and never submits
	}
	return false
}

// Rect of tail bytes [lo,hi) in screen points (logical, top-left origin, converted by the
// host when it supplied a conversion).
proj_caret :: proc(user: rawptr, iv: ime.View, lo, hi: int) -> (r: ime.Rect, actual_hi: int, ok: bool) {
	v := (^View)(user)
	v.proj.in_hook += 1
	defer v.proj.in_hook -= 1
	c, cok := view_content(v)
	if !cok || !v.font_ok || (!v.proj.composing && !view_proj_valid(v)) {
		return {}, 0, false
	}
	doc := term.session_document(v.s)
	p := term.session_prompt_start(v.s)
	row := document.document_line_at_offset(doc, p)
	e := view_row_entry(v, row)
	if e == nil || !e.line_ok || lo < 0 || hi < lo {
		return {}, 0, false
	}
	base := int(p - e.from)
	d0 := src_to_disp(&e.layout, base + lo)
	d1 := src_to_disp(&e.layout, base + hi)
	c0, err0 := text.caret_at(&e.line, d0)
	c1, err1 := text.caret_at(&e.line, d1)
	if err0 != .None || err1 != .None {
		return {}, 0, false
	}
	x := c.x + c0.x - v.scroll_x
	y := c.y + f64(row) * v.row_h - v.scroll_y
	w := max(c1.x - c0.x, 0)
	h := v.row_h
	if cf.inside_mark(iv, lo, hi) {
		visible, clipped := cf.clamp_visible({x, y, w, h}, {c.x, c.y, c.w, c.h})
		if !clipped {return {}, 0, false}
		x, y, w, h = visible.x, visible.y, visible.w, visible.h
	}
	if v.to_screen != nil {
		rx, ry, rw, rh, sok := v.to_screen(v.screen_user, x, y, w, h)
		if !sok {
			return {}, 0, false
		}
		x, y, w, h = rx, ry, rw, rh
	}
	return ime.Rect{x, y, w, h}, hi, true
}

proj_hit :: proc(user: rawptr, iv: ime.View, pt: ime.Point) -> (offset: int, ok: bool) {
	v := (^View)(user)
	v.proj.in_hook += 1
	defer v.proj.in_hook -= 1
	c, cok := view_content(v)
	if !cok || !v.font_ok || (!v.proj.composing && !view_proj_valid(v)) {
		return 0, false
	}
	x, y := pt.x, pt.y
	if v.from_screen != nil {
		rx, ry, _, _, sok := v.from_screen(v.screen_user, x, y, 0, 0)
		if !sok {
			return 0, false
		}
		x, y = rx, ry
	}
	_ = y
	doc := term.session_document(v.s)
	p := term.session_prompt_start(v.s)
	row := document.document_line_at_offset(doc, p)
	e := view_row_entry(v, row)
	if e == nil || !e.line_ok {
		return 0, false
	}
	caret, err := text.hit_test(&e.line, x - c.x + v.scroll_x)
	if err != .None {
		return 0, false
	}
	local := disp_to_src(&e.layout, caret.byte_offset) - int(p - e.from)
	return clamp(local, 0, len(iv.text)), true
}
