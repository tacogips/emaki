#+build darwin
package emaki_workspace_host

// The opted-in rich editing of the Rich pane: the toolbar strip above the text, the
// pictures and drawings of the panel, the file choice and the quote taken from the
// Reader. Everything here runs on the main thread.
//
// The buttons have names (rich_tools.name) but no native accessibility elements: Gekko's
// accessibility bridge subclasses the view, after which Gekko's ime no longer finds the
// text client and no pane can compose. See "Gekko gaps" in
// docs/migration/emaki-rich-blocks.md.

import "core:strings"
import "core:unicode/utf8"
import ri "../rich_images"
import rm "../rich_media"
import re "../rich_editor"
import rt "../rich_tools"
import sheet "../rich_tools/sheet"
import widgets "../widgets"
import sw "../strip_window"
import wv "./video"
import ui "../../vendor/gekko/ui"
import win "../../vendor/gekko/window"
import dec "./decision"

RICH_TOOL_HEIGHT :: 16.0

// Heap storage: the panel borrows blocks, and the toolbar borrows the panel.
Rich_Kit :: struct {
	loader:       rm.Loader,
	blocks:       re.Blocks,
	tools:        rt.Tools,
	sheet:        sheet.Sheet,
	band:         dec.Rect, // the toolbar strip above body
	mount_failed: bool,
}

// The Rich box with live rich editing, or nil.
@(private)
kit_box :: proc(ws: ^Workspace) -> ^Pane_Box {
	b := rich_box(ws)
	return b if b != nil && b.kit != nil && !b.dead else nil
}

@(private)
kit_open :: proc(b: ^Pane_Box) -> Error {
	kit, err := new(Rich_Kit, b.allocator)
	if err != nil || kit == nil {return .Allocation}
	b.kit = kit
	// Without a worker every picture keeps a truthful placeholder.
	pictures := ri.Picture_Source{user = kit, poll = picture_unavailable, drop = picture_ignore}
	if rm.open(&kit.loader, b.ws.allocator) {pictures = rm.source(&kit.loader)}
	config := re.Block_Config {
		pictures       = pictures,
		caller_customs = true,
		label_videos   = true,
		video_failed   = kit_video_failed,
		video_user     = b,
	}
	if re.attach_blocks(&b.panel, &kit.blocks, config) != .None {return .Component}
	kit.sheet = {user = b, number = kit_window_number}
	chooser := rt.Chooser{user = b, begin = kit_choose, poll = kit_poll, cancel = kit_cancel}
	if !rt.open(&kit.tools, &b.panel, chooser, kit_measure, nil, b.allocator) {return .Component}
	return .None
}

// Tools, then blocks, then the loader, all before the panel. False keeps the kit for a
// retry: a drawing is still pinned by a frame.
@(private)
kit_close :: proc(b: ^Pane_Box) -> bool {
	kit := b.kit
	if kit == nil {return true}
	rt.close(&kit.tools)
	if kit.blocks.self != nil && re.close_blocks(&b.panel) != .None {return false}
	rm.close(&kit.loader)
	free(kit, b.allocator)
	b.kit = nil
	return true
}

@(private)
picture_unavailable :: proc(_: rawptr, _: string) -> ri.Picture {
	return {state = .Failed, reason = .Unreadable}
}

@(private)
picture_ignore :: proc(_: rawptr, _: string) {}

@(private)
kit_video_failed :: proc(user: rawptr, id: u64) -> bool {
	b := (^Pane_Box)(user)
	return b.video != nil && b.video.element == id && wv.failed(b.video)
}

@(private)
kit_measure :: proc(_: rawptr, label: string) -> widgets.Metric {
	return {measure_text(label, TOOL_SIZE), RICH_TOOL_HEIGHT}
}

@(private)
kit_window_number :: proc(user: rawptr) -> int {
	ws := (^Pane_Box)(user).ws
	if ws.app == nil || ws.app.win == nil {return 0}
	number, ok := win.native_window_number(ws.app.win)
	return number if ok else 0
}

// A consumer's chooser wins. A scripted run never opens a sheet.
@(private)
kit_chooser :: proc(b: ^Pane_Box) -> rt.Chooser {
	if b.ws.cfg.rich_chooser.begin != nil {return b.ws.cfg.rich_chooser}
	if b.ws.silent {return {}}
	return sheet.chooser(&b.kit.sheet)
}

