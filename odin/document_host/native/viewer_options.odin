#+build darwin
package document_host_native

import "base:runtime"
import "core:math"
import dh ".."
import "../../document"
import gpu "../../../vendor/gekko/gpu"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

// The Viewer owns the encoder and painter. The frame and its handles are
// borrowed for draw; the application owns any sprites it creates.
Area_Frame :: struct {
	using target: Target,
	encoder: ^gpu.Encoder,
	painter: ^text.Painter,
	rect: gpu.Rect, // window points
	scale: f64,
	focused, active: bool,
	ink: Ink,
}

Area_Key :: struct {code: u16, rune: rune, modifiers: win.Modifiers, is_repeat: bool}

Area :: struct {
	user: rawptr, // lifetime: application owns callback data until safe return
	draw: proc(user: rawptr, f: ^Area_Frame) -> bool,
	pointer: proc(user: rawptr, e: win.Pointer), // area-local points
	scroll: proc(user: rawptr, e: win.Scroll), // area-local points
	key: proc(user: rawptr, k: Area_Key) -> bool,
	edit: proc(user: rawptr, op: ime.Edit_Op) -> bool,
	takes_view: bool,
	focus: proc(user: rawptr, active: bool, view: rawptr) -> bool,
	released: proc(user: rawptr),
}

Strip :: struct {using area: Area, height: f64}
Side_Pane :: struct {
	using area: Area,
	shown: bool,
	width, min, max, content_min: f64,
	resized: proc(user: rawptr, width: f64),
}

Viewer_Focus :: enum u8 {Document, Strip, Pane}

// Text and ranges are borrowed for receive. Djot ranges index the projection.
Selected :: struct {text: string, ranges: []document.Range, picked, in_source: bool}

Selection_Action :: struct {
	label: string,
	user: rawptr, // lifetime: application owns label and callback data until safe return
	receive: proc(user: rawptr, s: Selected),
}

// An unused key equivalent may be followed by keyDown for the same key.
// While a view is lent, its owner handles keys through its Gekko session.
Shortcut :: struct {
	user: rawptr, // lifetime: application owns callback data until safe return
	key: proc(user: rawptr, k: Area_Key) -> bool,
}

Viewer_Options :: struct {
	sink: dh.Copy_Sink,
	strokes: Lasso_Sink,
	retain_lasso: bool,
	driver: Unattended_Driver,
	map_allocator: runtime.Allocator,
	blocks: Block_Hooks,
	ink: Maybe(Ink),
	place: Maybe(Place),
	action: Selection_Action,
	shortcut: Shortcut,
	strip: Strip,
	pane: Side_Pane,
}

// Synchronous, main-thread viewer. A nil control disables runtime setters.
// The options are copied; anything they borrow must survive until safe return.
run_viewer_with :: proc(control: ^Viewer_Source, initial: Viewer_Update, config: win.Config, o: Viewer_Options) -> Viewer_Result {
	return viewer_run(control, initial, config, o, false)
}

@(private)
viewer_bad_config :: proc() -> Viewer_Result {
	return {safe = true, window = {failure = .Bad_Config}}
}

@(private)
viewer_size_valid :: proc(size: f64) -> bool {
	return size >= 0 && !math.is_inf(size)
}

@(private)
viewer_options_valid :: proc(o: Viewer_Options) -> bool {
	if ink, set := o.ink.?; set && !ink_valid(ink) {return false}
	if place, set := o.place.?; set && !place_valid(place) {return false}
	label := o.action.label
	if (label == "") != (o.action.receive == nil) {return false}
	if len(label) > 80 || (label != "" && text.validate_line_text(label) != .None) {return false}
	for size in ([5]f64{o.strip.height, o.pane.width, o.pane.min, o.pane.max, o.pane.content_min}) {
		if !viewer_size_valid(size) {return false}
	}
	if o.strip.height > 0 && o.strip.draw == nil {return false}
	if o.pane.shown && o.pane.draw == nil {return false}
	if o.strip.takes_view && o.strip.focus == nil {return false}
	if o.pane.takes_view && o.pane.focus == nil {return false}
	minimum := o.pane.min if o.pane.min != 0 else 220
	maximum := o.pane.max if o.pane.max != 0 else 520
	return minimum <= maximum
}
