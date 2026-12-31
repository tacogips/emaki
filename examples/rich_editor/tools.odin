#+build darwin
package main

// The toolbar above the editor, the pictures and drawings of the document and the file
// sheet. All of it runs on the main thread.
//
// The window exposes the painted buttons through a Gekko accessibility region.

import "core:fmt"
import "core:os"
import ev "../../odin/editor_video"
import wv "../../odin/workspace_host/video"
import decor "../../odin/decor"
import editor "../../odin/rich_editor"
import rm "../../odin/rich_media"
import rt "../../odin/rich_tools"
import sheet "../../odin/rich_tools/sheet"
import widgets "../../odin/widgets"
import va "../../odin/view_access"
import paint "../../odin/widgets/paint"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

LABEL_SIZE :: 14.0

// Zero initialize. Lives in App, whose address is stable.
Toolbar :: struct {
	loader:  rm.Loader,
	blocks:  editor.Blocks,
	tools:   rt.Tools,
	sheet:   sheet.Sheet,
	view:    paint.View,
	palette: decor.Palette,
	ticket:  paint.Ticket,
	window:  ^window.Window,
	logical: [2]f64,
	scale:   int,
	movies:  wv.Mount,
	movie_frame: u64,
	access: va.Access,
	access_dirty: bool,
}

measure :: proc(_: rawptr, label: string) -> widgets.Metric {
	line: gtext.Line
	if gtext.line_init(&line, label, "", LABEL_SIZE) != .None {return {}}
	defer gtext.line_destroy(&line)
	m := gtext.line_metrics(&line)
	return {m.advance, m.height}
}

toolbar_height :: proc(bar: ^Toolbar, width: f64) -> f64 {
	return 0 if bar == nil else rt.height(&bar.tools, width)
}

@(private = "file")
window_number :: proc(user: rawptr) -> int {
	bar := (^Toolbar)(user)
	number, ok := window.native_window_number(bar.window)
	return number if ok else 0
}

@(private = "file")
open :: proc(user: rawptr, p: ^editor.Panel, w: ^window.Window, r: ^gm.Renderer) -> bool {
	bar := (^Toolbar)(user)
	bar.window = w
	if !rm.open(&bar.loader, context.allocator) {return false}
	config := editor.Block_Config {
		pictures     = rm.source(&bar.loader),
		label_videos = true,
		video_hint   = "Playback could not start",
	}
	if editor.attach_blocks(p, &bar.blocks, config) != .None {return false}
	_ = wv.attach(&bar.movies, p, context.allocator)
	bar.sheet = {user = bar, number = window_number}
	if !rt.open(&bar.tools, p, sheet.chooser(&bar.sheet), measure, nil, context.allocator) {return false}
	if decor.palette_init_default(&bar.palette) != .None {return false}
	if paint.init(&bar.view, r, context.allocator) != .None {return false}
	// lifetime: Toolbar owns the callback data until chrome closes.
	if !va.open(&bar.access, w, access_wake, bar, context.allocator) {
		fmt.eprintln("rich editor: the toolbar has no accessibility elements")
	}
	return true
}

@(private = "file")
layout :: proc(bar: ^Toolbar) -> bool {
	if bar.scale < 1 {return false}
	area := widgets.Rect{0, 0, bar.logical.x, toolbar_height(bar, bar.logical.x)}
	return rt.layout(&bar.tools, bar.logical, bar.scale, area, area)
}

// The painted copy of the rows. The button of keyboard mode takes the selected colour.
@(private = "file")
paint_rows :: proc(bar: ^Toolbar) -> bool {
	items: [rt.ACTIONS]widgets.Item
	rows: [rt.ACTIONS]widgets.Row
	focus, keyboard := rt.focused(&bar.tools)
	count, used := 0, 0
	for row in rt.rows(&bar.tools) {
		start := used
		for item in row.items {
			items[used] = item
			items[used].selected = keyboard && item.action == widgets.Action(focus)
			used += 1
		}
		rows[count] = {origin = row.origin, clip = row.clip, items = items[start:used]}
		count += 1
	}
	_, err := paint.update(&bar.view, bar.logical, bar.scale, rows[:count], &bar.palette, "", LABEL_SIZE)
	return err == .None
}

@(private = "file")
encode :: proc(user: rawptr, cmd: ^gm.Command, pass: ^gm.Pass, pixels: [2]int, logical: [2]f64) -> bool {
	bar := (^Toolbar)(user)
	if !(logical.x > 0) {return false}
	bar.logical, bar.scale = logical, int(f64(pixels.x) / logical.x + 0.5)
	if !layout(bar) || !paint_rows(bar) {return false}
	target := gm.color_target(pass)
	enc := gm.begin_preserving(cmd, pass, target)
	if enc == nil {return false}
	gm.restore_full(enc, pixels)
	ticket, _, err := paint.encode(&bar.view, enc, target, pixels)
	gm.end_overlay(enc)
	if err != .None {
		if ticket.serial != 0 {_ = paint.retire(&bar.view, ticket)}
		return false
	}
	bar.ticket = ticket
	bar.access_dirty = true
	return true
}

