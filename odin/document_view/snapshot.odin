package document_view

// Combined selection snapshot: one text/media frame plus complete block
// strings, certified by one combined revision against one Live sample and
// one model generation, and delegated synchronously to the lasso controller.

import "core:slice"
import "../document"
import "../editor"
import "../lasso"

// Live is the small value the text surface samples from its current plan.
// All boxes are surface-local; nothing is translated by the text origin.
Live :: struct {
	lifetime_id:   u64,
	text_revision: u64,
	pass_serial:   u64,
	generation:    u64,
	doc_version:   u64,
	fold_version:  u64,
	font_key:      u64,
	content_key:   u64,
	scroll_y:      f32,
	viewport:      lasso.Box,
	wrap_width:    f32,
	wrap:          bool,
	has_marked:    bool,
	marked_from:   uint,
	marked_to:     uint,
	selection:     document.Selection,
	origin_x:      f32,
	origin_y:      f32,
}

// Run is one visible glyph run: absolute bytes, box and composing flag.
Run :: struct {
	from, to:  uint,
	box:       lasso.Box,
	composing: bool,
}

// Layout_Row is one laid-out row of a logical line. Bytes are absolute and
// must lie inside the line; runs must lie inside the row.
Layout_Row :: struct {
	line:       uint,
	wrap_index: uint,
	from, to:   uint,
	box:        lasso.Box,
	runs:       []Run,
}

Media :: struct {
	id:  u64,
	box: lasso.Box,
}

// Pass is a candidate produced by the layout consumer. It is never the source
// of the Live sample: the host samples Live independently.
Pass :: struct {
	live:  Live,
	rows:  []Layout_Row,
	media: []Media,
}

@(private)
canon :: proc(l: Live) -> Live {
	c := l
	if !c.has_marked {
		c.marked_from, c.marked_to = 0, 0
	}
	return c
}

@(private)
without_serial :: proc(l: Live) -> Live {
	c := canon(l)
	c.pass_serial = 0
	return c
}

@(private)
live_valid :: proc(l: Live, body: string) -> bool {
	vp := l.viewport
	if vp.x1 < vp.x0 || vp.y1 < vp.y0 {
		return false
	}
	if !finite(l.scroll_y) || !finite(l.origin_x) || !finite(l.origin_y) || !finite(l.wrap_width) {
		return false
	}
	if l.wrap && l.wrap_width < 0 {
		return false
	}
	if l.has_marked {
		n := uint(len(body))
		if l.marked_from > l.marked_to || l.marked_to > n || !is_boundary(body, l.marked_from) || !is_boundary(body, l.marked_to) {
			return false
		}
	}
	return true
}

// invalidate retires the pair and closes the retry window. It never
// allocates and works at counter exhaustion.
invalidate :: proc(v: ^View) -> Error {
	if v == nil || v.s == nil {
		return .Uninitialized
	}
	retire_pair(v.s)
	v.s.window = .Closed
	return .None
}

// clip returns the intersection of b and vp when it has positive area.
@(private)
clip :: proc(b, vp: lasso.Box) -> (lasso.Box, bool) {
	r := lasso.Box{max(b.x0, vp.x0), max(b.y0, vp.y0), min(b.x1, vp.x1), min(b.y1, vp.y1)}
	if r.x1 > r.x0 && r.y1 > r.y0 {
		return r, true
	}
	return {}, false
}

@(private)
Block_Ref :: struct {
	id:         u64,
	start, end: uint,
}

