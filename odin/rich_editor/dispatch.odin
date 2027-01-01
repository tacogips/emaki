#+build darwin
package rich_editor

// Synchronous event dispatch: keys, clipboard, pointer, wheel and the native text client
// transactions. The same procedure serves the headless tests and the window adapter.

import "core:strings"
import "core:unicode/utf8"
import "../readline"
import document "../document"
import rl "../rich_layout"
import rc "../rich_commands"
import ui "../../vendor/gekko/ui"

@(private)
Observed :: struct {
	sel:     document.Selection,
	mark:    rc.Optional_Range,
	rev:     u64,
	prev:    u64,
	active:  bool,
	serial:  u64,
	scroll:  f32,
	len:     int,
}

@(private)
observe :: proc(p: ^Panel) -> Observed {
	o := owner(p)
	return Observed {
		sel = rc.selection(o),
		mark = rc.marked_text_range(o),
		rev = rc.revision(&p.cmds),
		prev = rc.revision(&p.preview) if p.comp.active else 0,
		active = p.comp.active,
		serial = p.serial,
		scroll = p.scroll_y,
		len = len(rc.text(o)),
	}
}

// Equal stamps mean equal committed content and marked text since the last look.
Content_Stamp :: struct {
	revision, preview, serial, document, edits: u64,
	active: bool,
}

content_stamp :: proc(p: ^Panel) -> Content_Stamp {
	s := Content_Stamp{
		revision = rc.revision(&p.cmds),
		preview = rc.revision(&p.preview) if p.comp.active else 0,
		serial = p.serial,
		active = p.comp.active,
	}
	if p.blocks != nil {
		s.document, s.edits = p.blocks.document, p.blocks.edits
	}
	return s
}

// input_open: text input is accepted by a focused panel or inside the scoped grant of an
// unattended driver callback. The grant is never focus and is cleared on every exit.
@(private)
input_open :: proc(p: ^Panel) -> bool {
	return p.focused || p.grant
}

