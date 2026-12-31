#+build darwin
package emaki_workspace_host

// Strip side of the optional inline movie. The mount in ./video owns media and
// GPU state. This file owns panel edits, strip hooks and foreground checks.

import "core:math"
import "core:strings"
import wv "./video"
import ev "../editor_video"
import video_keys "../editor_video/decisions"
import rich "../rich"
import rc "../rich_commands"
import rich_editor "../rich_editor"
import rp "../rich_paint"
import sw "../strip_window"
import gm "../../vendor/gekko/gpu"
import dec "./decision"

// The maximum pane border. With a movie the Rich viewport stays inside it.
VIDEO_BORDER :: 2

video_box :: proc(ws: ^Workspace) -> ^Pane_Box {
	if ws == nil {return nil}
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && b.video != nil {return b}
	}
	return nil
}

// Borrow the mount for observation. Nil without the video option.
video_mounted :: proc(ws: ^Workspace) -> ^wv.Mount {
	b := video_box(ws)
	return b.video if b != nil else nil
}

@(private)
video_attach :: proc(b: ^Pane_Box) -> Error {
	if len(b.ws.cfg.video) == 0 {return .None}
	return video_mount(b)
}

@(private)
video_mount :: proc(b: ^Pane_Box) -> Error {
	mount, err := new(wv.Mount, b.allocator)
	if err != nil || mount == nil {return .Allocation}
	folder := video_keys.poster_folder(b.ws.cfg.video)
	roots := []string{folder}
	if folder == "" {roots = nil}
	if !wv.attach(mount, &b.panel, b.allocator, roots) {
		free(mount, b.allocator)
		return .Component
	}
	b.video = mount
	return .None
}

// Releases the mount once its work is terminal. False keeps it for a retry.
@(private)
video_release :: proc(b: ^Pane_Box, wait := false) -> bool {
	if b.video == nil {return true}
	closed := wv.close_wait(b.video) if wait else wv.close(b.video)
	if !closed {return false}
	free(b.video, b.allocator)
	b.video = nil
	return true
}

// The first movie in the visible part of the current layout, else the first one.
@(private)
video_element :: proc(b: ^Pane_Box) -> u64 {
	elements := rich_editor.state(&b.panel).content.elements
	if view, ok := rich_editor.view(&b.panel); ok && b.panel.vp_valid {
		bounds, clip := b.panel.vp.bounds, b.panel.vp.clip
		visible := sw.rect_intersect(clip, bounds)
		for placed in view.media {
			slot := rp.irect_to_rect(placed.rect, {bounds.x, bounds.y})
			if sw.rect_empty(sw.rect_intersect(slot, visible)) {continue}
			for el in elements {
				if el.id != placed.id {continue}
				if _, movie := el.media.(rich.Video); movie {return el.id}
				break
			}
		}
	}
	for el in elements {
		if _, movie := el.media.(rich.Video); movie {return el.id}
	}
	return 0
}

// One movie block at the end of the first line, on the first layout with real
// metrics. The forced focus flag is panel state only. Strip focus and first
// responder do not change.
@(private)
video_insert :: proc(b: ^Pane_Box, viewport: rich_editor.Viewport) -> bool {
	p := &b.panel
	selection := rich_editor.selected_range(p)
	before := rich_editor.length_utf16(p)
	text := rich_editor.state(p).content.text
	line := strings.index_byte(text, '\n')
	if line < 0 {line = len(text)}
	at := rc.byte_to_utf16(text, uint(line))

	step :: proc(b: ^Pane_Box, r: rich_editor.Result) -> bool {
		rich_settle_result(b, r)
		return r.err == .None
	}
	forced := viewport
	forced.focused = true
	if !step(b, rich_editor.configure(p, forced, b.rich_style)) {return false}
	select := rich_editor.Event{kind = .Select, target = {present = true, value = {at, at}}}
	if !step(b, rich_editor.dispatch(p, select)) {return false}
	existing := make([dynamic]u64, context.temp_allocator)
	for el in rich_editor.state(p).content.elements {append(&existing, el.id)}
	inserted := rich_editor.dispatch(p, rich_editor.Event{kind = .Insert_Element, media = rich.Video{src = b.ws.cfg.video}})
	if !step(b, inserted) || !inserted.changed {return false}
	found := 0
	next: for el in rich_editor.state(p).content.elements {
		for id in existing {
			if id == el.id {continue next}
		}
		found += 1
	}
	if found != 1 {return false}
	added := rich_editor.length_utf16(p) - before
	if selection.from > at {selection.from += added}
	if selection.to > at {selection.to += added}
	restore := rich_editor.Event{kind = .Select, target = {present = true, value = selection}}
	if !step(b, rich_editor.dispatch(p, restore)) {return false}
	return step(b, rich_editor.configure(p, viewport, b.rich_style)) && rich_editor.layout(p) == .None
}

@(private)
Video_Media :: struct {
	box:      ^Pane_Box,
	fallback: rp.Media_Provider,
}

// Movie slots get the existing matte, poster and controls. Every other request
// goes once to the existing embed provider.
@(private)
video_media :: proc(user: rawptr, enc: ^gm.Encoder, req: ^rp.Media_Draw) -> bool {
	scope := (^Video_Media)(user)
	p := &scope.box.panel
	for el in rich_editor.state(p).content.elements {
		if el.id != req.id {continue}
		if _, movie := el.media.(rich.Video); movie && p.media_attached && p.media_observer.draw_video != nil {
			o := p.media_observer
			return o.draw_video(o.user, enc, req, p.layout_gen)
		}
		break
	}
	return scope.fallback.draw == nil || scope.fallback.draw(scope.fallback.user, enc, req)
}

