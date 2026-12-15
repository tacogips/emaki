package chart_interaction

import charts "../../charts"

// Status of an operation that can fail. Failure never changes committed data,
// revision, visibility, scroll or effects.
Status :: enum u8 {
	Ok,
	Overflow, // a size, product or narrowing does not fit (includes charts.Overflow)
	Allocation_Failed,
	Invalid_UTF8,
	Non_Finite, // an aggregate sum is not finite
	Bad_Argument,
	Too_Large, // an extent is not representable in the f32 drawing space
}

TEXT_SIZE :: f32(12) // axis, legend, tooltip type size in points
LINE_HEIGHT :: f32(16)
FORMAT_STACK :: 320 // bytes of the default formatter (always sufficient)
SWATCH :: f32(8)
LEGEND_SWATCH_GAP :: f32(5)
LEGEND_GAP_X :: f32(12)
LEGEND_GAP_Y :: f32(4)
LEGEND_PAD_TOP :: f32(6)
CLICK_SLOP :: f64(3) // logical points of drag before a press becomes a pan
WHEEL_LINE :: f64(40)
EDGE_EPSILON :: f64(0.5)
PIN_EPSILON :: f64(1.0)
FALLBACK_PLOT_W :: f32(240)
MIN_PLOT_H :: f32(40)
MAX_EXTENT :: f64(1.0e12)

// Tooltip metrics (points), as the archived constants.
TT_PAD_X :: f32(10)
TT_PAD_Y :: f32(8)
TT_ROW_GAP :: f32(4)
TT_SWATCH_GAP :: f32(6)
TT_SWATCH_TOTAL :: SWATCH + TT_SWATCH_GAP
TT_COL_GAP :: f32(10)
TT_DIVIDER_H :: f32(1)
TT_ANCHOR_GAP :: f32(8)
TT_MIN_LABEL_W :: f32(24)

// Text measurement supplied by the painter (or a fixture). `width` is the advance of one
// unwrapped line. `fit` is the byte length of the longest prefix, ending at a composed
// character boundary, whose width is at most max_width (0 when not even one composed
// character fits). Both must use the font that is drawn.
Measurer :: struct {
	user:  rawptr,
	width: proc(user: rawptr, text: string, size: f32) -> f32,
	fit:   proc(user: rawptr, text: string, size: f32, max_width: f32) -> int,
}

// Value formatter for Y ticks, tooltip rows and totals. It is borrowed until replaced or
// destroyed, invoked synchronously without reentry, and writes UTF-8 into dst. It
// returns the required length: the bytes are valid only when the result is <= len(dst);
// otherwise the caller retries with a buffer of at least that length.
Formatter :: struct {
	user:   rawptr,
	format: proc(user: rawptr, value: f64, dst: []u8) -> int,
}

// Layout and display configuration (archived defaults in default_config).
Config :: struct {
	height:             f32,
	y_axis_width:       f32,
	x_axis_height:      f32,
	target_y_ticks:     u64,
	bar_gap_ratio:      f32,
	max_bar_width:      charts.OptionalF32,
	min_bar_width:      f32,
	min_slot_width:     charts.OptionalF32,
	edge_pan_threshold: f32,
	bar_corner_radius:  f32,
	x_label_min_gap:    f32,
	tooltip_margin:     f32,
	show_legend:        bool,
	show_gridlines:     bool,
	empty_label:        string, // copied by chart_set_config
	total_label:        string, // copied by chart_set_config
}

default_config :: proc() -> Config {
	return Config {
		height = 180,
		y_axis_width = 48,
		x_axis_height = 22,
		target_y_ticks = 4,
		bar_gap_ratio = 0.28,
		max_bar_width = charts.OptionalF32{value = 44, present = true},
		min_bar_width = 2,
		edge_pan_threshold = 80,
		bar_corner_radius = 3,
		x_label_min_gap = 6,
		tooltip_margin = 8,
		show_legend = true,
		show_gridlines = true,
		empty_label = "No data",
		total_label = "Total",
	}
}

// Input to chart_set_data. All strings and slices are borrowed only during the call.
Series_In :: struct {
	label: string,
	color: Hsla,
}

Bucket_In :: struct {
	label:  string,
	values: []f64,
}

// ---------------------------------------------------------------------------
// Events and effects