@(private)
kit_choose :: proc(user: rawptr, media: rt.Media) -> (u64, bool) {
	c := kit_chooser((^Pane_Box)(user))
	if c.begin == nil {return 0, false}
	return c.begin(c.user, media)
}

@(private)
kit_poll :: proc(user: rawptr, request: u64, out: []u8) -> (rt.Choice, int) {
	c := kit_chooser((^Pane_Box)(user))
	if c.poll == nil {return .Failed, 0}
	return c.poll(c.user, request, out)
}

@(private)
kit_cancel :: proc(user: rawptr, request: u64) {
	c := kit_chooser((^Pane_Box)(user))
	if c.cancel != nil {c.cancel(c.user, request)}
}

// Takes the toolbar strip from the top of the pane body, at most half of it.
@(private)
kit_band :: proc(b: ^Pane_Box) {
	kit := b.kit
	h := min(rt.height(&kit.tools, b.body.w), b.body.h / 2)
	if !(h > 0) {h = 0}
	kit.band = {b.body.x, b.body.y, b.body.w, h}
	b.body.y += h
	b.body.h -= h
}

@(private)
kit_band_clip :: proc(b: ^Pane_Box) -> dec.Rect {
	clip := b.placement.clip
	return dec.rect_intersect(b.kit.band, {clip.x, clip.y, clip.width, clip.height})
}

rich_band_at :: proc(b: ^Pane_Box, point: [2]f64) -> bool {
	return b.kit != nil && ui.area_contains(kit_band_clip(b), point.x, point.y)
}

// Publishes the buttons for the current placement. The published state is kept when
// nothing it depends on changed.
@(private)
kit_layout :: proc(b: ^Pane_Box) -> bool {
	if b.kit == nil || !b.has_placement {return false}
	m, ok := current_metrics(b.ws)
	if !ok {return false}
	area, clip := b.kit.band, kit_band_clip(b)
	return rt.layout(
		&b.kit.tools,
		{m.width, m.height},
		max(1, int(m.scale + 0.5)),
		{area.x, area.y, area.x + area.w, area.y + area.h},
		{clip.x, clip.y, clip.x + clip.w, clip.y + clip.h},
	)
}

kit_paint :: proc(b: ^Pane_Box, c: ^sw.Canvas) -> bool {
	kit := b.kit
	clip := kit_band_clip(b)
	if dec.rect_empty(clip) {return true}
	if !kit_layout(b) {return false}
	saved := c.clip
	defer c.clip = saved
	c.clip = to_sw_rect(clip)
	if !sw.canvas_fill(c, to_sw_rect(kit.band), RICH_BG) {return false}
	state := rt.state(&kit.tools)
	pressed := widgets.inspect(state).pressed
	focus, keyboard := rt.focused(&kit.tools)
	for i in 0 ..< widgets.box_count(state) {
		box, _ := widgets.box(state, i)
		if !box.visible {continue}
		r := dec.Rect{f64(box.rect.left), f64(box.rect.top), f64(box.rect.width), f64(box.rect.height)}
		fill := TOOL_BG
		if box.id == pressed {fill = TOOL_PRESSED}
		if box.disabled {fill = CHROME_BG}
		c.clip = to_sw_rect(dec.rect_intersect(r, clip))
		if sw.rect_empty(c.clip) {continue}
		if !sw.canvas_fill(c, to_sw_rect(r), fill) {return false}
		ink := HINT_TEXT if box.disabled else CHROME_TEXT
		if _, ok := sw.canvas_text(c, rt.label(rt.Action(box.action)), r.x + TOOL_PAD, r.y, r.h, TOOL_SIZE, ink); !ok {
			return false
		}
		if keyboard && rt.Action(box.action) == focus {
			edges := [4]dec.Rect{{r.x, r.y, r.w, 2}, {r.x, r.y + r.h - 2, r.w, 2}, {r.x, r.y, 2, r.h}, {r.x + r.w - 2, r.y, 2, r.h}}
			for edge in edges {
				if !sw.canvas_fill(c, to_sw_rect(edge), CHROME_FOCUS) {return false}
			}
		}
	}
	return true
}

// Settles one toolbar result and asks for the service a pending choice or picture needs.
@(private)
kit_settle :: proc(b: ^Pane_Box, r: re.Result) {
	rich_settle_result(b, r)
	service_ensure(b.ws)
}

