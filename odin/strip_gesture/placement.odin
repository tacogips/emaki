package emaki_strip_gesture

// Pure placement and click-replay queries (gesture/placement.rs).
//
// Screen coordinates include the strip origin. Rectangles are half-open: the
// left and top edges are inclusive, the right and bottom edges exclusive. Empty
// or reversed rectangles and nonfinite geometry never hit. A far edge that
// overflows f32 is compared in f64. Epochs are compared as values.
//
// Transforms report failure instead of returning a nonfinite value: ok is false
// for a nonfinite input, zero overview zoom or an unrepresentable result.

Pane_Id :: u64

Size :: struct {
	w, h: f32,
}

Rect :: struct {
	x, y, w, h: f32,
}

Pane_Rect :: struct {
	id:   Pane_Id,
	rect: Rect,
}

Basis_Kind :: enum u8 {
	Normal,
	Overview,
}

// Basis_Mode: Normal has zoom_pct 0; Overview needs zoom_pct > 0.
Basis_Mode :: struct {
	kind:     Basis_Kind,
	zoom_pct: u32,
}

mode_normal :: proc() -> Basis_Mode {
	return Basis_Mode{kind = .Normal}
}

mode_overview :: proc(zoom_pct: u32) -> Basis_Mode {
	return Basis_Mode{kind = .Overview, zoom_pct = zoom_pct}
}

mode_valid :: proc(m: Basis_Mode) -> bool {
	switch m.kind {
	case .Normal:
		return m.zoom_pct == 0
	case .Overview:
		return m.zoom_pct > 0
	}
	return false
}

// Placement_Snapshot is captured at press and again at release. target is the
// pane under the pointer, absent when there is none (zero and max(u64) are
// valid IDs).
Placement_Snapshot :: struct {
	mode:         Basis_Mode,
	camera:       f32,
	viewport:     Size,
	origin:       Pos,
	layout_epoch: u64,
	target:       Maybe(Pane_Id),
	animating:    bool,
}

snapshot_valid :: proc(s: Placement_Snapshot) -> bool {
	return(
		mode_valid(s.mode) &&
		finite(s.camera) &&
		finite(s.viewport.w) &&
		finite(s.viewport.h) &&
		s.viewport.w >= 0 &&
		s.viewport.h >= 0 &&
		pos_finite(s.origin)
	)
}

// ---------------------------------------------------------------------------
// Coordinate transforms

normal_display_x :: proc(basis_x, camera_pos: f32) -> (x: f32, ok: bool) {
	if !finite(basis_x) || !finite(camera_pos) {
		return 0, false
	}
	r := basis_x - camera_pos
	if !finite(r) {
		return 0, false
	}
	return r, true
}

@(private)
zoom_factor :: proc(zoom_pct: u32) -> f32 {
	return f32(zoom_pct) / 100.0
}

overview_basis_x :: proc(geom_x: f32, overview_cam: u64, zoom_pct: u32) -> (x: f32, ok: bool) {
	if zoom_pct == 0 || !finite(geom_x) {
		return 0, false
	}
	r := geom_x + f32(overview_cam) * zoom_factor(zoom_pct)
	if !finite(r) {
		return 0, false
	}
	return r, true
}

overview_display_x :: proc(basis_x, overview_pos: f32, zoom_pct: u32) -> (x: f32, ok: bool) {
	if zoom_pct == 0 || !finite(basis_x) || !finite(overview_pos) {
		return 0, false
	}
	r := basis_x - overview_pos * zoom_factor(zoom_pct)
	if !finite(r) {
		return 0, false
	}
	return r, true
}

@(private)
rect_finite :: proc(r: Rect) -> bool {
	return finite(r.x) && finite(r.y) && finite(r.w) && finite(r.h)
}

// convert_basis multiplies x and width by the destination scale over the source
// scale (Normal is 1) and keeps y and height. Identical valid modes return the
// rectangle unchanged.
convert_basis :: proc(r: Rect, from, to: Basis_Mode) -> (Rect, bool) {
	if !mode_valid(from) || !mode_valid(to) || !rect_finite(r) {
		return {}, false
	}
	if from == to {
		return r, true
	}
	scale_of :: proc(m: Basis_Mode) -> f32 {
		if m.kind == .Overview {
			return zoom_factor(m.zoom_pct)
		}
		return 1
	}
	factor := scale_of(to) / scale_of(from)
	res := Rect{r.x * factor, r.y, r.w * factor, r.h}
	if !finite(factor) || !rect_finite(res) {
		return {}, false
	}
	return res, true
}

