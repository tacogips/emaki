#+build darwin
package document_host_native

// Djot documents in the document view. markup_view owns the projected text, its rich
// store, baseline shifts and table cells. The Host copies text and store when it binds.
// The Surface borrows the view for shifts and cells, so it is released first.

import "base:runtime"
import host ".."
import dec "../../decor"
import mv "../../markup_view"
import rl "../../rich_layout"
import t_ "../../typography"

// A Djot document to project. Borrowed for the call that receives it.
Djot_Source :: struct {
	text:  string,
	style: mv.Style,
}

// Projects and binds one Djot source. view must be zero, stay at a stable address and
// outlive every Surface that borrows it. On failure it is zero again and the Host keeps
// its previous source.
bind_djot :: proc(h: ^host.Host, view: ^mv.View, src: Djot_Source, allocator: runtime.Allocator) -> host.Error {
	if view == nil || (src.style.size != 0 && src.style.size != FONT_SIZE) {return .Invalid_Data}
	switch mv.init(view, src.text, src.style, allocator) {
	case .None:
	case .Out_Of_Memory: return .Out_Of_Memory
	case .Limit: return .Overflow
	case .Invalid, .In_Use: return .Invalid_Data
	}
	if e := host.bind(h, mv.source(view)).err; e != .None {
		mv.destroy(view)
		return e
	}
	return .None
}

// Lends the shifts and tables of the bound projection to the Surface. Refused unless the
// Host shows exactly this text. A later source replacement retires the loan.
surface_set_markup :: proc(s: ^Surface, view: ^mv.View) -> Error {
	if s == nil || !s.ready {return .Layout}
	s.warm_valid, s.has_stamp, s.prepared = false, false, false
	s.markup = nil
	// Cached plans may carry pads or shifts of an earlier view.
	for &key in s.layout.cache_keys {key.valid = false}
	if view == nil {return .None}
	body, ok := host.text(s.host)
	snap, live := host.snapshot(s.host)
	if !ok || !live || !view.ready || body != mv.text(view) {return .Bad_Input}
	s.markup, s.markup_epoch = view, snap.source_epoch
	return .None
}

@(private)
surface_markup :: proc(s: ^Surface) -> ^mv.View {
	if s.markup == nil {return nil}
	snap, ok := host.snapshot(s.host)
	if !ok || snap.source_epoch != s.markup_epoch {return nil}
	return s.markup
}

@(private)
line_options :: proc(s: ^Surface, palette: ^dec.Palette, font: t_.Font_Slot, marks: []dec.Mark) -> rl.Options {
	return {
		palette = palette,
		inputs = {viewport = {0, 0, s.width, 1 << 20}, wrap_width = s.width, wrap = true},
		font = {size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = font},
		foreground = surface_ink(s).text,
		marks = marks,
	}
}

// Shifts of one line in line-local bytes, in the temporary allocator.
@(private)
line_shifts :: proc(m: ^mv.View, from, to: uint) -> []rl.Baseline_Shift {
	src := mv.shifts_in(m, from, to)
	if len(src) == 0 {return nil}
	out := make([]rl.Baseline_Shift, len(src), context.temp_allocator)
	for x, i in src {out[i] = {bytes = {x.from - from, x.to - from}, strut = x.strut, rise = x.rise}}
	return out
}

@(private)
position_x :: proc(row: rl.Row, offset: uint) -> (f32, bool) {
	for p in row.positions {
		if p.offset == offset && !p.secondary {return p.x, true}
	}
	return 0, false
}

// Measures the natural cells of an unpadded plan into its key.
@(private)
measure_cells :: proc(k: ^Shape_Key, view: rl.View, cells: []mv.Cell, base: uint) -> bool {
	clear(&k.widths)
	k.gap, k.indent, k.plain = 0, 0, len(view.rows) == 1
	if !k.plain {return true}
	row := view.rows[0]
	for piece in row.pieces {
		if piece.rtl {k.plain = false}
	}
	for cell, i in cells {
		lo, lok := position_x(row, cell.from - base)
		hi, hok := position_x(row, cell.to - base)
		if !lok || !hok {
			k.plain = false
			return true
		}
		if _, err := append(&k.widths, max(hi - lo, 0)); err != nil {return false}
		if i == 0 {k.indent = max(lo, 0)}
		if i > 0 {
			end, eok := position_x(row, cells[i - 1].to - base)
			if eok {k.gap = max(k.gap, lo - end)}
		}
	}
	return true
}

// Second pass over table rows: pads every column to its widest cell. Row counts never
// change, so rows and heights derived later see one consistent plan per line.
@(private)
align_tables :: proc(s: ^Surface, m: ^mv.View, views: []rl.View, froms: []uint, rebuilt: ^u64) -> bool {
	if m == nil {return true}
	scratch := context.temp_allocator
	palette := dec.Palette{selection = rl.DEFAULT_SELECTION}
	font, status := t_.named_font("Helvetica")
	if status != .Ok {return false}
	for table, ti in m.tables {
		rows := m.rows[table.rows[0]:table.rows[1]]
		widths := make([dynamic]f32, scratch)
		gap, indent: f32
		plain := true
		for row in rows {
			key := &s.layout.cache_keys[row.line]
			cells := m.cells[row.cells[0]:row.cells[1]]
			if len(cells) == 0 {continue}
			// The widths belong to the unpadded plan. A padded plan keeps the ones it came from.
			if len(key.widths) != len(cells) && !measure_cells(key, views[row.line], cells, row.from) {return false}
			plain &&= key.plain
			gap = max(gap, key.gap)
			indent = max(indent, key.indent)
			append(&widths, ..key.widths[:])
		}
		fits := make([]mv.Row_Fit, len(rows), scratch)
		columns := make([]i64, table.columns, scratch)
		pads := make([dynamic]mv.Pad, scratch)
		aligned := plain && mv.fit_table(m, ti, widths[:], gap, f32(s.width) - indent, columns, fits, &pads)
		for row, i in rows {
			li := int(row.line)
			key := &s.layout.cache_keys[li]
			lead: f32
			local := make([dynamic]rl.Row_Pad, scratch)
			if aligned {
				lead = fits[i].lead
				for p in pads[fits[i].pads[0]:fits[i].pads[1]] {append(&local, rl.Row_Pad{p.at - row.from, p.width})}
			}
			same := lead == key.lead && len(local) == len(key.pads)
			if same {
				for p, j in local {same &&= p == key.pads[j]}
			}
			if same {continue}
			options := line_options(s, &palette, font, key.marks[:])
			options.foreground = key.foreground
			content := rl.Content{text = string(key.display[:]), spans = key.spans[:], blocks = key.blocks[:], shifts = key.shifts[:], pads = local[:], lead = lead}
			// Until the new pads are stored the key does not describe the plan.
			key.valid = false
			if rl.build(&s.layout.plans[li], &s.layout.work, content, options) != .None {return false}
			clear(&key.pads)
			if _, err := append(&key.pads, ..local[:]); err != nil {return false}
			key.lead, key.valid = lead, true
			rebuilt^ += 1
			views[li] = rl.view(&s.layout.plans[li])
			if len(views[li].rows) != 1 {return false}
			if s.layout.sel_bgs[li] != nil {
				delete(s.layout.sel_bgs[li])
				s.layout.sel_bgs[li] = nil
			}
		}
	}
	return true
}