// publish accepts a candidate Pass for a sampled Live and, on complete
// success, replaces the pair under a new strictly increasing combined
// revision. Failures issue no revision and leave no available frame for a
// new identity. See design.md for the full write order.
publish :: proc(v: ^View, live: Maybe(Live), pass: Maybe(Pass)) -> (revision: u64, err: Error) {
	s, gerr := bound(v)
	if gerr != .None {
		return 0, gerr
	}
	lv, has := live.?
	if !has {
		retire_pair(s)
		s.window = .Closed
		return 0, .Unavailable
	}
	l := canon(lv)
	body := editor.engine_text(&s.gen.engine)
	if l.lifetime_id == 0 || l.text_revision == 0 || l.pass_serial == 0 {
		retire_pair(s)
		s.window = .Closed
		return 0, .Invalid_Data
	}
	if l.generation < s.generation {
		return 0, .Obsolete
	}
	dup := false
	if s.has_hw {
		h := s.hw
		if l.lifetime_id < h.lifetime_id {
			return 0, .Obsolete
		}
		if l.lifetime_id == h.lifetime_id {
			if l.text_revision < h.text_revision || l.pass_serial < h.pass_serial {
				return 0, .Obsolete
			}
			if l.text_revision == h.text_revision && without_serial(l) != without_serial(h) {
				retire_pair(s)
				s.window = .Closed
				return 0, .Invalid_Data
			}
			if l.pass_serial == h.pass_serial {
				if l != h {
					retire_pair(s)
					s.window = .Closed
					return 0, .Invalid_Data
				}
				dup = true
			}
		}
	}
	if !live_valid(l, body) {
		retire_pair(s)
		s.window = .Closed
		return 0, .Invalid_Data
	}
	if dup {
		if s.window != .Open {
			return 0, .Obsolete
		}
	} else {
		s.hw = l
		s.has_hw = true
		retire_pair(s)
		s.window = .Open
	}
	g := s.gen
	if l.generation != s.generation ||
	   l.scroll_y != editor.engine_scroll_top(&g.engine) ||
	   l.selection != editor.engine_selection(&g.engine) ||
	   s.anchor != nil {
		retire_pair(s)
		s.window = .Closed
		return 0, .Unavailable
	}
	p, has_pass := pass.?
	if !has_pass {
		retire_pair(s)
		s.window = .Closed
		return 0, .Unavailable
	}
	if canon(p.live) != l {
		return 0, .Obsolete
	}
	if s.revision == max(u64) {
		return 0, .Overflow
	}
	targets, blocks, berr := build_frame(s, l, p)
	if berr != .None {
		return 0, berr
	}
	s.revision += 1
	s.pair = Pair {
		revision = s.revision,
		live     = l,
		targets  = targets,
		blocks   = blocks,
	}
	s.has_pair = true
	s.window = .Committed
	return s.revision, .None
}