// dispatch applies one event. Unfocused text, key and late native deliveries have no effect.
dispatch :: proc(p: ^Panel, event: Event, clipboard: Clipboard = {}) -> Result {
	if p == nil || !p.ready {
		return Result{err = .Closed}
	}
	if p.busy != 0 {
		return Result{err = .Busy}
	}
	if p.input_dead {
		return Result{err = .Native}
	}
	if !generation_ok(p) {
		return Result{err = .Overflow}
	}
	p.busy += 1
	defer p.busy -= 1

	media_changed, wheel_current := false, false
	before, publication := observe(p), p.plan.revision
	r: Result
	switch event.kind {
	case .Key:
		key_event(p, event, clipboard, &r)
	case .Insert:
		if input_open(p) {
			r.handled = true
			if !resolve_composition(p, &r) {break}
			insert_text(p, event.text, &r)
		}
	case .Middle_Down, .Middle_Drag, .Middle_Up, .Middle_Cancel:
		middle_event(p, event, &r, &media_changed)
	case .Pinch:
		pinch_event(p, event, &r, &media_changed)
	case .Down:
		pointer_down(p, event, &r, &media_changed)
	case .Drag:
		if gesture_live(p) && !p.blocks.gesture.stamp.free {
			r.handled = true
			held := p.blocks.gesture.stamp // the callee may clear the held storage
			media_changed, r.err = blocks_drag(p, held, event.x, event.y)
		} else {
			pointer_drag(p, event, &r)
		}
	case .Up:
		r.handled = true
		p.dragging = false
		if gesture_live(p) && !p.blocks.gesture.stamp.free {
			// Events carry no capture identity: native order is assumed.
			published: bool
			held := p.blocks.gesture.stamp // the release clears the held storage
			published, media_changed, r.err = blocks_release(p, held, event.x, event.y)
			r.changed |= published
		}
	case .Scroll:
		if handled, changed, err := blocks_wheel(p, event); handled {
			r.handled = true
			r.err = err
			media_changed = changed
		} else {
			wheel_current = is_current(p)
			scroll_event(p, event, &r)
		}
	case .Select:
		if input_open(p) {
			r.handled = true
			if !event.target.present {
				r.err = .Invalid
			} else {
				o := owner(p)
				b := rc.document_utf16_range_to_bytes(o, event.target.value)
				rc.set_selection(o, document.Selection{b.from, b.to})
				p.has_pref = false
				p.reveal = true
			}
		}
	case .Mark:
		if input_open(p) {
			r.handled = true
			r.err = ime_mark(p, event, &r)
		}
	case .Commit:
		if input_open(p) {
			r.handled = true
			r.err = ime_commit(p, event, &r)
		}
	case .Unmark:
		if input_open(p) {
			r.handled = true
			r.err = accept_composition(p, &r, true)
		}
	case .Cancel:
		if blocks_cancel(p) {
			r.handled = true
			media_changed = true
		}
		if input_open(p) {
			r.handled = true
			ime_cancel(p, &r)
		}
	case .Toggle_Style:
		if input_open(p) {
			format_selection(p, event.style, &r)
		}
	case .Align:
		if input_open(p) {
			r.handled = true
			if !resolve_composition(p, &r) {break}
			applied, err := rc.set_block_align(&p.cmds, event.align)
			r.changed |= applied
			r.err = merge(r.err, command_error(err))
		}
	case .Insert_Element:
		if input_open(p) {
			r.handled = true
			if !resolve_composition(p, &r) {break}
			applied, err := rc.insert_element(&p.cmds, event.media)
			r.changed |= applied
			p.reveal = p.reveal || applied
			p.has_pref = false
			r.err = merge(r.err, command_error(err))
		}
	case .Invalidate:
		r.handled = true
		r.redraw = true
		r.input_changed = true
	}

	after := observe(p)
	if after.sel != before.sel {
		r.selection_changed = true
	}
	if after.mark != before.mark || after.active != before.active || after.serial != before.serial {
		r.input_changed = true
	}
	content_changed := after.rev != before.rev || after.prev != before.prev || after.len != before.len ||
		after.active != before.active || after.serial != before.serial
	r.changed |= content_changed
	if r.changed || after.len != before.len {
		r.input_changed = true
	}
	if r.selection_changed {
		r.input_changed = true
	}
	if wheel_current && r.redraw && r.err == .None && rl.adopt_scroll(&p.plan, live_inputs(p)) {
		p.built_vp.scroll = after.scroll
		p.retained_vp.scroll = after.scroll
		p.retained_observed.scroll = after.scroll
		r.redraw = false
	} else if after.scroll != before.scroll {
		r.redraw = true
	}
	// A rejected or failed request that changed nothing visible keeps the layout current.
	if r.changed || r.selection_changed || r.input_changed || r.redraw {
		pure_kind := event.kind == .Key || event.kind == .Select || event.kind == .Down || event.kind == .Drag || event.kind == .Scroll
		pure := pure_kind && !r.changed && after.mark == before.mark && after.rev == before.rev && after.prev == before.prev && after.active == before.active && after.serial == before.serial && after.len == before.len && (after.sel != before.sel || after.scroll != before.scroll)
		// A successful text or composition change can compare against the
		// old publication. A pointer event can already have published the
		// accepted composition before using its geometry for the hit.
		edit := content_changed && p.plan.revision == publication
		bump(p, preserve = r.err == .None && (pure || edit))
		r.redraw = true
	} else {
		if r.err != .None {p.retained = false}
		if media_changed {
			visual_damage(p)
			r.redraw = true
		}
	}
	return r
}

@(private)
merge :: proc(a, b: Error) -> Error {
	return a if a != .None else b
}

// Keyboard and toolbar formatting share composition acceptance and rich history.
@(private)
format_selection :: proc(p: ^Panel, style: rc.Inline_Style, r: ^Result) {
	r.handled = true
	if p.source_mode {return}
	if !resolve_composition(p, r) {return}
	applied, err := rc.toggle_style(&p.cmds, style)
	r.changed |= applied
	r.err = merge(r.err, command_error(err))
}

// Resolve composition before unrelated edits or pointer selection.
@(private)
resolve_composition :: proc(p: ^Panel, r: ^Result) -> (ok: bool) {
	if p.comp.active {
		err := accept_composition(p, r, true)
		r.err = merge(r.err, err)
		return err == .None // a failed acceptance aborts the dependent action
	}
	return true
}

