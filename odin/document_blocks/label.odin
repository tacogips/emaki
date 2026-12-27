#+build darwin
package document_blocks

// The providers and their text. A document can only make a block show text or a plain
// panel: nothing here fails the frame unless the encoder itself is missing.

import "core:strings"
import "core:unicode/utf8"
import native "../document_host/native"
import ed "../editor_video/decisions"
import label "../media_label"
import mp "../media_playback"
import ma "../media_access"
import media "../media_layout"
import rich "../rich"
import ri "../rich_images"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import gimg "../../vendor/gekko/images"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"

@(private)
LABEL_COLOR :: rp.Color{0.25, 0.28, 0.34, 1}
@(private)
PANEL_COLOR :: rp.Color{0.90, 0.91, 0.93, 1}
@(private)
BAND_COLOR :: rp.Color{0.09, 0.11, 0.15, 1}
@(private)
LIGHT_COLOR :: rp.Color{0.96, 0.98, 1, 1}
@(private)
LINE_BYTES :: 512

// The painters for this renderer, made at the first use.
@(private)
painters :: proc(b: ^Blocks, renderer: ^gpu.Renderer) -> bool {
	if renderer == nil {return false}
	if b.renderer == renderer {return true}
	if b.renderer != nil {
		if len(b.drawings) > 0 {return false}
		release_painters(b)
	}
	if gtext.painter_init(&b.text, renderer, b.allocator) != .None {
		b.text = {}
		return false
	}
	if paths.painter_init(&b.paths, renderer) != .None {
		gtext.painter_destroy(&b.text)
		b.text, b.paths = {}, {}
		return false
	}
	pixels, err := gimg.painter_create(gpu.borrow_device(renderer))
	if err != .None {
		gtext.painter_destroy(&b.text)
		paths.painter_destroy(&b.paths)
		b.text, b.paths = {}, {}
		return false
	}
	b.pixels = pixels
	b.renderer = renderer
	return true
}

@(private)
plain :: proc(request: ^native.Block_Request, area: gpu.Rect) {
	native.emit_block_quad(request, rp.rect_intersect(area, request.media.clip), PANEL_COLOR)
}

@(private)
is_break :: proc(r: rune) -> bool {
	switch r {
	case '\n', '\v', '\f', '\r', 0x85, 0x2028, 0x2029:
		return true
	}
	return false
}

// One source line, cut at a rune boundary, with control characters as spaces. Allocated.
@(private)
sanitized :: proc(b: ^Blocks, line: string) -> (string, bool) {
	end := min(len(line), LINE_BYTES)
	for end > 0 && end < len(line) && !utf8.rune_start(line[end]) {end -= 1}
	out, err := strings.builder_make(0, end, b.allocator)
	if err != nil {return "", false}
	for r in line[:end] {
		strings.write_rune(&out, ' ' if r < 32 || r == 127 else r)
	}
	return strings.to_string(out), true
}

// One line at row. False: it could not be drawn.
@(private)
draw_row :: proc(b: ^Blocks, request: ^native.Block_Request, str: string, row: gpu.Rect, color: rp.Color) -> bool {
	clean, ok := sanitized(b, str)
	if !ok {return false}
	defer delete(clean, b.allocator)
	if b.labeled != nil {b.labeled(b.label_user, request.id, clean)}
	if !painters(b, request.renderer) {return false}
	draw := rp.Media_Draw{request = request.media, renderer = request.renderer, target = request.target}
	return label.line(&b.text, request.encoder, &draw, clean, row, color, b.allocator)
}

