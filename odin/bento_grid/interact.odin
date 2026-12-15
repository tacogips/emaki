package emaki_bento_grid

// Drag interaction: one idle state or one active session, pointer or
// keyboard. Events are dispatched serially by the consumer. Every event
// carries the revision of the committed frame it was computed against; every
// event after begin also carries the session token and must match the
// modality. Rejections change nothing.

// View is what a renderer consumes. Slices borrow grid storage and expire at
// the next successful mutation. While a session has a target, rows/cells are
// the projected visible frame in which exactly one cell is the placeholder;
// otherwise they are the committed frame. A renderer skips the card whose id
// equals `dragged` while `dragging`, draws the placeholder cell instead, and
// draws the floating ghost when has_ghost. Neither overlay takes part in hit
// testing: hits always use the committed frame.
View :: struct {
	revision:   u64,
	narrow:     bool,
	height:     f32,
	rows:       []Visual_Row,
	cells:      []Cell,
	dragging:   bool,
	dragged:    u64,
	token:      u64,
	modality:   Modality,
	has_target: bool,
	target:     Placement,
	has_ghost:  bool,
	ghost:      Rect,
}

grid_view :: proc(g: ^Grid) -> View {
	s := &g.session
	f := &g.frame
	v := View {
		revision = g.revision,
	}
	if s.active && s.has_target {
		f = &g.preview
	}
	v.narrow = f.narrow
	v.height = f.height
	v.rows = f.vrows[:f.nvrows]
	v.cells = f.cells[:f.ncells]
	if s.active {
		v.dragging = true
		v.dragged = s.dragged
		v.token = s.token
		v.modality = s.modality
		v.has_target = s.has_target
		v.target = s.target
		if s.modality == .Pointer {
			v.has_ghost = true
			v.ghost = Rect{s.point.x - s.grab.x, s.point.y - s.grab.y, s.size.x, s.size.y}
		}
	}
	return v
}

// grid_committed returns the immutable hit frame: the committed rows and cells
// of the current revision, whatever a session is previewing.
grid_committed :: proc(g: ^Grid) -> (rows: []Visual_Row, cells: []Cell, height: f32, narrow: bool) {
	f := &g.frame
	return f.vrows[:f.nvrows], f.cells[:f.ncells], f.height, f.narrow
}

// grid_session_state copies the whole session record for inspection.
grid_session_state :: proc(g: ^Grid) -> Session {
	return g.session
}

// grid_tokens_issued is the number of tokens ever issued.
grid_tokens_issued :: proc(g: ^Grid) -> u64 {
	return g.tokens
}

// grid_metrics returns the committed metrics.
grid_metrics :: proc(g: ^Grid) -> Metrics {
	return g.metrics
}

// grid_catalog copies the distinct ids in catalog order (first occurrences).
grid_catalog :: proc(g: ^Grid, out: []u64) -> (n: int, status: Status) {
	b := &g.live
	if len(out) < b.n {
		return 0, .Capacity
	}
	for i in 0 ..< b.n {
		out[i] = b.ids[i]
	}
	return b.n, .Ok
}

// grid_session reports the active token and modality without a view.
grid_session :: proc(g: ^Grid) -> (token: u64, modality: Modality, active: bool) {
	return g.session.token, g.session.modality, g.session.active
}

@(private)
issue_token :: proc(g: ^Grid) -> (token: u64, ok: bool) {
	if g.tokens >= g.limit {
		return 0, false
	}
	return g.tokens + 1, true
}

@(private)
start_session :: proc(g: ^Grid, mode: Modality, slot: int, token: u64) {
	g.tokens = token
	g.session = Session {
		active   = true,
		modality = mode,
		dragged  = g.live.ids[slot],
		slot     = slot,
		token    = token,
		revision = g.revision,
	}
}

// grid_begin_pointer starts a pointer drag on the visible card under the
// point. The grab offset and size are saved for the ghost.
grid_begin_pointer :: proc(g: ^Grid, expected: u64, px, py: f32) -> (token: u64, status: Status) {
	if s := check_revision(g, expected); s != .Ok {
		return 0, s
	}
	if g.session.active {
		return 0, .Busy
	}
	if !finite(px) || !finite(py) {
		return 0, .Invalid_Input
	}
	ci := frame_hit_cell(&g.frame, px, py)
	if ci < 0 {
		return 0, .Not_Hit
	}
	c := g.frame.cells[ci]
	slot, found := bank_slot(&g.live, c.id)
	if !found {
		return 0, .Unknown_Id
	}
	gx, gy := px - c.rect.x, py - c.rect.y
	if !finite(gx) || !finite(gy) || !finite(px - gx) || !finite(py - gy) {
		return 0, .Invalid_Input
	}
	tok, ok := issue_token(g)
	if !ok {
		return 0, .Exhausted
	}
	start_session(g, .Pointer, slot, tok)
	g.session.grab = {gx, gy}
	g.session.size = {c.rect.w, c.rect.h}
	g.session.point = {px, py}
	return tok, .Ok
}

// grid_begin_keyboard starts a drag of a focused visible id.
grid_begin_keyboard :: proc(g: ^Grid, expected: u64, id: u64) -> (token: u64, status: Status) {
	if s := check_revision(g, expected); s != .Ok {
		return 0, s
	}
	if g.session.active {
		return 0, .Busy
	}
	slot, found := bank_slot(&g.live, id)
	if !found {
		return 0, .Unknown_Id
	}
	if g.live.hidden[slot] {
		return 0, .Hidden_Id
	}
	tok, ok := issue_token(g)
	if !ok {
		return 0, .Exhausted
	}
	start_session(g, .Keyboard, slot, tok)
	return tok, .Ok
}