@(private)
insert_text :: proc(p: ^Panel, value: string, r: ^Result) {
	applied, err := rc.insert(&p.cmds, value)
	r.changed |= applied
	r.err = merge(r.err, command_error(err))
	p.has_pref = false
	p.reveal = true
}

@(private)
move_head :: proc(p: ^Panel, pos: uint, extend: bool) {
	o := &p.cmds
	sel := rc.selection(o)
	anchor := sel.anchor if extend else pos
	rc.set_selection(o, document.Selection{anchor, pos})
	p.has_pref = false
	p.reveal = true
}

@(private)
move_vertical :: proc(p: ^Panel, down, extend: bool) {
	doc := &p.cmds.doc
	sel := rc.selection(&p.cmds)
	line, col := document.document_offset_to_line_col(doc, sel.head)
	pref := p.pref_col if p.has_pref else col
	next: uint
	if down {
		if line + 1 >= document.document_line_count(doc) {
			next = document.document_len(doc)
		} else {
			next = document.document_line_col_to_offset(doc, line + 1, pref)
		}
	} else if line == 0 {
		next = 0
	} else {
		next = document.document_line_col_to_offset(doc, line - 1, pref)
	}
	move_head(p, next, extend)
	p.pref_col = pref
	p.has_pref = true
}

@(private)
edit_range :: proc(p: ^Panel, from, to: uint, event: document.User_Event, r: ^Result) {
	if from > to {
		return
	}
	applied, err := rc.edit(&p.cmds, document.Edit{from, to, ""}, document.selection_cursor(from), event)
	r.changed |= applied
	r.err = merge(r.err, command_error(err))
	p.has_pref = false
	p.reveal = true
}

@(private)
delete_directional :: proc(p: ^Panel, backward: bool, r: ^Result) {
	doc := &p.cmds.doc
	sel := rc.selection(&p.cmds)
	from, to := document.selection_from(sel), document.selection_to(sel)
	if from == to {
		if backward {
			from = document.document_prev_char_boundary(doc, from)
		} else {
			to = document.document_next_char_boundary(doc, to)
		}
	}
	edit_range(p, from, to, .Delete_Backward if backward else .Delete_Forward, r)
}