// Text from the top of area, one row per source line, as many rows as the area shows.
// Longer text is clipped, never wrapped. joined puts all parts on one line.
@(private)
draw_lines :: proc(b: ^Blocks, request: ^native.Block_Request, area: gpu.Rect, parts: []string, separate: bool) {
	owned: string
	texts := parts
	if !separate && len(parts) > 1 {
		joined, err := strings.concatenate(parts, b.allocator)
		if err != nil {
			plain(request, area)
			return
		}
		owned = joined
		texts = []string{owned}
	}
	defer delete(owned, b.allocator)
	row := 0
	for str in texts {
		start := 0
		for i := 0; i <= len(str); {
			r, w := rune(0), 1
			if i < len(str) {r, w = utf8.decode_rune_in_string(str[i:])}
			if i == len(str) || is_break(r) {
				y := area.y + f64(row) * label.LINE
				if y >= area.y + area.height {return}
				line_row := gpu.Rect{area.x, y, area.width, min(label.LINE, area.y + area.height - y)}
				if !draw_row(b, request, str[start:i], line_row, LABEL_COLOR) {
					plain(request, area)
					return
				}
				row += 1
				start = i + w
			}
			i += w
		}
	}
}

// The picture of a source fitted into area. False: it has none to draw.
@(private)
draw_picture :: proc(b: ^Blocks, request: ^native.Block_Request, x: ^Source, area: gpu.Rect) -> bool {
	if x == nil || x.slot == 0 {return false}
	draw := rp.Media_Draw{request = request.media, renderer = request.renderer, target = request.target}
	draw.id = x.slot
	draw.slot = area
	draw.clip = rp.rect_intersect(request.media.clip, area)
	if rp.rect_empty(draw.clip) {return true}
	provider := ri.provider(&b.images)
	ok := provider.draw(provider.user, request.encoder, &draw)
	gpu.set_clip(request.encoder, request.media.pixels, request.media.clip_px)
	return ok
}

@(private)
image_provider :: proc(user: rawptr, request: ^native.Block_Request, image: rich.Image) -> native.Provider_Result {
	b := (^Blocks)(user)
	if b == nil || b.self != b || request == nil || request.encoder == nil {return .Failed}
	area := request.media.slot
	x := source_of(b, image.src)
	if draw_picture(b, request, x, area) {return .Drawn}
	switch {
	case x != nil && x.refusal != .None:
		draw_lines(b, request, area, {"Image unavailable: ", image.alt}, false)
		draw_reason(b, request, area, ma.text(x.refusal))
	case x != nil && x.reason != .None:
		draw_lines(b, request, area, {"Image unavailable: ", image.alt}, false)
		draw_reason(b, request, area, ri.reason_text(x.reason))
	case x != nil && x.slot != 0:
		draw_lines(b, request, area, {"Image unavailable: ", image.alt}, false)
	case:
		draw_lines(b, request, area, {"Loading image…"}, false)
	}
	return .Drawn
}

// The reason on the row below the first.
@(private)
draw_reason :: proc(b: ^Blocks, request: ^native.Block_Request, area: gpu.Rect, reason: string) {
	if area.height <= label.LINE {return}
	below := gpu.Rect{area.x, area.y + label.LINE, area.width, min(label.LINE, area.height - label.LINE)}
	if !draw_row(b, request, reason, below, LABEL_COLOR) {plain(request, below)}
}

