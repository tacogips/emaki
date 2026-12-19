#+build darwin
package emaki_workspace_host

import "core:strings"
import sw "../strip_window"
import doc_host "../document_host"
import doc_view "../document_view"
import hl "../highlight"
import dec "./decision"

DOC_BG :: [4]f32{0.96, 0.95, 0.92, 1}
DOC_TEXT :: [4]f32{0.12, 0.12, 0.14, 1}
DOC_HEADING :: [4]f32{0.55, 0.30, 0.08, 1}
DOC_SELECTION :: [4]f32{0.30, 0.50, 0.90, 0.35}
DOC_FONT :: 15.0
DOC_LINE_H :: 20.0
DOC_PAD :: 10.0

Wrap_Line :: struct {
	start: int, // byte offset in text
	end:   int, // exclusive, excluding LF
	line:  int, // logical line index
}

document_init :: proc(b: ^Pane_Box, spec: Pane_Spec) -> Error {
	b.doc_source_text = strings.clone(spec.doc_text, b.allocator)
	if len(spec.doc_text) > 0 && len(b.doc_source_text) == 0 {
		return .Allocation
	}
	cfg := doc_host.Config{allocator = b.allocator, vim_disabled = true}
	if doc_host.host_init(&b.doc_host, cfg) != .None {
		return .Component
	}
	b.doc_ready = true
	src := doc_view.Source(doc_view.Text_Source{text = b.doc_source_text, language = hl.Language_Id.Markdown})
	r := doc_host.bind(&b.doc_host, src)
	if r.err != .None {
		doc_host.host_destroy(&b.doc_host)
		b.doc_ready = false
		return .Component
	}
	return .None
}

document_layout :: proc(b: ^Pane_Box, pl: sw.Placement) {
	if !b.doc_ready || dec.rect_empty(b.body) {
		return
	}
	scale := f32(pl.scale[0])
	if !(scale > 0) {
		scale = 1
	}
	_ = doc_host.configure(&b.doc_host, doc_host.Metrics{width = f32(b.body.w), height = f32(b.body.h), scale = scale})
	_ = doc_host.set_viewport(&b.doc_host, f32(b.body.h))
}

doc_text_now :: proc(b: ^Pane_Box) -> string {
	if !b.doc_ready {
		return b.doc_source_text
	}
	t, ok := doc_host.text(&b.doc_host)
	return t if ok else b.doc_source_text
}

doc_selection_now :: proc(b: ^Pane_Box) -> (anchor, head: uint) {
	if !b.doc_ready {
		return 0, 0
	}
	s, ok := doc_host.selection_bytes(&b.doc_host)
	if !ok {
		return 0, 0
	}
	return s.anchor, s.head
}

// build_wrap_lines wraps logical lines to the body width. Caller owns the
// returned slice (allocator b).
build_wrap_lines :: proc(b: ^Pane_Box) -> []Wrap_Line {
	text := doc_text_now(b)
	avail := max(b.body.w - 2 * DOC_PAD, 20)
	lines := make([dynamic]Wrap_Line, 0, 32, b.allocator)
	logical := 0
	start := 0
	for i := 0; i <= len(text); i += 1 {
		if i == len(text) || text[i] == '\n' {
			// Wrap [start, i).
			seg := start
			for seg < i {
				// Greedy: largest prefix fitting avail, at least one rune-ish step.
				end := seg
				brk := seg
				for end < i {
					next := end + 1
					for next < i && text[next] & 0xC0 == 0x80 {
						next += 1
					}
					if measure_text(text[seg:next], DOC_FONT) > avail && end > seg {
						break
					}
					end = next
					if text[end - 1] == ' ' {
						brk = end
					} else {
						brk = end
					}
				}
				if end == seg {
					end = min(seg + 1, i)
				}
				append(&lines, Wrap_Line{seg, end, logical})
				seg = end
				// Skip one leading space at a wrap (still inside the line).
				if seg < i && text[seg] == ' ' && brk == seg {
					seg += 1
				}
			}
			if i == start {
				append(&lines, Wrap_Line{start, i, logical})
			}
			logical += 1
			start = i + 1
		}
	}
	if len(lines) == 0 {
		append(&lines, Wrap_Line{0, 0, 0})
	}
	return lines[:]
}

