// Package rich_layout is the headless rich-text layout engine for the Metal
// client. It ports the display-free rules of crates/emaki-gpui/src/kit/
// {layout.rs, rich_editor/{layout_rules,caret_rules,font_rules,row_map,
// row_geometry,text_rows,sized_shape,stack_rules,rich_text_element}.rs} at
// commit 6937479572a8e8fa83aecd514469fa73a44d409d and adds a native CoreText
// shaping stage (Gekko text for the caret lattice, CTTypesetter lines for
// rows). It opens no window, paints nothing, mutates no controller or
// heightmap and keeps no semantic cache. See design.md and implementation.md.
//
// Ownership. Allocating pure functions take a caller scratch allocator A and
// return exact independent arrays. Plan and Workspace are zero-initializable,
// move-only owners. A Plan owns every byte its View borrows; nothing in a Plan
// refers to caller text after build returns. Read-only borrows expire on the
// next successful build into the same Plan or on plan_destroy.
package rich_layout

import "base:runtime"
import d "../document"
import dec "../decor"
import h "../highlight"
import r "../rich"

#assert(size_of(uint) == 8, "rich_layout assumes 64-bit uint (Rust usize)")

A :: runtime.Allocator

R :: d.Range
Opt_Range :: r.Opt(R)
Color :: r.Rgba

Error :: enum u8 {
	None,
	Invalid_Utf8,
	Invalid_Data,
	Overflow,
	Out_Of_Memory,
	Native,
	Whole_Build, // the edited stage declined reuse; normal command build is required
}

IRect :: struct {
	x, y, w, h: i32,
}

Rect :: struct {
	x, y, w, h: f32,
}

Point :: struct {
	x, y: f32,
}

Anchor :: struct {
	id:  u64,
	pos: uint,
}

Segment_Kind :: enum u8 {
	Text,
	Block,
}

Segment :: struct {
	kind:  Segment_Kind,
	bytes: R,
	id:    u64,
}

Edge :: enum u8 {
	Start,
	End,
}

Owner_Kind :: enum u8 {
	Text,
	Marker_Start,
	Marker_End,
}

Owner :: struct {
	kind:  Owner_Kind,
	index: uint,
}

Boundary :: struct {
	source, display: uint,
}

Expanded_Tabs :: struct {
	text:       string,
	boundaries: []Boundary,
}

Size_Range :: struct {
	bytes: R,
	size:  f32,
}

Decoration :: struct {
	color:     Color,
	thickness: f32,
}

Style :: struct {
	weight:            f32,
	italic:            bool,
	color:             Color,
	underline, strike: r.Opt(Decoration),
}

Text_Run :: struct {
	len:   uint,
	style: Style,
}

Styles :: struct {
	base:    Style,
	palette: ^dec.Palette,
	line:    dec.Line_Format_Style,
	tokens:  []h.Line_Token,
	marks:   []dec.Mark,
	spans:   []r.Rich_Span,
}

Stop :: struct {
	offset: uint,
	x:      f32,
}

Row_X_Map :: struct {
	stops: []Stop,
}

Total_Fit_Row :: struct {
	bytes:        R,
	word_spacing: f32,
}

Ime_Stop :: struct {
	offset: uint,
	x:      i32,
}

Ime_Glyph :: struct {
	bytes:  R,
	x0, x1: i32,
}

Ime_Row :: struct {
	rect:   IRect,
	stops:  []Ime_Stop,
	glyphs: []Ime_Glyph,
}

Geom_Run :: struct {
	bytes:     R,
	rect:      IRect,
	composing: bool,
}

Visual_Row :: struct {
	line:       uint,
	wrap_index: u32,
	bytes:      R,
	rect:       IRect,
	runs:       []Geom_Run,
}

Media :: struct {
	id:   u64,
	rect: IRect,
}

Block_Ref :: struct {
	id:    u64,
	start: uint,
}

Target :: struct {
	kind:  Segment_Kind,
	id:    u64,
	bytes: R,
	rect:  IRect,
}

Row_Input :: struct {
	source:                                           string,
	expanded:                                         Expanded_Tabs,
	display_range:                                    R,
	gaps, fragment_edges:                             []uint,
	line_start:                                       uint,
	origin_x, row_y, row_height, row_width:           f32,
	last_row:                                         bool,
	selection:                                        R,
	caret:                                            r.Opt(uint),
	composition:                                      Opt_Range,
	boundaries, marker_edges:                         []uint,
}

Row_Geometry :: struct {
	xmap:      Row_X_Map,
	piece_xs:  []Stop,
	runs:      []Geom_Run,
	ime:       Ime_Row,
	selection: r.Opt([2]f32),
	caret_x:   r.Opt(f32),
}

Paragraph_Stack :: struct {
	origin_y, height: f32,
}

// ---------------------------------------------------------------------------
// Plan, native shaping and queries (see design.md).

Content :: struct {
	text:      string,
	selection: d.Selection,
	marked:    Opt_Range,
	revision:  u64,
	spans:     []r.Rich_Span,
	blocks:    []r.Block_Entry,
	elements:  []r.Rich_Element,
	shifts:    []Baseline_Shift,
	pads:      []Row_Pad,
	columns:   []Column_Box,
	lead:      f32,
}

// Glyphs of `bytes` are painted `rise` points above the row baseline (below it when
// negative). `strut` is the size of the surrounding text: it, not the smaller shaped
// size, sets the row height and the baseline. Ranges ascend and are disjoint.
Baseline_Shift :: struct {
	bytes:       R,
	strut, rise: f32,
}

// Row_Pad widens the ASCII space at `at` by `width` points without changing the text.
Row_Pad :: struct {
	at:    uint,
	width: f32,
}

Cursor :: enum u8 {
	Bar,
	Block,
	Underline,
}

Inputs :: struct {
	doc_version, fold_version, font_key, content_key: u64,
	viewport:                                          IRect,
	scroll_y:                                          f32,
	// Editors with window metrics set pixels per point to round scroll only.
	// Zero leaves the scroll unchanged.
	pixel_scale:                                       f32,
	wrap_width:                                        i32,
	wrap:                                              bool,
	marked:                                            Opt_Range,
	selection:                                         d.Selection,
}