@(private)
video_provider :: proc(user: rawptr, request: ^native.Block_Request, video: rich.Video) -> native.Provider_Result {
	b := (^Blocks)(user)
	if b == nil || b.self != b || request == nil || request.encoder == nil {return .Failed}
	slot := request.media.slot
	v := record_of(b, request.id)
	p, _ := player_of(b, request.id)
	reason: string
	if v != nil && v.refusal != .None {
		reason = ma.text(v.refusal)
	} else if v != nil && v.failure != .None {
		reason = mp.error_text(v.failure)
	}
	// Playback is possible when the clip is known or a waiting video can be started.
	known := p == nil
	if p != nil && p.initialized {
		phase := mp.snapshot(&p.session).phase
		known = phase == .Idle || phase == .Decoding
	}
	strip := reason == "" && v != nil && known && slot.width >= 48 && slot.height >= 32
	content := slot
	if strip {content.height -= 20}
	plain(request, slot)
	poster: ^Source
	if video.poster.present {poster = source_of(b, video.poster.value)}
	shown := false
	if p != nil && p.texture != nil && painters(b, request.renderer) {
		fitted, ok := media.contain({content.x, content.y, content.width, content.height}, u32(p.width), u32(p.height))
		clip := rp.rect_intersect(request.media.clip, content)
		if ok && !rp.rect_empty(clip) {
			draws := [1]gimg.Draw{{texture = p.texture, bounds = {fitted.x, fitted.y, fitted.width, fitted.height}, clip = clip}}
			shown = gimg.emit_draws(&b.pixels, request.encoder, request.target, request.media.logical, draws[:]) == .None
			gpu.set_clip(request.encoder, request.media.pixels, request.media.clip_px)
		}
	}
	if !shown {shown = draw_picture(b, request, poster, content)}
	if reason != "" {
		rows_title, rows_reason := ed.caption_rows(control_rect(content), !shown, true)
		if rows_reason.h > 0 {
			band := gpu.Rect{rows_reason.x, rows_reason.y, rows_reason.w, rows_reason.h}
			native.emit_block_quad(request, rp.rect_intersect(band, request.media.clip), BAND_COLOR)
			_ = draw_row(b, request, reason, band, LIGHT_COLOR)
		}
		if rows_title.h > 0 {
			_ = draw_row(b, request, "Video", {rows_title.x, rows_title.y, rows_title.w, rows_title.h}, LABEL_COLOR)
		}
	} else if !shown {
		draw_lines(b, request, content, {"Video"}, false)
	}
	if strip {draw_strip(b, request, p)}
	return .Drawn
}

// The 20 point control strip of editor_video, with a 24 point toggle.
@(private)
draw_strip :: proc(b: ^Blocks, request: ^native.Block_Request, p: ^Player) {
	quad :: proc(request: ^native.Block_Request, r: gpu.Rect, color: rp.Color) {
		native.emit_block_quad(request, rp.rect_intersect(r, request.media.clip), color)
	}
	slot := request.media.slot
	y := slot.y + slot.height - 20
	// A video without a player offers Play.
	enabled, pause := true, false
	if p != nil {enabled, pause = transport(p)}
	color := rp.Color{0.40, 0.43, 0.47, 1}
	if enabled {color = LIGHT_COLOR}
	quad(request, {slot.x, y, slot.width, 20}, BAND_COLOR)
	if pause {
		for k in 0 ..< 2 {quad(request, {slot.x + 8 + 5 * f64(k), y + 5, 3, 10}, color)}
	} else {
		for k in 0 ..< 5 {quad(request, {slot.x + 8 + 2 * f64(k), y + 5 + f64(k), 2, 10 - 2 * f64(k)}, color)}
	}
	width := slot.width - 24
	quad(request, {slot.x + 24, y + 9, width, 2}, {0.32, 0.35, 0.40, 1})
	if !enabled || p == nil {return}
	view, found := rich.playback(&p.store, p.element)
	if !found || view.duration_ms == 0 || view.rate == 0 {return}
	ms := min(u128(view.position_slot) * 1000 / u128(view.rate), u128(view.duration_ms))
	quad(request, {slot.x + 24, y + 9, width * f64(u64(ms)) / f64(view.duration_ms), 2}, {0.2, 0.8, 1, 1})
}

@(private)
canvas_provider :: proc(user: rawptr, request: ^native.Block_Request, canvas: rich.Canvas) -> native.Provider_Result {
	b := (^Blocks)(user)
	if b == nil || b.self != b || request == nil || request.encoder == nil {return .Failed}
	draw_canvas(b, request, canvas)
	return .Drawn
}

@(private)
custom_provider :: proc(user: rawptr, request: ^native.Block_Request, custom: rich.Custom) -> native.Provider_Result {
	b := (^Blocks)(user)
	if b == nil || b.self != b || request == nil || request.encoder == nil {return .Failed}
	draw_custom(b, request, custom)
	return .Drawn
}
