#+build darwin
package emaki_strip_window

// The typed, pane-clipped command sink handed to a child's draw callback, and the per-slot
// ordered draw list it records into. Items keep strict paint order across quads, text
// sprites and custom operations; encode.odin emits maximal runs of one kind. A child can
// neither commit nor clear the window, widen its clip, or retain the sink: the Canvas value
// lives on the host's stack for the duration of one draw callback.

import controls "../controls"
import sc "../sprite_cache"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

Item_Kind :: enum u8 {
	Quad,
	Text,
	Custom,
}

Item :: struct {
	kind:  Item_Kind,
	index: int, // into quads, draws or customs
}

Custom_Rec :: struct {
	op:    Custom_Op,
	owner: Pane_Id,
}

// Reusable per-slot storage. Reset keeps capacity, so steady-state drawing allocates nothing.
Draw_List :: struct {
	quads:   [dynamic]gm.Quad,
	draws:   [dynamic]gtext.Draw,
	pins:    [dynamic]^Text_Entry,
	customs: [dynamic]Custom_Rec,
	items:   [dynamic]Item,
}

draw_list_init :: proc(l: ^Draw_List, allocator := context.allocator) {
	l.quads = make([dynamic]gm.Quad, 0, 0, allocator)
	l.draws = make([dynamic]gtext.Draw, 0, 0, allocator)
	l.pins = make([dynamic]^Text_Entry, 0, 0, allocator)
	l.customs = make([dynamic]Custom_Rec, 0, 0, allocator)
	l.items = make([dynamic]Item, 0, 0, allocator)
}

draw_list_destroy :: proc(l: ^Draw_List) {
	delete(l.quads)
	delete(l.draws)
	delete(l.pins)
	delete(l.customs)
	delete(l.items)
	l^ = {}
}

draw_list_empty :: proc(l: ^Draw_List) -> bool {
	return len(l.items) == 0 && len(l.pins) == 0 && len(l.customs) == 0
}

draw_list_clear :: proc(l: ^Draw_List) {
	clear(&l.quads)
	clear(&l.draws)
	clear(&l.pins)
	clear(&l.customs)
	clear(&l.items)
}

// Whether the frame retains payloads that need a release obligation.
draw_list_retains :: proc(l: ^Draw_List) -> bool {
	return len(l.pins) > 0 || len(l.customs) > 0
}

Canvas :: struct {
	list:     ^Draw_List,
	cache:    ^Text_Cache,
	slot:     int,
	owner:    Pane_Id,
	viewport: Rect, // the child's full bounds
	clip:     Rect, // the effective clip: never wider than the host computed
	target:   paths.Target,
	failed:   bool,
	text_status: Text_Status, // the last cache refusal
}

canvas_ok :: proc(c: ^Canvas) -> bool {
	return c != nil && c.list != nil && !c.failed
}

rect_empty :: proc(r: Rect) -> bool {
	return !(r.width > 0) || !(r.height > 0)
}

// Half-open overlap; the zero rectangle when it is empty.
rect_intersect :: proc(a, b: Rect) -> Rect {
	r, _ := ui.area_intersect(a, b)
	return r
}

// Fills a rectangle (straight alpha RGBA in [0, 1]) clipped to the pane.
canvas_fill :: proc(c: ^Canvas, r: Rect, rgba: [4]f32) -> bool {
	if !canvas_ok(c) {
		return false
	}
	if !gm.rect_valid(r) || !gm.color_valid(rgba) {
		c.failed = true
		return false
	}
	if rect_empty(rect_intersect(r, c.clip)) {
		return true
	}
	if _, err := append(&c.list.quads, gm.Quad{bounds = r, clip = c.clip, rgba = rgba}); err != nil {
		c.failed = true
		return false
	}
	if _, err := append(&c.list.items, Item{kind = .Quad, index = len(c.list.quads) - 1}); err != nil {
		_ = pop(&c.list.quads)
		c.failed = true
		return false
	}
	return true
}

// Draws one line of text. `pen_x` is the left of the line, `top` and `height` the line box;
// the baseline is centered in it. Returns the advance in points. The bytes are copied into
// cache-owned storage. Text is clipped to the pane clip.
canvas_text :: proc(c: ^Canvas, text: string, pen_x, top, height, size: f64, rgba: [4]f32, emphasis: gtext.Emphasis_Flags = {}) -> (advance: f64, ok: bool) {
	return canvas_line(c, text, pen_x, top, height, size, rgba, emphasis, false)
}