// check_session precedence: idle, stale revision, stale token, wrong mode.
@(private)
check_session :: proc(g: ^Grid, expected: u64, token: u64, mode: Modality) -> Status {
	s := &g.session
	if !s.active {
		return .Idle
	}
	if expected != g.revision || s.revision != g.revision {
		return .Stale_Revision
	}
	if token != s.token {
		return .Stale_Token
	}
	if mode != s.modality {
		return .Wrong_Mode
	}
	return .Ok
}

// resolve_pointer classifies a point against the committed frame, excluding
// the dragged card from the candidates of the hit row.
@(private)
resolve_pointer :: proc(g: ^Grid, px, py: f32) -> (p: Placement, hit: bool) {
	f := &g.frame
	row := frame_hit_row(f, px, py)
	if row < 0 {
		return {}, false
	}
	vr := f.vrows[row]
	cands: [2]u64
	nc := 0
	for k in 0 ..< vr.count {
		id := f.cells[vr.first + k].id
		if id != g.session.dragged {
			cands[nc] = id
			nc += 1
		}
	}
	rx := (px - vr.rect.x) / vr.rect.w
	ry := (py - vr.rect.y) / vr.rect.h
	return classify_drop(rx, ry, cands[:nc])
}

// ghost_finite checks the floating rectangle origin for a point.
@(private)
ghost_finite :: proc(s: ^Session, px, py: f32) -> bool {
	return finite(px) && finite(py) && finite(px - s.grab.x) && finite(py - s.grab.y)
}

// set_preview builds the projected frame with one placeholder for the
// dragged card. On failure the session is untouched.
@(private)
build_preview :: proc(g: ^Grid, p: Placement) -> bool {
	d := g.session.slot
	a, ok := bank_slot(&g.live, p.anchor)
	if !ok {
		return false
	}
	nr := project_rows(&g.live, d, a, p.kind, g.work_order, g.work_lens)
	if !build_frame(&g.frame_stage, &g.live, g.work_order, g.work_lens, nr, g.metrics, d) {
		return false
	}
	g.preview, g.frame_stage = g.frame_stage, g.preview
	return true
}

// grid_move_pointer recomputes the target from the committed frame. A finite
// miss is a successful move that clears the target and placeholder.
grid_move_pointer :: proc(g: ^Grid, expected: u64, token: u64, px, py: f32) -> (targeted: bool, status: Status) {
	if s := check_session(g, expected, token, .Pointer); s != .Ok {
		return false, s
	}
	if !ghost_finite(&g.session, px, py) {
		return false, .Invalid_Input
	}
	p, hit := resolve_pointer(g, px, py)
	if hit {
		if !build_preview(g, p) {
			return false, .Invalid_Geometry
		}
		g.session.has_target = true
		g.session.target = p
	} else {
		g.session.has_target = false
		g.session.target = {}
	}
	g.session.point = {px, py}
	return hit, .Ok
}

@(private)
direction_kind :: proc(dir: Direction) -> Placement_Kind {
	switch dir {
	case .Up:
		return .Before_Row_Of
	case .Down:
		return .After_Row_Of
	case .Left:
		return .Left_Of
	case .Right:
		return .Right_Of
	}
	return .Before_Row_Of
}

// grid_move_keyboard targets a visible anchor in a direction. The host owns
// focus selection and key translation.
grid_move_keyboard :: proc(g: ^Grid, expected: u64, token: u64, anchor: u64, dir: Direction) -> Status {
	if s := check_session(g, expected, token, .Keyboard); s != .Ok {
		return s
	}
	p := Placement{direction_kind(dir), anchor}
	_, _, vs := validate_drop(&g.live, g.session.dragged, p)
	if vs != .Ok {
		return vs
	}
	if !build_preview(g, p) {
		return .Invalid_Geometry
	}
	g.session.has_target = true
	g.session.target = p
	return .Ok
}

// commit_target applies the session target through the shared projection and
// ends the session. An unchanged arrangement keeps the revision.
@(private)
commit_target :: proc(g: ^Grid, p: Placement) -> Outcome {
	d, a, vs := validate_drop(&g.live, g.session.dragged, p)
	if vs != .Ok {
		return {vs, false}
	}
	out := apply_drop(g, d, a, p.kind)
	if out.status == .Ok && !out.changed {
		g.session = {}
	}
	return out
}

// grid_commit_pointer resolves the release point first. A miss is rejected
// with No_Target and nothing changes; the session stays cancellable.
grid_commit_pointer :: proc(g: ^Grid, expected: u64, token: u64, px, py: f32) -> Outcome {
	if s := check_session(g, expected, token, .Pointer); s != .Ok {
		return {s, false}
	}
	if !ghost_finite(&g.session, px, py) {
		return {.Invalid_Input, false}
	}
	p, hit := resolve_pointer(g, px, py)
	if !hit {
		return {.No_Target, false}
	}
	return commit_target(g, p)
}

grid_commit_keyboard :: proc(g: ^Grid, expected: u64, token: u64) -> Outcome {
	if s := check_session(g, expected, token, .Keyboard); s != .Ok {
		return {s, false}
	}
	if !g.session.has_target {
		return {.No_Target, false}
	}
	return commit_target(g, g.session.target)
}

// grid_cancel clears the session and overlays without touching committed data.
grid_cancel :: proc(g: ^Grid, expected: u64, token: u64) -> Status {
	s := &g.session
	if !s.active {
		return .Idle
	}
	if expected != g.revision || s.revision != g.revision {
		return .Stale_Revision
	}
	if token != s.token {
		return .Stale_Token
	}
	g.session = {}
	return .Ok
}