@(private = "file")
retired :: proc(user: rawptr) {
	bar := (^Toolbar)(user)
	if bar.ticket.serial != 0 {_ = paint.retire(&bar.view, bar.ticket)}
	bar.ticket = {}
}

@(private = "file")
pointer :: proc(user: rawptr, event: editor.Event) -> (owned: bool, result: editor.Result) {
	bar := (^Toolbar)(user)
	kind: widgets.Kind
	#partial switch event.kind {
	case .Down:
		kind = .Down
	case .Drag:
		kind = .Move
	case .Up:
		kind = .Up
	case .Cancel:
		kind = .Cancel
	case:
		return
	}
	return rt.pointer(&bar.tools, {kind, {f32(event.x), f32(event.y)}})
}

@(private = "file")
key :: proc(user: rawptr, name: string, mods: window.Modifiers, repeat: bool) -> (owned: bool, result: editor.Result) {
	return rt.key(&(^Toolbar)(user).tools, name, mods, repeat)
}

@(private = "file")
service :: proc(user: rawptr) -> editor.Result {
	bar := (^Toolbar)(user)
	r := rt.service(&bar.tools)
	if !r.changed && !r.redraw && r.err == .None {
		if _, id, ok := va.next(&bar.access); ok && layout(bar) {r = rt.press_node(&bar.tools, id)}
	}
	access_sync(bar)
	if editor.service_blocks(bar.tools.panel) {r.redraw = true}
	if wv.service(&bar.movies) {r.redraw = true}
	if wv.wake(&bar.movies) {r.redraw = true}
	return r
}

@(private = "file")
pending :: proc(user: rawptr) -> bool {
	bar := (^Toolbar)(user)
	if va.is_open(&bar.access) && (bar.access_dirty || va.pending(&bar.access)) {return true}
	return rt.pending(&bar.tools) || editor.blocks_pending(bar.tools.panel) || wv.needs_service(&bar.movies)
}

// Also after a partial open. Frames are already retired.
@(private = "file")
close :: proc(user: rawptr) {
	bar := (^Toolbar)(user)
	if !va.close(&bar.access) {
		fmt.eprintln("Accessibility still attached while closing the editor")
		os.exit(1)
	}
	if !wv.close_wait(&bar.movies) {
		fmt.eprintln("Video playback could not drain while closing the editor")
		os.exit(1)
	}
	rt.close(&bar.tools)
	if bar.blocks.self != nil {_ = editor.close_blocks(bar.blocks.panel)}
	rm.close(&bar.loader)
	_, _ = paint.close(&bar.view)
	decor.palette_destroy(&bar.palette)
}

chrome :: proc(bar: ^Toolbar) -> editor.Window_Chrome {
	return {
		user = bar, open = open, encode = encode, retired = retired, pointer = pointer,
		key = key, service = service, pending = pending, close = close,
		movies = {user = bar, gate = movie_gate, append = movie_append, retired = movie_retired},
	}
}

@(private)
movie_gate :: proc(user: rawptr, p: ^editor.Panel, renderer: ^gm.Renderer, painter: ^gtext.Painter) -> bool {
	bar := (^Toolbar)(user)
	return wv.gate(&bar.movies, p.vp_valid, p.vp_valid, renderer, painter, {})
}

@(private)
movie_append :: proc(user: rawptr, renderer: ^gm.Renderer, cmd: ^gm.Command, target: ^gm.Target) -> bool {
	bar := (^Toolbar)(user)
	if bar.movie_frame == max(u64) {return false}
	bar.movie_frame += 1
	areas: [ev.MAX_MOVIES]wv.Area
	show: [ev.MAX_MOVIES]u64
	visible := wv.areas(&bar.movies, &areas)
	for area, i in visible {show[i] = area.id}
	return wv.append_regions(&bar.movies, renderer, cmd, target, show[:len(visible)], 0, bar.movie_frame)
}

@(private)
movie_retired :: proc(user: rawptr, submitted, success: bool) {
	bar := (^Toolbar)(user)
	wv.retire(&bar.movies, 0, bar.movie_frame, submitted, success)
}

@(private = "file")
access_wake :: proc(user: rawptr) {window.request_display((^Toolbar)(user).window)}

@(private = "file")
access_sync :: proc(bar: ^Toolbar) {
	if !bar.access_dirty || !va.is_open(&bar.access) {return}
	bar.access_dirty = false
	nodes: [rt.ACTIONS]va.Node
	n := rt.nodes(&bar.tools, &nodes) if layout(bar) else 0
	_ = va.sync(&bar.access, 0, rt.TOOLBAR_NAME, {0, 0, bar.logical.x, toolbar_height(bar, bar.logical.x)}, nodes[:n])
}
