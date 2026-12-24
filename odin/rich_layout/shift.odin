package rich_layout

// Baseline shifts and one row pads. Both are applied after shaping, so shape and
// wrap caches never see them and empty inputs leave every plan unchanged.

// shifts_valid accepts ascending, disjoint, nonempty ranges on scalar boundaries.
@(private)
shifts_valid :: proc(text: string, shifts: []Baseline_Shift) -> bool {
	last: uint
	for s in shifts {
		if s.bytes.from < last || s.bytes.from >= s.bytes.to || s.bytes.to > uint(len(text)) ||
		   !is_scalar_boundary(text, s.bytes.from) || !is_scalar_boundary(text, s.bytes.to) ||
		   !finite32(s.strut) || !(s.strut >= 1 && s.strut <= 400) || !finite32(s.rise) || !(abs(s.rise) <= s.strut) {
			return false
		}
		last = s.bytes.to
	}
	return true
}

@(private)
pads_valid :: proc(text: string, pads: []Row_Pad, lead: f32) -> bool {
	if !finite32(lead) || lead < 0 {return false}
	for p, i in pads {
		if p.at >= uint(len(text)) || text[p.at] != ' ' || !finite32(p.width) || p.width < 0 ||
		   (i > 0 && pads[i - 1].at >= p.at) {
			return false
		}
	}
	return true
}

// First shift that ends after `offset`.
@(private)
shift_after :: proc(shifts: []Baseline_Shift, offset: uint) -> int {
	lo, hi := 0, len(shifts)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if shifts[mid].bytes.to <= offset {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
rise_at :: proc(shifts: []Baseline_Shift, offset: uint) -> f32 {
	i := shift_after(shifts, offset)
	if i < len(shifts) && shifts[i].bytes.from <= offset {return shifts[i].rise}
	return 0
}

// Largest strut of a shift that overlaps `bytes`, 0 when none does.
@(private)
max_strut :: proc(shifts: []Baseline_Shift, bytes: R) -> f32 {
	out: f32
	for i := shift_after(shifts, bytes.from); i < len(shifts) && shifts[i].bytes.from < bytes.to; i += 1 {
		out = max(out, shifts[i].strut)
	}
	return out
}

// Ratio that turns the measured ascent and descent of a row into those of its strut.
// It is 1 unless every glyph of the row is smaller than the text around it.
@(private)
strut_ratio :: proc(largest, strut: f32) -> f32 {
	return strut / largest if strut > largest && largest > 0 else 1
}

@(private)
max_fragment :: proc(fragments: []Size_Range, from, to: uint, base: f32) -> f32 {
	out: f32
	for f in fragments {
		if f.bytes.from < to && from < f.bytes.to {out = max(out, f.size)}
	}
	return out if out > 0 else base
}

// Source bytes covered by the display interval [from, to) of one segment.
@(private)
row_source :: proc(range: R, e: Expanded_Tabs, from, to: uint) -> R {
	lo := range.from + source(e, from)
	return R{lo, range.from + source_cover_end(e, to - 1) if to > from else lo}
}