// ---------------------------------------------------------------------------
// Hit testing

@(private)
far_edge :: proc(a, length: f32) -> f64 {
	s := a + length
	if finite(s) {
		return f64(s)
	}
	return f64(a) + f64(length)
}

rect_contains :: proc(pos: Pos, r: Rect) -> bool {
	if !pos_finite(pos) || !rect_finite(r) || !(r.w > 0) || !(r.h > 0) {
		return false
	}
	if !(pos.x >= r.x) || !(pos.y >= r.y) {
		return false
	}
	return f64(pos.x) < far_edge(r.x, r.w) && f64(pos.y) < far_edge(r.y, r.h)
}

// pane_at returns the first ordered rectangle containing pos. The query is
// independent of any strip clipping.
pane_at :: proc(pos: Pos, rects: []Pane_Rect) -> (Pane_Id, bool) {
	for pr in rects {
		if rect_contains(pos, pr.rect) {
			return pr.id, true
		}
	}
	return 0, false
}

hits_chrome :: proc(pos: Pos, rects: []Rect) -> bool {
	for r in rects {
		if rect_contains(pos, r) {
			return true
		}
	}
	return false
}

// point_visible: pos lies in the half-open viewport at origin and, when a host
// clip is supplied, inside that clip too.
point_visible :: proc(pos, origin: Pos, viewport: Size, clip: Maybe(Rect)) -> bool {
	if !rect_contains(pos, Rect{origin.x, origin.y, viewport.w, viewport.h}) {
		return false
	}
	if c, has := clip.?; has {
		return rect_contains(pos, c)
	}
	return true
}

// ---------------------------------------------------------------------------
// Click replay

// click_still_valid is the Rust validity predicate. Both positions are re-hit
// against the release-time ordered rectangles and must resolve to the press
// target. The release snapshot's cached target and animation bit are not
// independent tests; derive hits from geometry and feed animation changes
// through placement_moved_step.
click_still_valid :: proc(
	press, now: Placement_Snapshot,
	placement_moved: bool,
	press_pos, release_pos: Pos,
	rects_at_release: []Pane_Rect,
) -> bool {
	if !snapshot_valid(press) || !snapshot_valid(now) {
		return false
	}
	target, has_target := press.target.?
	if !has_target {
		return false
	}
	if !(press.mode == now.mode &&
		   press.viewport == now.viewport &&
		   press.origin == now.origin &&
		   press.layout_epoch == now.layout_epoch &&
		   !press.animating &&
		   !placement_moved &&
		   press.camera == now.camera) {
		return false
	}
	a, a_ok := pane_at(press_pos, rects_at_release)
	b, b_ok := pane_at(release_pos, rects_at_release)
	return a_ok && b_ok && a == target && b == target
}

// click_replay_decision composes the visible-press requirement with
// click_still_valid: both points must also be inside the visible strip.
click_replay_decision :: proc(
	press, now: Placement_Snapshot,
	placement_moved: bool,
	press_pos, release_pos: Pos,
	rects_at_release: []Pane_Rect,
	clip: Maybe(Rect),
) -> bool {
	return(
		snapshot_valid(now) &&
		point_visible(press_pos, now.origin, now.viewport, clip) &&
		point_visible(release_pos, now.origin, now.viewport, clip) &&
		click_still_valid(press, now, placement_moved, press_pos, release_pos, rects_at_release)
	)
}

// placement_moved_step ORs the old flag with every cause of movement. Once
// true it stays true for any suffix.
placement_moved_step :: proc(
	prev: bool,
	snapshot, now: Placement_Snapshot,
	transition_active, spring_unsettled, gliding: bool,
) -> bool {
	return(
		prev ||
		transition_active ||
		spring_unsettled ||
		gliding ||
		now.layout_epoch != snapshot.layout_epoch ||
		now.origin != snapshot.origin
	)
}
