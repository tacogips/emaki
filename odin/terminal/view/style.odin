package terminal_view

import term ".."

// Dark Menlo presentation from term_view.rs: bg (0.04,0.05,0.075), fg #d8dee9, muted
// #7a7f87, shell row (0.09,0.12,0.17), accent #88c0d0, Hop badge #ebcb8b on #141820.
Rgba :: [4]f32

BG :: Rgba{0.04, 0.05, 0.075, 1}
FG :: Rgba{216.0 / 255, 222.0 / 255, 233.0 / 255, 1}
MUTED :: Rgba{122.0 / 255, 127.0 / 255, 135.0 / 255, 1}
PROMPT_FG :: Rgba{160.0 / 255, 192.0 / 255, 208.0 / 255, 1}
SHELL_BG :: Rgba{0.09, 0.12, 0.17, 1}
HEADER_BG :: Rgba{0.07, 0.09, 0.13, 1}
ACCENT :: Rgba{136.0 / 255, 192.0 / 255, 208.0 / 255, 1}
HOP_BG :: Rgba{235.0 / 255, 203.0 / 255, 139.0 / 255, 1}
HOP_FG :: Rgba{20.0 / 255, 24.0 / 255, 32.0 / 255, 1}
CURRENT_ROW :: Rgba{0.11, 0.14, 0.20, 0.7}
SELECTION :: Rgba{94.0 / 255, 129.0 / 255, 172.0 / 255, 0.55}
CARET :: Rgba{136.0 / 255, 192.0 / 255, 208.0 / 255, 0.9}
BLOCK_CARET :: Rgba{86.0 / 255, 68.0 / 255, 107.0 / 255, 1}
PREEDIT_UL :: Rgba{235.0 / 255, 203.0 / 255, 139.0 / 255, 1}

rgb8 :: proc(c: [3]u8, a: f32 = 1) -> Rgba {
	return Rgba{f32(c.r) / 255, f32(c.g) / 255, f32(c.b) / 255, a}
}

mix :: proc(a, b: Rgba, t: f32) -> Rgba {
	return Rgba{a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t}
}

// The effective drawing of one pen. Inverse swaps the resolved colors, dim blends the
// ink halfway to the background, conceal and the off phase of blink hide the ink.
Pen_Style :: struct {
	ink:       Rgba,
	bg:        Rgba,
	has_bg:    bool,
	hidden:    bool, // ink alpha is zero (conceal, blink off)
	bold:      bool,
	italic:    bool, // drawn as Gekko Oblique (right shear 0.20 about the baseline)
	underline: bool,
	strike:    bool,
	blink:     bool,
}

pen_style :: proc(pen: term.Pen, blink_on: bool) -> (s: Pen_Style) {
	fg := rgb8(term.color_resolve(pen.fg, {216, 222, 233}))
	bg := rgb8(term.color_resolve(pen.bg, {10, 13, 19}))
	has_bg := pen.bg.kind != .Default
	if .Inverse in pen.attrs {
		fg, bg = bg, fg
		has_bg = true
	}
	if .Dim in pen.attrs {
		fg = mix(fg, bg if has_bg else BG, 0.5)
	}
	fg.a = 1
	s.ink = fg
	s.bg = bg
	s.has_bg = has_bg
	s.blink = .Blink in pen.attrs
	s.hidden = .Conceal in pen.attrs || (s.blink && !blink_on)
	s.bold = .Bold in pen.attrs
	s.italic = .Italic in pen.attrs
	s.underline = .Underline in pen.attrs
	s.strike = .Strike in pen.attrs
	return
}

// One styled piece of a row in display bytes: nonempty, ordered, disjoint.
Piece :: struct {
	from, to: int,
	style:    Pen_Style,
	pen:      term.Pen,
}

// first_span returns the index of the first span whose end is after `from`
// (binary search over ordered, disjoint spans).
first_span :: proc(spans: []term.Span, from: uint) -> int {
	lo, hi := 0, len(spans)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if spans[mid].to <= from {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// project_pieces clips the absolute spans to the row [row_from, row_from+len) and
// translates them through the layout to display byte ranges. The result is appended to
// `out` (cleared first). Spans fully past the row end the scan.
project_pieces :: proc(
	out: ^[dynamic]Piece,
	spans: []term.Span,
	row_from: uint,
	row_len: int,
	l: ^Row_Layout,
	blink_on: bool,
) -> bool {
	clear(out)
	row_to := row_from + uint(row_len)
	for i := first_span(spans, row_from); i < len(spans); i += 1 {
		sp := spans[i]
		if sp.from >= row_to {
			break
		}
		lo := max(sp.from, row_from) - row_from
		hi := min(sp.to, row_to) - row_from
		if lo >= hi {
			continue
		}
		d0 := src_to_disp(l, int(lo))
		d1 := src_to_disp(l, int(hi))
		if d1 <= d0 {
			continue
		}
		if _, err := append(out, Piece{d0, d1, pen_style(sp.pen, blink_on), sp.pen}); err != nil {
			return false
		}
	}
	return true
}

// FNV-1a over a row's pieces: the cache key part that makes a row's ink stale.
pieces_digest :: proc(p: []Piece, blink_on: bool) -> u64 {
	h := u64(14695981039346656037)
	mixin :: proc(h: u64, v: u64) -> u64 {
		return (h ~ v) * 1099511628211
	}
	for x in p {
		h = mixin(h, u64(x.from))
		h = mixin(h, u64(x.to))
		h = mixin(h, u64(x.pen.fg.kind))
		h = mixin(h, u64(x.pen.fg.index) | u64(x.pen.fg.r) << 8 | u64(x.pen.fg.g) << 16 | u64(x.pen.fg.b) << 24)
		h = mixin(h, u64(x.pen.bg.kind))
		h = mixin(h, u64(x.pen.bg.index) | u64(x.pen.bg.r) << 8 | u64(x.pen.bg.g) << 16 | u64(x.pen.bg.b) << 24)
		h = mixin(h, u64(transmute(u8)x.pen.attrs))
		if x.style.blink {
			h = mixin(h, u64(blink_on))
		}
	}
	return h
}