// Call after drain and reconcile, inside the frame scope and before
// host_begin_attempt. True means defer this frame.
video_gate :: proc(ws: ^Workspace, renderer: ^gm.Renderer) -> bool {
	b := video_box(ws)
	if b == nil || b.dead || ws.app == nil || ws.app.host.busy {return false}
	eligible := false
	if !ws.app.host.anim && b.has_placement && b.tier != .Offscreen && b.placement.visible {
		if _, matches := rich_metrics_now(b, b.placement); matches {
			eligible = rich_configure(b, b.placement)
		}
	}
	b.video.element = video_element(b)
	siblings := wv.Siblings{provider = ws.cfg.embeds, fallback = {draw = embed_missing}, pages = b.doc_pages[:]}
	deferred := wv.gate(b.video, eligible, eligible, renderer, &ws.app.tp, siblings)
	if wv.wake(b.video) {ws.retry_display = true}
	return deferred
}

// Call after the strip encoder of slot `idx` has ended. True means the caller
// must not submit this command.
video_append :: proc(ws: ^Workspace, renderer: ^gm.Renderer, cmd: ^gm.Command, pass: ^gm.Pass, idx: int) -> bool {
	b := video_box(ws)
	if b == nil || b.dead || ws.closed || ws.failed || ws.app == nil || idx < 0 || idx >= len(ws.app.host.slots) {return false}
	slot := &ws.app.host.slots[idx]
	at := -1
	for item, i in slot.list.items {
		if item.kind == .Custom && slot.list.customs[item.index].owner == b.host_id {at = i}
	}
	if at < 0 {return false}
	b.video.element = video_element(b)
	areas: [ev.MAX_MOVIES]wv.Area
	show: [ev.MAX_MOVIES]u64
	count := 0
	for area in wv.areas(b.video, &areas) {
		if video_covered(&slot.list, at + 1, area.box, ws.metrics.width, ws.metrics.height, ws.metrics.pixel_w, ws.metrics.pixel_h) {continue}
		show[count] = area.id
		count += 1
	}
	abandon := wv.append_regions(b.video, renderer, cmd, gm.color_target(pass), show[:count], idx, slot.inc)
	if wv.wake(b.video) {ws.retry_display = true}
	return abandon
}

// Any later slot item that reaches the movie area suppresses the movie.
video_covered :: proc(list: ^sw.Draw_List, start: int, box: wv.Box, width, height: f64, pixel_w, pixel_h: int) -> bool {
	if !(width > 0) || !(height > 0) {return true}
	sx, sy := f64(pixel_w) / width, f64(pixel_h) / height
	for item in list.items[start:] {
		r: sw.Rect
		switch item.kind {
		case .Quad:
			q := list.quads[item.index]
			r = sw.rect_intersect(q.bounds, q.clip)
		case .Text:
			draw := list.draws[item.index]
			s := draw.sprite
			if s == nil || s.width == 0 || s.height == 0 {continue}
			if !(s.scale.x > 0) || !(s.scale.y > 0) {return true}
			bounds := sw.Rect{draw.baseline.x + f64(s.left) / s.scale.x, draw.baseline.y + f64(s.top) / s.scale.y,
			                  f64(s.width) / s.scale.x, f64(s.height) / s.scale.y}
			r = sw.rect_intersect(bounds, draw.clip)
		case .Custom:
			r = list.customs[item.index].op.clip
		}
		if sw.rect_empty(r) {continue}
		if i64(math.floor(r.x * sx)) < box.right && box.left < i64(math.ceil((r.x + r.width) * sx)) &&
		   i64(math.floor(r.y * sy)) < box.bottom && box.top < i64(math.ceil((r.y + r.height) * sy)) {
			return true
		}
	}
	return false
}

// One eligible service turn outside host and panel callbacks.
video_service :: proc(ws: ^Workspace) {
	b := video_box(ws)
	if b == nil || b.dead || ws.app == nil || ws.app.host.busy {return}
	b.video.element = video_element(b)
	if wv.service(b.video) && b.tier != .Offscreen {sw.host_refresh(&ws.app.host)}
	if wv.wake(b.video) {ws.retry_display = true}
}

video_demand :: proc(ws: ^Workspace) -> bool {
	b := video_box(ws)
	return b != nil && !b.dead && wv.needs_service(b.video)
}

// Final teardown while the renderer is still alive. The caller has drained
// and reconciled its strip slots.
video_shutdown :: proc(ws: ^Workspace) -> bool {
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && !video_release(b, true) {return false}
	}
	return true
}

@(private)
video_clip :: proc(b: ^Pane_Box, pl: sw.Placement, clip: dec.Rect) -> dec.Rect {
	if b.video == nil {return clip}
	inner := dec.Rect{pl.bounds.x + VIDEO_BORDER, pl.bounds.y + VIDEO_BORDER,
	                  pl.bounds.width - 2 * VIDEO_BORDER, pl.bounds.height - 2 * VIDEO_BORDER}
	return dec.rect_intersect(clip, inner)
}