document_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if !b.doc_ready {
		return .Failed
	}
	saved := c.clip
	clip_r := dec.rect_intersect(b.body, dec.Rect{pl.clip.x, pl.clip.y, pl.clip.width, pl.clip.height})
	if dec.rect_empty(clip_r) {
		return .Ok
	}
	c.clip = sw.Rect{clip_r.x, clip_r.y, clip_r.w, clip_r.h}
	defer c.clip = saved
	_ = sw.canvas_fill(c, to_sw_rect(b.body), DOC_BG)
	lines := build_wrap_lines(b)
	defer delete(lines, b.allocator)
	scroll := 0.0
	if s, ok := doc_host.scroll_top(&b.doc_host); ok {
		scroll = f64(s)
	}
	anchor, head := doc_selection_now(b)
	sel_from, sel_to := min(anchor, head), max(anchor, head)
	text := doc_text_now(b)
	for wl, li in lines {
		top := b.body.y + f64(li) * DOC_LINE_H - scroll
		if top + DOC_LINE_H < b.body.y || top > b.body.y + b.body.h {
			continue
		}
		seg := text[wl.start:wl.end]
		is_heading := wl.line >= 0 && wl.start < len(text) && text[wl.start] == '#'
		// Heading only for the first wrap of a logical line starting with '#'.
		if is_heading {
			col := 0
			for col < len(seg) && seg[col] == '#' {
				col += 1
			}
			is_heading = col > 0 && col < len(seg) && seg[col] == ' '
		}
		if sel_from != sel_to {
			a := max(sel_from, uint(wl.start))
			e := min(sel_to, uint(wl.end))
			if a < e {
				x0 := measure_text(text[wl.start:int(a)], DOC_FONT)
				x1 := measure_text(text[wl.start:int(e)], DOC_FONT)
				_ = sw.canvas_fill(c, sw.Rect{b.body.x + DOC_PAD + x0, top, max(x1 - x0, 2), DOC_LINE_H}, DOC_SELECTION)
			}
		}
		if len(seg) > 0 {
			_, _ = sw.canvas_text(c, seg, b.body.x + DOC_PAD, top, DOC_LINE_H, DOC_FONT, DOC_HEADING if is_heading else DOC_TEXT)
		}
	}
	return .Ok if !c.failed else .Failed
}

doc_byte_at :: proc(b: ^Pane_Box, local: [2]f64, lines: []Wrap_Line) -> uint {
	text := doc_text_now(b)
	scroll := 0.0
	if s, ok := doc_host.scroll_top(&b.doc_host); ok {
		scroll = f64(s)
	}
	y := local[1] + scroll
	li := int(y / DOC_LINE_H)
	if li < 0 {
		li = 0
	}
	if li >= len(lines) {
		return uint(len(text))
	}
	wl := lines[li]
	seg := text[wl.start:wl.end]
	x := max(local[0] - DOC_PAD, 0)
	off := hit_byte(seg, DOC_FONT, x)
	return uint(wl.start + off)
}

units16_of :: proc(text: string, byte_off: uint) -> u64 {
	n := uint(0)
	i := 0
	for i < int(byte_off) && i < len(text) {
		c := text[i]
		sz := 1
		if c >= 0xF0 {
			sz = 4
		} else if c >= 0xE0 {
			sz = 3
		} else if c >= 0xC0 {
			sz = 2
		}
		if sz == 4 {
			n += 2
		} else {
			n += 1
		}
		i += sz
	}
	return u64(n)
}

byte_of_units16 :: proc(text: string, units: u64) -> uint {
	n := u64(0)
	i := 0
	for i < len(text) {
		c := text[i]
		sz := 1
		if c >= 0xF0 {
			sz = 4
		} else if c >= 0xE0 {
			sz = 3
		} else if c >= 0xC0 {
			sz = 2
		}
		uu := u64(2) if sz == 4 else u64(1)
		if n + uu > units {
			break
		}
		n += uu
		i += sz
	}
	return uint(i)
}