// Badge edges and horizontal spacing are part of the overlay layout.
canvas_badge :: proc(c: ^Canvas, str: string, pen_x, top, height, size: f64, rgba: [4]f32) -> (f64, bool) {
	return canvas_line(c, str, pen_x, top, height, size, rgba, {}, true)
}

@(private)
canvas_line :: proc(c: ^Canvas, text: string, pen_x, top, height, size: f64, rgba: [4]f32,
                    emphasis: gtext.Emphasis_Flags, badge: bool) -> (f64, bool) {
	if !canvas_ok(c) || c.cache == nil {
		return 0, false
	}
	if len(text) == 0 {
		return 0, true
	}
	scale, sok := gtext.scale_for_target(c.target.logical.x, c.target.logical.y, c.target.pixels.x, c.target.pixels.y)
	if !sok {
		c.failed = true
		return 0, false
	}
	entry, st := tc_get(c.cache, text, size, rgba, scale, c.slot, emphasis)
	if st != .Ok {
		c.failed = true
		c.text_status = st
		return 0, false
	}
	baseline := top + (height - entry.ascent - entry.descent) / 2 + entry.ascent
	if badge do baseline = controls.baseline(top, height, sc.label_text(entry), scale.y)
	if !canvas_append_text(c, entry, {pen_x, baseline}, c.clip) do return 0, false
	return entry.advance, true
}

// lifetime: the cache owns entry. Its pin transfers to the draw list on success.
@(private)
canvas_append_text :: proc(c: ^Canvas, entry: ^Text_Entry, pen: [2]f64, clip: Rect) -> bool {
	if _, err := append(&c.list.pins, entry); err != nil {
		tc_unpin(c.cache, entry, c.slot)
		c.failed = true
		return false
	}
	d := gtext.Draw{sprite = &entry.sprite, baseline = pen, clip = clip}
	if _, err := append(&c.list.draws, d); err != nil {
		_ = pop(&c.list.pins)
		tc_unpin(c.cache, entry, c.slot)
		c.failed = true
		return false
	}
	if _, err := append(&c.list.items, Item{kind = .Text, index = len(c.list.draws) - 1}); err != nil {
		_ = pop(&c.list.draws)
		_ = pop(&c.list.pins)
		tc_unpin(c.cache, entry, c.slot)
		c.failed = true
		return false
	}
	return true
}

// Records a custom operation. `prepare` runs now, while the child's borrows are valid.
// A refused prepare fails the canvas and records nothing.
canvas_custom :: proc(c: ^Canvas, op: Custom_Op) -> bool {
	if !canvas_ok(c) || op.encode == nil || op.retire == nil {
		return false
	}
	rec := Custom_Rec {
		op    = op,
		owner = c.owner,
	}
	rec.op.viewport = c.viewport
	rec.op.clip = c.clip
	if op.prepare != nil && !op.prepare(op.user, c.viewport, c.clip, c.target) {
		c.failed = true
		return false
	}
	if _, err := append(&c.list.customs, rec); err != nil {
		op.retire(op.user)
		c.failed = true
		return false
	}
	if _, err := append(&c.list.items, Item{kind = .Custom, index = len(c.list.customs) - 1}); err != nil {
		_ = pop(&c.list.customs)
		op.retire(op.user)
		c.failed = true
		return false
	}
	return true
}

// A place in the canvas that an overlay can return to.
Canvas_Mark :: struct {
	list: List_Mark,
	clip: Rect,
}

canvas_mark :: proc(c: ^Canvas) -> Canvas_Mark {
	return {list_mark(c.list), c.clip}
}

// Takes back everything drawn since the mark and makes the canvas usable again. Only for a canvas
// that was usable at the mark. Custom operations belong to the host, so they refuse the return.
canvas_rollback :: proc(c: ^Canvas, mark: Canvas_Mark) -> bool {
	l := c.list
	if len(l.customs) != mark.list.customs {return false}
	for e in l.pins[mark.list.pins:] {tc_unpin(c.cache, e, c.slot)}
	resize(&l.quads, mark.list.quads)
	resize(&l.draws, mark.list.draws)
	resize(&l.pins, mark.list.pins)
	resize(&l.items, mark.list.items)
	c.clip, c.failed, c.text_status = mark.clip, false, .Ok
	return true
}

// Whether the last text refusal can pass by itself: frames in flight hold part of the cache.
canvas_contended :: proc(c: ^Canvas) -> bool {
	return c.text_status == .Busy && int(tc_pin_count(c.cache)) > len(c.list.pins)
}
