#+build darwin
package editor_video

// The words of a movie slot. A failed movie shows one text above the control strip: its
// file name and, below it, the reason. A slot without a picture shows a title. A label that
// cannot be painted is left out.

import "core:strings"
import "core:unicode/utf8"
import d "decisions"
import mp "../media_playback"
import label "../media_label"
import re "../rich_editor"
import rich "../rich"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import gimg "../../vendor/gekko/images"
import gtext "../../vendor/gekko/text"

@(private)
Painters :: struct {
	renderer: ^gpu.Renderer, // borrowed; see release_renderer
	text:     gtext.Painter,
	images:   gimg.Painter,
	has_text, has_images: bool,
}

@(private)
CAPTION_COLOR :: [4]f32{0.96, 0.98, 1, 1}

// Drop both painters and the poster textures made for their renderer.
@(private)
release_painters :: proc(h: ^Host) {
	for &s in h.residents {gpu.release_texture(&s.poster_picture.texture)}
	if h.paint.has_text {gtext.painter_destroy(&h.paint.text)}
	if h.paint.has_images {gimg.painter_destroy(&h.paint.images)}
	h.paint = {}
}

@(private)
paint_renderer :: proc(h: ^Host, renderer: ^gpu.Renderer) -> bool {
	if renderer == nil {return false}
	if h.paint.renderer != nil && h.paint.renderer != renderer {release_painters(h)}
	h.paint.renderer = renderer
	return true
}

@(private)
paint_text :: proc(h: ^Host, renderer: ^gpu.Renderer) -> bool {
	if !paint_renderer(h, renderer) {return false}
	if !h.paint.has_text {
		if gtext.painter_init(&h.paint.text, renderer, h.allocator) != .None {
			h.paint.text = {}
			return false
		}
		h.paint.has_text = true
	}
	return true
}

@(private)
paint_images :: proc(h: ^Host, renderer: ^gpu.Renderer) -> bool {
	if !paint_renderer(h, renderer) {return false}
	if !h.paint.has_images {
		painter, err := gimg.painter_create(gpu.borrow_device(renderer))
		if err != .None {return false}
		h.paint.images, h.paint.has_images = painter, true
	}
	return true
}

@(private)
caption_line :: proc(h: ^Host, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, str: string, row: d.Control_Rect) {
	if row.h <= 0 || !paint_text(h, draw.renderer) {return}
	_ = label.line(&h.paint.text, enc, draw, str, {row.x, row.y, row.w, row.h}, CAPTION_COLOR, h.allocator)
}

// The longest file name a caption shapes: the path comes from the document.
@(private)
CAPTION_NAME_BYTES :: 255

@(private)
clamp_caption_name :: proc(name: string) -> string {
	if len(name) <= CAPTION_NAME_BYTES {return name}
	cut := CAPTION_NAME_BYTES
	for cut > 0 && !utf8.rune_start(name[cut]) {cut -= 1}
	return name[:cut]
}

// The words of a slot, borrowed from the resident. prefix and name make the title row.
@(private)
caption_words :: proc(s: ^Resident, pictured, failed: bool) -> (prefix, name, reason: string) {
	if failed {
		name = re.file_name(s.key.src)
		name = clamp_caption_name(name)
		return "Video unavailable: ", name, mp.error_text(s.failure)
	}
	if !pictured {prefix = "Video"}
	return
}

@(private)
caption_band :: proc(enc: ^gpu.Encoder, draw: ^rp.Media_Draw, row: d.Control_Rect) {
	if row.h <= 0 {return}
	band := rp.rect_intersect({row.x, row.y, row.w, row.h}, draw.clip)
	if rp.rect_empty(band) {return}
	quads := [1]gpu.Quad{{bounds = band, clip = band, rgba = {0.02, 0.025, 0.04, 1}}}
	gpu.emit_quads(draw.renderer, enc, draw.logical, draw.pixels, quads[:], nil)
}

// pictured: a poster or a decoded frame fills the slot, so it needs no title unless the
// movie failed. The reason has the lower row and survives when only one row fits.
@(private)
draw_caption :: proc(h: ^Host, s: ^Resident, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, pictured, failed: bool) {
	if !failed && pictured {return}
	content := content_rect(draw.slot)
	title, reason := d.caption_rows({content.x, content.y, content.width, content.height}, true, failed)
	prefix, name, _ := caption_words(s, pictured, failed)
	if failed {
		caption_band(enc, draw, reason)
		caption_band(enc, draw, title)
		caption_line(h, enc, draw, mp.error_text(s.failure), reason)
	}
	if title.h <= 0 {return}
	words, err := strings.concatenate({prefix, name}, h.allocator)
	if err != nil {return}
	defer delete(words, h.allocator)
	caption_line(h, enc, draw, words, title)
}

@(private)
unbound_words :: proc(h: ^Host, id, layout: u64) -> (name, reason: string, invalid: bool) {
	for el in re.state(h.panel).content.elements {
		if el.id != id {continue}
		video, movie := el.media.(rich.Video)
		if !movie {return "", "", false}
		if !d.supported_key(video.src, video.poster.present, video.poster.value) {
			return clamp_caption_name(re.file_name(video.src)), mp.error_text(.Path), true
		}
		for &s in h.residents {
			if s.layout != layout || layout == 0 {return "", "", false}
		}
		return "", "Video: plays when another leaves the view", false
	}
	return "", "", false
}

@(private)
draw_unbound_caption :: proc(h: ^Host, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, layout: u64) {
	name, words, invalid := unbound_words(h, draw.request.id, layout)
	if words == "" {return}
	content := content_rect(draw.slot)
	title, reason := d.caption_rows({content.x, content.y, content.width, content.height}, true, invalid)
	if !invalid {
		caption_line(h, enc, draw, words, title)
		return
	}
	caption_band(enc, draw, title)
	caption_band(enc, draw, reason)
	caption_line(h, enc, draw, words, reason)
	if title.h <= 0 {return}
	line, err := strings.concatenate({"Video unavailable: ", name}, h.allocator)
	if err != nil {return}
	defer delete(line, h.allocator)
	caption_line(h, enc, draw, line, title)
}