Move :: struct {
	pos: [2]f64,
}
Down :: struct {
	pos: [2]f64,
}
Drag :: struct {
	pos: [2]f64,
}
Up :: struct {
	pos: [2]f64,
}
Leave :: struct {}
// Wheel deltas keep native signs. `lines` marks line (not precise pixel) units.
Wheel :: struct {
	pos:   [2]f64,
	dx:    f64,
	dy:    f64,
	lines: bool,
	shift: bool,
}
// Cancel ends capture and presses: focus loss, window close, lost button.
Cancel :: struct {}
Start :: struct {}
Latest :: struct {}

Event :: union {
	Move,
	Down,
	Drag,
	Up,
	Leave,
	Wheel,
	Cancel,
	Start,
	Latest,
}

Hover_Changed :: struct {
	has:   bool,
	index: int,
}
Legend_Toggled :: struct {
	index:   int,
	visible: bool,
}
Bucket_Clicked :: struct {
	index: int,
}
// Edge_Pan: direction -1 (left edge) or +1 (right edge), once per threshold crossing.
Edge_Pan :: struct {
	direction: int,
}

Effect :: union {
	Hover_Changed,
	Legend_Toggled,
	Bucket_Clicked,
	Edge_Pan,
}

MAX_EFFECTS :: 8

// Result of dispatch: `effects` is a view valid until the next operation on the chart.
// `status` is not Ok when the scene the event resolves against could not be prepared
// (allocation failure, overflow, extent too large). A failed dispatch changes no committed
// data, never applies a geometry-dependent event and always releases pointer capture and
// pending presses on Down, Move and Up so capture can never stay stuck.
Result :: struct {
	consumed: bool, // the event was handled (stop propagation)
	redraw:   bool, // observable chart state changed
	effects:  []Effect,
	status:   Status,
}

// ---------------------------------------------------------------------------
// Scene: everything the painter and the hit tests read. All slices are views into
// chart-owned storage and expire on the next mutation, prepare or destroy.

Text_Span :: struct {
	off, len: int,
}

Tick_Label :: struct {
	text: Text_Span,
	y:    f32, // top of the 12 point label box, plot-local, centered on the gridline
	grid: f32, // gridline y
}

X_Label :: struct {
	bucket:    int, // global bucket index (the text is that bucket's label)
	left_x:    f32, // plot-local
	max_width: f32,
	alignment: charts.LabelAnchorAlignment,
}

Legend_Item :: struct {
	series:    int,
	rect:      charts.Rect2, // window points: the click region (swatch + label)
	label_len: int, // bytes of the label drawn (< label length when truncated)
	truncated: bool,
	visible:   bool,
}

Tooltip_Row :: struct {
	series:          int,
	value:           Text_Span,
	label_len:       int,
	label_truncated: bool,
	stacked:         bool,
	lines:           int,
}

Tooltip :: struct {
	active:          bool,
	bucket:          int,
	anchor:          charts.Rect2, // window points
	bounds:          charts.Rect2, // the panel box, window points
	layout:          charts.TooltipLayout,
	rows:            []Tooltip_Row,
	total_text:      Text_Span,
	total_stacked:   bool,
	total_lines:     int,
	header_lines:    int,
	inner_width:     f32, // wrap width of the panel content
	scroll_extent:   f32, // content extent along the scrolled region
	scroll_avail:    f32,
	max_travel:      f32,
	travel:          f32, // current vertical scroll offset (>= 0)
}

Scene :: struct {
	valid:         bool,
	revision:      u64, // advances on every successful prepare
	bounds:        charts.Rect2, // chart rectangle incl. legend, window points
	plot:          charts.Rect2, // window points
	y_axis:        charts.Rect2,
	x_axis:        charts.Rect2,
	legend_height: f32,
	offset:        f64,
	max_scroll:    f64,
	content_width: f64,
	slot_width:    f64,
	first_bucket:  int, // visible [first_bucket, last_bucket)
	last_bucket:   int,
	scale_max:     f64,
	empty:         bool, // zero buckets: draw the empty label
	gridlines:     []charts.GridlineLayout, // plot-local y
	ticks:         []Tick_Label,
	columns:       []charts.BarColumn, // plot-local x/y, global bucket_index
	x_labels:      []X_Label,
	legend:        []Legend_Item,
	tooltip:       Tooltip,
}

// Counters for work-bound tests.
Stats :: struct {
	prepares:      u64,
	rows_visited:  u64, // bucket rows handed to the core layout (excluding the summary)
	measurements:  u64,
	columns:       u64,
	hit_tests:     u64,
	growth_events: u64, // reserve calls that increased a scratch capacity
}