// The toolbar owns a press that starts in its strip until release or cancellation.
rich_tools_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> (reply: sw.Reply, routed: bool) {
	if b.kit == nil || !kit_layout(b) {return {}, false}
	kind: widgets.Kind
	switch ev.phase {
	case .Down:
		kind = .Down
		// The edit needs the current viewport of the panel.
		_ = rich_configure(b, b.placement)
	case .Move:
		kind = .Move
	case .Up:
		kind = .Up
	}
	owned, r := rt.pointer(&b.kit.tools, {kind, {f32(ev.window.x), f32(ev.window.y)}})
	if !owned {return {}, false}
	kit_settle(b, r)
	capture: sw.Capture_Request
	if ev.phase == .Down {capture = .Acquire}
	if ev.phase == .Up {capture = .Release}
	return {handled = true, damage = r.redraw || r.changed, capture = capture}, true
}

// Keyboard mode of the toolbar. Not offered while the pane composes.
rich_tools_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> (reply: sw.Reply, owned: bool) {
	if b.kit == nil || pane_composing(b) {return {}, false}
	name: string
	buffer: [utf8.UTF_MAX]u8
	switch ev.code {
	case 49:
		name = "space"
	case 36, 76:
		name = "enter"
	case 53:
		name = "escape"
	case 48:
		name = "tab"
	case 123:
		name = "left"
	case 124:
		name = "right"
	case:
		letter := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
		name = "?"
		if letter != 0 {
			bytes, n := utf8.encode_rune(letter)
			buffer = bytes
			name = string(buffer[:n])
		}
	}
	_ = rich_configure(b, b.placement)
	r: re.Result
	owned, r = rt.key(&b.kit.tools, name, rich_mods(ev.mods), ev.is_repeat)
	if !owned {return {}, false}
	kit_settle(b, r)
	return {handled = true, damage = r.redraw || r.changed}, true
}

rich_tools_blur :: proc(b: ^Pane_Box) {
	if b.kit != nil {rt.blur(&b.kit.tools)}
}

// A Reader selection waiting to become a quote. Composition keeps it waiting.
@(private)
quote_apply :: proc(ws: ^Workspace) -> (damage: bool) {
	if len(ws.quote) == 0 {return}
	b := rich_box(ws)
	if b == nil || b.dead || !b.panel_ready || ws.closed {
		quote_release(ws)
		return
	}
	if pane_composing(b) {return}
	if b.has_placement {_ = rich_configure(b, b.placement)}
	r := re.edit(&b.panel, {kind = .Insert, text = ws.quote})
	if r.err == .Busy {return}
	quote_release(ws)
	rich_settle_result(b, r)
	if r.err != .None || ws.failed {return}
	_ = focus(ws, ws.dec_keys[b.spec_index], sw.now_ms(ws.app))
	return true
}

quote_release :: proc(ws: ^Workspace) {
	delete(ws.quote, ws.allocator)
	ws.quote = ""
}

// Takes the new Reader selection as a quote for the Rich pane. A later one replaces it.
quote_take :: proc(ws: ^Workspace, text: string) {
	if !ws.cfg.rich_editing || len(text) == 0 || rich_box(ws) == nil {return}
	quote, err := strings.concatenate({"> ", text, "\n"}, ws.allocator)
	if err != nil {
		fail(ws, .Allocation)
		return
	}
	quote_release(ws)
	ws.quote = quote
	service_ensure(ws)
}

// One eligible service turn outside host and panel callbacks.
rich_tools_service :: proc(ws: ^Workspace) {
	if ws.app == nil || ws.app.host.busy {return}
	damage := quote_apply(ws)
	if b := kit_box(ws); b != nil {
		kit := b.kit
		r := rt.service(&kit.tools)
		rich_settle_result(b, r)
		damage |= r.redraw || r.changed
		damage |= re.service_blocks(&b.panel)
		// A movie that arrived after start gets its mount here.
		if b.video == nil && !kit.mount_failed && video_element(b) != 0 {
			if video_mount(b) != .None {kit.mount_failed = true}
			damage = true
		}
	}
	if damage && !ws.failed {sw.host_damage(&ws.app.host)}
}

rich_tools_demand :: proc(ws: ^Workspace) -> bool {
	if len(ws.quote) > 0 {return true}
	b := kit_box(ws)
	if b == nil {return false}
	return rt.pending(&b.kit.tools) || re.blocks_pending(&b.panel) ||
	       b.video == nil && !b.kit.mount_failed && video_element(b) != 0
}
