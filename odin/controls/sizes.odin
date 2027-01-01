package emaki_controls

Density :: enum u8 {Compact, Standard, Airy}
Corner  :: enum u8 {Compact, Balanced, Rounded}

Sizes :: struct {
	row_h:       f64, // one row of a list or menu, a chrome or status bar
	row_pad:     f64, // left and right inside a row
	menu_pad:    f64, // around the rows of a menu
	tool_h:      f64, // a button in a tool row
	pad:         f64, // left and right of a label in a button, badge or tab
	gap:         f64, // between two controls of one row
	icon_gap:    f64, // between icon and label
	field_inset: f64, // text from the edge of its field
	card_inset:  f64, // content from the edge of a card or panel
	line_gap:    f64, // extra distance of two lines of one paragraph
	item_gap:    f64, // between two entries
	section_gap: f64, // between two sections
}

@(rodata)
SIZES := [Density]Sizes {
	.Compact  = {COMPACT_ROW_H, EDGE, COMPACT_GAP, COMPACT_TOOL_H, EDGE, COMPACT_GAP, COMPACT_GAP, EDGE, EDGE, 0, COMPACT_GAP, 6},
	.Standard = {26, 12, 5, STANDARD_TOOL_H, EDGE, STANDARD_GAP, STANDARD_GAP, EDGE, 12, 0, STANDARD_GAP, 10},
	.Airy     = {28, 16, 6, 26, 10, 8, 6, 8, 16, 0, 8, 14},
}

Radii :: struct {card, pill, control: f64}
@(rodata)
RADII := [Corner]Radii {.Compact = {4, 6, 4}, .Balanced = {10, 10, 8}, .Rounded = {16, 9999, 10}}

COMPACT_ROW_H :: 24.0
COMPACT_TOOL_H :: 20.0
COMPACT_GAP :: 4.0
STANDARD_GAP :: 6.0

EDGE :: 8.0          // left and right edge of everything in an Emaki pane
BADGE_PAD :: 3.0     // Hop badge: it must not hide the characters beside its target
CHROME_BUTTON_INSET :: 2.0
DRAWING_TOOL_H :: 30.0
SWATCH :: 10.0
SWATCH_LARGE :: 14.0
WIDGET_PAD :: 8.0
WIDGET_PAD_Y :: 4.0
WIDGET_GAP :: 4.0

STANDARD_TOOL_H :: 22.0
TERMINAL_HEADER_H :: 34.0
TERMINAL_BUTTON_MIN :: 104.0
MEDIA_LABEL_H :: 18.0
MEDIA_LABEL_PT :: 14.0
CANVAS_BUTTON_BORDER :: 1.0
CANVAS_SWATCH_INSET :: 6.0
PAGE_ARROW_W :: 32.0
VIM_STATUS_H :: 25.0
CODE_GUTTER_W :: 42.0