// build_frame validates the whole pass, then clips it. Nothing escapes on
// error.
@(private)
build_frame :: proc(s: ^State, l: Live, p: Pass) -> (targets: []lasso.Target, blocks: []lasso.Block, err: Error) {
	alloc := s.allocator
	g := s.gen
	body := editor.engine_text(&g.engine)
	doc := editor.engine_doc(&g.engine)
	doc_lines := document.document_line_count(doc)

	// Pass 1 validates every row and run and counts the targets with checked
	// arithmetic. Nothing is allocated, so OOM can never mask Invalid_Data.
	n_text, n_media: uint
	for row in p.rows {
		if row.line >= doc_lines {
			return nil, nil, .Invalid_Data
		}
		lr := document.document_line_range(doc, row.line)
		if row.from > row.to || row.from < lr.from || row.to > lr.to || !is_boundary(body, row.from) || !is_boundary(body, row.to) {
			return nil, nil, .Invalid_Data
		}
		for run in row.runs {
			if run.from > run.to || run.from < row.from || run.to > row.to || !is_boundary(body, run.from) || !is_boundary(body, run.to) {
				return nil, nil, .Invalid_Data
			}
		}
		if _, visible := clip(row.box, l.viewport); !visible {
			continue
		}
		// An empty stream owns no block; its synthetic line never produces text.
		_, bstart, bend, ok := block_at(s, row.line, lr)
		if !ok {
			continue
		}
		for run in row.runs {
			if run_skipped(run) {
				continue
			}
			if _, vis := clip(run.box, l.viewport); !vis {
				continue
			}
			if _, _, lok := localize(run.from, run.to, bstart, bend); !lok {
				return nil, nil, .Invalid_Data
			}
			n_text += 1
		}
	}
	for m in p.media {
		if _, vis := clip(m.box, l.viewport); vis {
			n_media += 1
		}
	}
	if n_text > LIMIT - n_media {
		return nil, nil, .Overflow
	}
	n_total := n_text + n_media
	if n_total > LIMIT / uint(size_of(lasso.Target)) || n_text > LIMIT / uint(size_of(Block_Ref)) || n_text > LIMIT / uint(size_of(lasso.Block)) {
		return nil, nil, .Overflow
	}

	// Pass 2 allocates once with exact capacity and cannot fail validation.
	tdyn, terr0 := make([dynamic]lasso.Target, 0, int(n_total), alloc)
	if terr0 != nil {
		return nil, nil, .Out_Of_Memory
	}
	defer delete(tdyn)
	rdyn, rerr0 := make([dynamic]Block_Ref, 0, int(n_text), alloc)
	if rerr0 != nil {
		return nil, nil, .Out_Of_Memory
	}
	defer delete(rdyn)
	for row in p.rows {
		if _, visible := clip(row.box, l.viewport); !visible {
			continue
		}
		id, bstart, bend, ok := block_at(s, row.line)
		if !ok {
			continue
		}
		for run in row.runs {
			if run_skipped(run) {
				continue
			}
			cb, vis := clip(run.box, l.viewport)
			if !vis {
				continue
			}
			la, lb, _ := localize(run.from, run.to, bstart, bend)
			append(&tdyn, lasso.Target{box = cb, kind = .Text, id = id, from = la, to = lb})
			append(&rdyn, Block_Ref{id, bstart, bend})
		}
	}
	for m in p.media {
		if cb, vis := clip(m.box, l.viewport); vis {
			append(&tdyn, lasso.Target{box = cb, kind = .Media, id = m.id})
		}
	}

	slice.sort_by(rdyn[:], proc(a, b: Block_Ref) -> bool {return a.id < b.id})
	n_distinct := 0
	for r, i in rdyn {
		if i == 0 || rdyn[i - 1].id != r.id {
			n_distinct += 1
		}
	}
	if len(tdyn) > 0 {
		t, terr := make([]lasso.Target, len(tdyn), alloc)
		if terr != nil {
			return nil, nil, .Out_Of_Memory
		}
		copy(t, tdyn[:])
		targets = t
	}
	if n_distinct > 0 {
		b, berr := make([]lasso.Block, n_distinct, alloc)
		if berr != nil {
			if targets != nil {
				delete(targets, alloc)
			}
			return nil, nil, .Out_Of_Memory
		}
		j := 0
		for r, i in rdyn {
			if i == 0 || rdyn[i - 1].id != r.id {
				b[j] = lasso.Block{r.id, body[int(r.start):int(r.end)]}
				j += 1
			}
		}
		blocks = b
	}
	return targets, blocks, .None
}

// run_skipped reports runs that never become targets: composing text stays
// with the IME surface and empty runs have no extent.
@(private)
run_skipped :: proc(run: Run) -> bool {
	return run.composing || run.from == run.to
}

// current_pair is the pure probe behind frame, is_current and block_text.
@(private)
current_pair :: proc(s: ^State, live: Maybe(Live), revision: Maybe(u64)) -> ^Pair {
	if !s.has_pair || s.anchor != nil {
		return nil
	}
	lv, ok := live.?
	if !ok || canon(lv) != s.pair.live {
		return nil
	}
	if r, want := revision.?; want && r != s.pair.revision {
		return nil
	}
	return &s.pair
}

// frame borrows the current targets; it ends at pair retirement.
frame :: proc(v: ^View, live: Maybe(Live)) -> (lasso.Frame, bool) {
	s, e := bound(v)
	if e != .None {
		return {}, false
	}
	p := current_pair(s, live, nil)
	if p == nil {
		return {}, false
	}
	return lasso.Frame{revision = p.revision, targets = p.targets}, true
}

is_current :: proc(v: ^View, live: Maybe(Live), revision: Maybe(u64)) -> bool {
	s, e := bound(v)
	if e != .None {
		return false
	}
	return current_pair(s, live, revision) != nil
}

// block_text returns the complete committed block for a valid ID, including
// IDs that are offscreen, when revision and live match the current pair.
block_text :: proc(v: ^View, live: Maybe(Live), revision: u64, id: u64) -> (string, bool) {
	s, e := bound(v)
	if e != .None {
		return "", false
	}
	if current_pair(s, live, revision) == nil {
		return "", false
	}
	g := s.gen
	body := editor.engine_text(&g.engine)
	if s.kind == .Text || s.kind == .Rich {
		doc := editor.engine_doc(&g.engine)
		if id >= u64(document.document_line_count(doc)) {
			return "", false
		}
		return document.document_line_text(doc, uint(id)), true
	}
	ord, ok := entry_ordinal(g, id)
	if !ok {
		return "", false
	}
	en := g.entries[int(ord)]
	return body[int(en.start):int(en.end)], true
}