@(private)
key_event :: proc(p: ^Panel, ev: Event, clip: Clipboard, r: ^Result) {
	if !p.focused {
		return
	}
	key := strings.to_lower(ev.key, context.temp_allocator)
	cmd := .Command in ev.mods
	ctrl := .Control in ev.mods
	alt := .Option in ev.mods
	shift := .Shift in ev.mods

	if p.comp.active && key == "escape" && !cmd && !ctrl && !alt {
		r.handled = true
		ime_cancel(p, r)
		return
	}
	if (p.source_mode || p.save_shortcut) && cmd && (key == "s" || key == "enter") {
		if ctrl || alt || shift {return}
		r.handled = true
		if p.comp.active {
			end := p.comp.ins.to
			if !resolve_composition(p, r) {return}
			rc.set_selection(&p.cmds, document.selection_cursor(end))
		}
		r.submitted = true
		return
	}
	if cmd && key == "enter" {
		r.handled = true
		r.submitted = true
		return
	}
	if cmd {
		switch key {
		case "a":
			r.handled = true
			if p.comp.active {return}
			rc.set_selection(&p.cmds, document.Selection{0, document.document_len(&p.cmds.doc)})
			p.has_pref = false
		case "z":
			r.handled = true
			if !shift && p.comp.active {
				at := p.comp.orig.from
				cancel_preview(p, r)
				rc.set_selection(&p.cmds, document.selection_cursor(at))
				return
			}
			if !resolve_composition(p, r) {return}
			applied: bool
			err: rc.Error
			if shift {
				applied, err = rc.redo(&p.cmds)
			} else {
				applied, err = rc.undo(&p.cmds)
			}
			r.changed |= applied
			r.err = merge(r.err, command_error(err))
			p.has_pref = false
			p.reveal = true
		case "c":
			r.handled = true
			if !resolve_composition(p, r) {return}
			copy_selection(p, clip, false, r)
		case "b", "i", "u":
			if shift || ctrl || alt {return}
			style: rc.Inline_Style = .Bold
			if key == "i" {style = .Italic}
			if key == "u" {style = .Underline}
			format_selection(p, style, r)
		case "x":
			if ctrl || alt {return}
			if shift {
				format_selection(p, .Strike, r)
				return
			}
			r.handled = true
			if !resolve_composition(p, r) {return}
			copy_selection(p, clip, true, r)
		case "v":
			r.handled = true
			if !resolve_composition(p, r) {return}
			paste(p, clip, r)
		}
		return // Shift-Command-F and other Command shortcuts pass through unhandled
	}
	if ctrl && !alt && len(key) == 1 {
		name := readline.command(rune(key[0]))
		if name != "" {
			r.handled = true
			if !resolve_composition(p, r) {return}
			switch name {
			case "kill-end", "kill-start", "delete-word":
				from, to, event := readline.deletion(&p.cmds.doc, rc.selection(&p.cmds), name)
				if from != to {edit_range(p, from, to, event, r)}
			case:
				named_key(p, name, shift, r)
			}
			return
		}
	}
	switch key {
	case "backspace", "delete", "left", "right", "up", "down", "home", "end":
		r.handled = true
		if !resolve_composition(p, r) {return}
		named_key(p, key, shift, r)
	case "escape":
		r.handled = true
	case "enter":
		r.handled = true
		if !resolve_composition(p, r) {return}
		insert_text(p, "\n", r)
	case "tab":
		r.handled = true
		if !resolve_composition(p, r) {return}
		insert_text(p, "\t", r)
	case:
		if !ctrl && !alt && utf8.rune_count_in_string(ev.key) == 1 {
			r.handled = true
			if !resolve_composition(p, r) {return}
			insert_text(p, ev.key, r)
		}
	}
}

@(private)
named_key :: proc(p: ^Panel, name: string, extend: bool, r: ^Result) {
	doc := &p.cmds.doc
	sel := rc.selection(&p.cmds)
	switch name {
	case "backspace":
		delete_directional(p, true, r)
	case "delete":
		delete_directional(p, false, r)
	case "left":
		if !extend && !document.selection_is_empty(sel) {
			move_head(p, document.selection_from(sel), false)
		} else {
			move_head(p, document.document_prev_char_boundary(doc, sel.head), extend)
		}
	case "right":
		if !extend && !document.selection_is_empty(sel) {
			move_head(p, document.selection_to(sel), false)
		} else {
			move_head(p, document.document_next_char_boundary(doc, sel.head), extend)
		}
	case "up":
		move_vertical(p, false, extend)
	case "down":
		move_vertical(p, true, extend)
	case "home":
		line := document.document_line_at_offset(doc, sel.head)
		move_head(p, document.document_line_range(doc, line).from, extend)
	case "end":
		line := document.document_line_at_offset(doc, sel.head)
		move_head(p, document.document_line_range(doc, line).to, extend)
	}
}

@(private)
copy_selection :: proc(p: ^Panel, clip: Clipboard, cut: bool, r: ^Result) {
	selected := rc.selected_text(&p.cmds)
	if len(selected) == 0 {
		return
	}
	if clip.write == nil || !clip.write(clip.user, selected) {
		r.err = .Clipboard
		return
	}
	if cut {
		insert_text(p, "", r) // deletes only after the successful write
	}
}

@(private)
paste :: proc(p: ^Panel, clip: Clipboard, r: ^Result) {
	if clip.read == nil {
		r.err = .Clipboard
		return
	}
	value, present, ok := clip.read(clip.user)
	if !ok {
		r.err = .Clipboard
		return
	}
	if !present {
		return
	}
	if !utf8.valid_string(value) {
		r.err = .Clipboard
		return
	}
	// The provider's string is only valid for this call: copy it before any edit. A failed
	// copy must not turn into an empty paste that deletes the selection.
	owned, aerr := strings.clone(value, p.allocator)
	if aerr != nil {
		r.err = .Allocation
		return
	}
	defer delete(owned, p.allocator)
	insert_text(p, owned, r)
}