document_pointer :: proc(b: ^Pane_Box, phase: sw.Pointer_Phase, local: [2]f64, shift: bool) -> sw.Reply {
	if !b.doc_ready {
		return {}
	}
	switch phase {
	case .Down:
		_ = doc_host.dispatch(&b.doc_host, doc_host.Focus(true))
		lines := build_wrap_lines(b)
		defer delete(lines, b.allocator)
		off := doc_byte_at(b, local, lines)
		text := doc_text_now(b)
		u := units16_of(text, off)
		reversed := false
		if shift {
			b.doc_anchor = off
		} else {
			anchor, head := doc_selection_now(b)
			_ = anchor
			_ = head
			b.doc_anchor = off
			reversed = false
		}
		r := doc_host.set_selection16(&b.doc_host, doc_host.Range16{location = u, length = 0}, reversed)
		_ = r
		b.doc_drag = true
		return sw.Reply{handled = true, damage = true, capture = .Acquire}
	case .Move:
		if !b.doc_drag {
			return {}
		}
		lines := build_wrap_lines(b)
		defer delete(lines, b.allocator)
		off := doc_byte_at(b, local, lines)
		text := doc_text_now(b)
		lo_b := min(b.doc_anchor, off)
		hi_b := max(b.doc_anchor, off)
		lo := units16_of(text, uint(lo_b))
		hi := units16_of(text, uint(hi_b))
		_ = doc_host.set_selection16(&b.doc_host, doc_host.Range16{location = lo, length = hi - lo}, off < b.doc_anchor)
		return sw.Reply{handled = true, damage = true}
	case .Up:
		b.doc_drag = false
		return sw.Reply{handled = true, capture = .Release}
	}
	return {}
}

document_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	if !b.doc_ready {
		return {}
	}
	ki: doc_host.Key_Input
	ki.cmd = .Command in ev.mods
	ki.ctrl = .Control in ev.mods
	ki.alt = .Option in ev.mods
	ki.shift = .Shift in ev.mods
	switch ev.code {
	case 51, 117:
		ki.special = .None
		// Delete keys on a read-only document: dispatch edit kind Delete (refused read-only, still consumed).
		r := doc_host.dispatch(&b.doc_host, doc_host.Edit_Kind.Delete)
		return sw.Reply{handled = true, damage = r.selection_changed}
	case 123:
		ki.special = .Left
	case 124:
		ki.special = .Right
	case 126:
		ki.special = .Up
	case 125:
		ki.special = .Down
	case 115:
		ki.special = .Home
	case 119:
		ki.special = .End
	case 53:
		ki.special = .Escape
	default:
		if ki.cmd {
			// Cmd+A selects all through the host if it accepts the rune.
			ki.rune = rune_for_code(ev.code)
			if ki.rune == 0 {
				return {}
			}
		} else {
			return {}
		}
	}
	r := doc_host.dispatch(&b.doc_host, ki)
	return sw.Reply{handled = r.consumed || ki.special != .None, damage = r.selection_changed || r.redraw}
}

rune_for_code :: proc(code: u16) -> rune {
	// Minimal hardware-keycode table for the letters our panes dispatch.
	switch code {
	case 0:
		return 'a'
	case 1:
		return 's'
	case 2:
		return 'd'
	case 3:
		return 'f'
	case 4:
		return 'h'
	case 5:
		return 'g'
	case 6:
		return 'z'
	case 7:
		return 'x'
	case 8:
		return 'c'
	case 9:
		return 'v'
	case 11:
		return 'b'
	case 12:
		return 'q'
	case 13:
		return 'w'
	case 14:
		return 'e'
	case 15:
		return 'r'
	case 16:
		return 'y'
	case 17:
		return 't'
	case 31:
		return 'o'
	case 32:
		return 'u'
	case 34:
		return 'i'
	case 35:
		return 'p'
	case 37:
		return 'l'
	case 38:
		return 'j'
	case 40:
		return 'k'
	case 45:
		return 'n'
	case 46:
		return 'm'
	}
	return 0
}