@(private)
surface_for :: proc(s: ^State, live: Maybe(Live)) -> lasso.Surface {
	p := current_pair(s, live, nil)
	if p == nil {
		return {}
	}
	return lasso.Surface{frame = lasso.Frame{p.revision, p.targets}, snapshot = lasso.Snapshot{p.revision, p.blocks}}
}

// ---------------------------------------------------------------------------
// Controller delegates (synchronous; text input stays with the text surface)

start :: proc(v: ^View, sample: Maybe(lasso.Point), live: Maybe(Live)) -> (ev: lasso.Event, err: Error) {
	s, gerr := bound(v)
	if gerr != .None {
		return {}, gerr
	}
	rev: Maybe(u64)
	if p := current_pair(s, live, nil); p != nil {
		rev = p.revision
	}
	e, cerr := lasso.controller_start(&s.ctl, sample, rev)
	return e, from_lasso(cerr)
}

move :: proc(v: ^View, sample: Maybe(lasso.Point)) -> Error {
	s, gerr := bound(v)
	if gerr != .None {
		return gerr
	}
	return from_lasso(lasso.controller_move(&s.ctl, sample))
}

release :: proc(v: ^View, last: Maybe(lasso.Point), live: Maybe(Live)) -> (ev: lasso.Event, err: Error) {
	s, gerr := bound(v)
	if gerr != .None {
		return {}, gerr
	}
	if lasso.controller_phase(&s.ctl) != .Drawing {
		return {}, .None
	}
	e, cerr := lasso.controller_release(&s.ctl, last, surface_for(s, live))
	return e, from_lasso(cerr)
}

// retry delivers a publication notification for a pending stroke token.
retry :: proc(v: ^View, token: u64, live: Maybe(Live)) -> (ev: lasso.Event, err: Error) {
	s, gerr := bound(v)
	if gerr != .None {
		return {}, gerr
	}
	if lasso.controller_phase(&s.ctl) != .Pending || token != lasso.controller_token(&s.ctl) {
		return {}, .None
	}
	e, cerr := lasso.controller_publish(&s.ctl, token, surface_for(s, live))
	return e, from_lasso(cerr)
}

tick :: proc(v: ^View, token: u64, live: Maybe(Live)) -> (ev: lasso.Event, err: Error) {
	s, gerr := bound(v)
	if gerr != .None {
		return {}, gerr
	}
	if lasso.controller_phase(&s.ctl) != .Pending || token != lasso.controller_token(&s.ctl) {
		return {}, .None
	}
	e, cerr := lasso.controller_tick(&s.ctl, token, surface_for(s, live))
	return e, from_lasso(cerr)
}

escape :: proc(v: ^View) -> (lasso.Event, Error) {
	s, gerr := bound(v)
	if gerr != .None {
		return {}, gerr
	}
	return lasso.controller_escape(&s.ctl), .None
}

Stroke :: struct {
	phase: lasso.Phase,
	token: u64,
	ticks: u8,
}

// stroke reports the controller state by value. A zeroed or unbound view is
// Idle with token zero.
stroke :: proc(v: ^View) -> Stroke {
	if v == nil || v.s == nil {
		return {}
	}
	c := &v.s.ctl
	return Stroke{lasso.controller_phase(c), lasso.controller_token(c), lasso.controller_ticks(c)}
}

// stroke_segment reads consecutive samples without lending mutable storage.
// An absent or retired stroke has no segments. Check before adding one so
// even the largest possible caller index cannot overflow.
stroke_segment :: proc(v: ^View, index: int) -> (lasso.Point, lasso.Point, bool) {
	if v == nil || v.s == nil || index < 0 {return {}, {}, false}
	points := lasso.controller_points(&v.s.ctl)
	if index >= len(points) - 1 {return {}, {}, false}
	return points[index], points[index+1], true
}

// Test the same signed polygon as extraction without copying its points or
// lending controller storage to the renderer.
stroke_overlaps :: proc(v: ^View, box: lasso.Box) -> bool {
	if v == nil || v.s == nil {return false}
	return lasso.overlaps(lasso.controller_points(&v.s.ctl), box)
}