// ---------------------------------------------------------------------------
// Pointer and wheel

// ensure_layout is layout() for callers that already hold the busy guard.
@(private)
ensure_layout :: proc(p: ^Panel) -> Error {
	if !p.vp_valid {
		return .Invalid
	}
	if is_current(p) {
		return .None
	}
	return build_locked(p)
}

// hit_byte resolves a window point to a document byte: visible media first, then the plan.
@(private)
hit_byte :: proc(p: ^Panel, x, y: f64) -> (uint, bool) {
	if !inside_text_clip(p, x, y) {
		return 0, false
	}
	pt := rl.Point{f32(x), f32(y)}
	if b, ok := media_hit(p, pt); ok {
		return b, true
	}
	origin := window_origin(p)
	hit, ok := rl.hit_test(&p.plan, live_inputs(p), rl.Point{pt.x - origin.x, pt.y - origin.y})
	if !ok {
		return 0, false
	}
	return hit.position.offset, true
}

@(private)
pointer_down :: proc(p: ^Panel, ev: Event, r: ^Result, media_changed: ^bool) {
	// A replacement press revokes the held canvas gesture wherever it lands.
	if blocks_cancel(p) {media_changed^ = true}
	if !p.vp_valid || !inside_text_clip(p, ev.x, ev.y) {
		return
	}
	r.handled = true
	if !p.focused {
		r.request_focus = true // never steal focus on hover or scroll; only a primary down asks
		return
	}
	plain := !p.comp.active && ev.mods & {.Shift,.Control,.Option,.Command} == {}
	offer_media := plain && p.media_attached && p.media_observer.press != nil
	if !resolve_composition(p, r) {return}
	if err := ensure_layout(p); err != .None {
		r.err = merge(r.err, err)
		return
	}
	if offer_media {
		o := p.media_observer
		if handled, changed := o.press(o.user, rl.view(&p.plan), rc.elements(owner(p)), p.vp, p.built_gen, ev.x, ev.y); handled {
			p.dragging = false
			media_changed^ = changed
			return
		}
	}
	if plain && p.blocks != nil {
		if handled, changed, err := blocks_press(p, ev.x, ev.y); handled {
			p.dragging = false
			r.err = merge(r.err, err)
			media_changed^ |= changed
			return
		}
	}
	pos, hit := hit_byte(p, ev.x, ev.y)
	if !hit {
		return // capture only on a hit
	}
	anchor := rc.selection(&p.cmds).anchor if .Shift in ev.mods else pos
	rc.set_selection(&p.cmds, document.Selection{anchor, pos})
	p.dragging = true
	p.has_pref = false
}

@(private)
pointer_drag :: proc(p: ^Panel, ev: Event, r: ^Result) {
	if !p.dragging || !p.focused {
		return
	}
	r.handled = true
	if err := ensure_layout(p); err != .None {
		r.err = merge(r.err, err)
		return
	}
	pos, hit := hit_byte(p, ev.x, ev.y)
	if !hit {
		return
	}
	anchor := rc.selection(&p.cmds).anchor // retained
	rc.set_selection(&p.cmds, document.Selection{anchor, pos})
	p.has_pref = false
}

@(private)
scroll_event :: proc(p: ^Panel, ev: Event, r: ^Result) {
	if !p.vp_valid || !ui.area_contains(p.vp.bounds, ev.x, ev.y) {
		return
	}
	r.handled = true
	p.reveal = false // an explicit wheel cancels a pending reveal
	if !finite64(ev.dy) {
		r.err = .Invalid
		return
	}
	if err := ensure_layout(p); err != .None {
		r.err = merge(r.err, err)
		return
	}
	delta := ev.dy if ev.precise else ev.dy * line_height(p)
	next := f64(p.scroll_y) - delta
	if !finite64(next) || next > f64(max(f32)) || next < f64(min(f32)) {
		r.err = .Overflow
		return
	}
	next = max(0, min(next, f64(max_scroll(p, rl.view(&p.plan)))))
	if f32(next) != p.scroll_y {
		p.scroll_y = f32(next)
		r.redraw = true
	}
}
