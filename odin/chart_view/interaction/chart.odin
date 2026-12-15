package chart_interaction

import "base:runtime"
import "core:unicode/utf8"
import charts "../../charts"

// Staged, owned chart data. Labels are bytes plus offsets, values are one flat f64 array
// with row offsets (ragged rows allowed). Never copy a live Data.
Data :: struct {
	series_count: int,
	series_text:  [dynamic]u8,
	series_off:   [dynamic]int, // series_count + 1
	series_color: [dynamic]Hsla,
	bucket_count: int,
	bucket_text:  [dynamic]u8,
	bucket_off:   [dynamic]int, // bucket_count + 1
	values:       [dynamic]f64,
	row_off:      [dynamic]int, // bucket_count + 1
	visible:      [dynamic]bool, // series_count
	peak:         f64, // maximum total of the visible series over all buckets
}

// Pointer capture: the state of one primary-button press.
Capture :: struct {
	active:       bool,
	last_x:       f64,
	edge_accum:   f64,
	down_x:       f64,
	latched:      bool, // the press became a pan (moved CLICK_SLOP or more)
	max_disp:     f64,
	click_has:    bool, // the press began on a plot bucket
	click_bucket: int,
	click_rev:    u64,
}

// Fixture regions replace the measured tooltip rectangles in replay and tests. Production
// code never enables it.
Fixture :: struct {
	enabled:     bool,
	anchor:      charts.Rect2,
	panel:       charts.Rect2,
	scroll_mode: charts.TooltipScrollMode,
	extent:      f32,
	avail:       f32,
}

// Chart owns one stacked bar chart. Initialize a zero value with chart_init and an
// allocator that supports growth and free, keep it at a stable address, never copy it
// and call chart_destroy. One writer on the host thread.
Chart :: struct {
	allocator:    runtime.Allocator,
	ready:        bool,
	data:         Data,
	cfg:          Config, // string fields are empty; see chart_empty_label
	cfg_text:     [dynamic]u8,
	empty_len:    int,
	total_len:    int,
	theme:        Chart_Theme,
	measurer:     Measurer,
	formatter:    Formatter,
	bounds:       charts.Rect2,
	viewport:     charts.Size2,
	offset:       f64,
	pinned:       bool,
	hover_has:    bool,
	hover_index:  int,
	tt_travel:    f32,
	cap:          Capture,
	press_has:    bool, // a legend press is pending
	press_index:  int,
	layout_rev:   u64, // data, config, geometry and visibility changes
	data_rev:     u64,
	state_rev:    u64, // any observable change
	dirty:        bool,
	effects:      [MAX_EFFECTS]Effect,
	n_effects:    int,
	storage:      charts.Storage,
	rows_view:    [dynamic][]f64,
	summary:      [dynamic]f64,
	centers:      [dynamic]f32,
	widths:       [dynamic]f32,
	label_bucket: [dynamic]int,
	x_labels:     [dynamic]X_Label,
	ticks_out:    [dynamic]Tick_Label,
	legend_items: [dynamic]Legend_Item,
	tt_rows:      [dynamic]Tooltip_Row,
	tt_widths:    [dynamic]charts.RowWidths,
	tt_lines:     [dynamic]u64,
	arena:        [dynamic]u8,
	hit:          charts.StackedBarLayout,
	scene:        Scene,
	fixture:      Fixture,
	stats:        Stats,
}

// ---------------------------------------------------------------------------
// Storage helpers

@(private)
grow :: proc(c: ^Chart, a: ^[dynamic]$T, n: int) -> Status {
	if n <= cap(a^) {
		return .Ok
	}
	if n < 0 || n > max(int) / 2 / size_of(T) {
		return .Overflow
	}
	want := max(n, cap(a^) * 2, 8)
	if want > max(int) / size_of(T) {
		want = n
	}
	if err := reserve(a, want); err != nil {
		return .Allocation_Failed
	}
	c.stats.growth_events += 1
	return .Ok
}

// ensure_len sets len(a) = n, growing capacity once. On failure a keeps its length.
@(private)
ensure_len :: proc(c: ^Chart, a: ^[dynamic]$T, n: int) -> Status {
	if st := grow(c, a, n); st != .Ok {
		return st
	}
	if err := resize(a, n); err != nil {
		return .Allocation_Failed
	}
	return .Ok
}

@(private)
alloc_exact :: proc(a: ^[dynamic]$T, n: int, allocator: runtime.Allocator) -> bool {
	a^ = make([dynamic]T, 0, 0, allocator)
	if n <= 0 {
		return true
	}
	if n > max(int) / size_of(T) {
		return false
	}
	if err := reserve(a, n); err != nil {
		return false
	}
	return true
}

@(private)
data_destroy :: proc(d: ^Data) {
	delete(d.series_text)
	delete(d.series_off)
	delete(d.series_color)
	delete(d.bucket_text)
	delete(d.bucket_off)
	delete(d.values)
	delete(d.row_off)
	delete(d.visible)
	d^ = {}
}

@(private)
series_visible :: proc "contextless" (visible: []bool, i: int) -> bool {
	if i >= 0 && i < len(visible) {
		return visible[i]
	}
	return true
}

// compute_peak is the largest per-bucket total of the visible series. Sanitization and
// summation order are those of charts.compute_stacked_bar_layout.
@(private)
compute_peak :: proc(d: ^Data) -> f64 {
	peak: f64 = 0
	for b in 0 ..< d.bucket_count {
		total: f64 = 0
		lo, hi := d.row_off[b], d.row_off[b + 1]
		for k in lo ..< hi {
			if series_visible(d.visible[:], k - lo) {
				total += charts.sanitize_non_negative(d.values[k])
			}
		}
		if total > peak {
			peak = total
		}
	}
	return peak
}

// data_stage validates the borrowed input and copies it into fresh owned storage.
// `old` supplies the previous series labels and visibility.
@(private)
data_stage :: proc(out: ^Data, series: []Series_In, buckets: []Bucket_In, old: ^Data, allocator: runtime.Allocator) -> Status {
	out^ = {}
	series_bytes, bucket_bytes, value_count := 0, 0, 0
	for s in series {
		if len(s.label) > max(int) - series_bytes {
			return .Overflow
		}
		series_bytes += len(s.label)
		if !utf8.valid_string(s.label) {
			return .Invalid_UTF8
		}
	}
	for b in buckets {
		if len(b.label) > max(int) - bucket_bytes {
			return .Overflow
		}
		bucket_bytes += len(b.label)
		if !utf8.valid_string(b.label) {
			return .Invalid_UTF8
		}
		if len(b.values) > max(int) - value_count {
			return .Overflow
		}
		value_count += len(b.values)
		total: f64 = 0
		for v in b.values {
			total += charts.sanitize_non_negative(v)
		}
		if !finite64(total) {
			return .Non_Finite
		}
	}
	if value_count > max(int) / size_of(f64) / 2 || len(buckets) > max(int) / size_of(int) / 2 {
		return .Overflow
	}

	ok := alloc_exact(&out.series_text, series_bytes, allocator)
	ok = alloc_exact(&out.series_off, len(series) + 1, allocator) && ok
	ok = alloc_exact(&out.series_color, len(series), allocator) && ok
	ok = alloc_exact(&out.bucket_text, bucket_bytes, allocator) && ok
	ok = alloc_exact(&out.bucket_off, len(buckets) + 1, allocator) && ok
	ok = alloc_exact(&out.values, value_count, allocator) && ok
	ok = alloc_exact(&out.row_off, len(buckets) + 1, allocator) && ok
	ok = alloc_exact(&out.visible, len(series), allocator) && ok
	if !ok {
		return .Allocation_Failed
	}

	out.series_count = len(series)
	out.bucket_count = len(buckets)
	append(&out.series_off, 0)
	for s in series {
		append(&out.series_text, ..transmute([]u8)s.label)
		append(&out.series_off, len(out.series_text))
		append(&out.series_color, s.color)
	}
	append(&out.bucket_off, 0)
	append(&out.row_off, 0)
	for b in buckets {
		append(&out.bucket_text, ..transmute([]u8)b.label)
		append(&out.bucket_off, len(out.bucket_text))
		append(&out.values, ..b.values)
		append(&out.row_off, len(out.values))
	}

	same := old != nil && old.series_count == len(series)
	if same {
		for s, i in series {
			prev := string(old.series_text[old.series_off[i]:old.series_off[i + 1]])
			if prev != s.label {
				same = false
				break
			}
		}
	}
	for i in 0 ..< len(series) {
		append(&out.visible, same ? old.visible[i] : true)
	}
	out.peak = compute_peak(out)
	return .Ok
}

// ---------------------------------------------------------------------------
// Lifecycle

default_measurer :: proc() -> Measurer {
	return Measurer{width = estimate_width, fit = estimate_fit}
}

@(private)
default_format :: proc(user: rawptr, value: f64, dst: []u8) -> int {
	text, ok := charts.format_compact_value(value, dst)
	if !ok {
		return FORMAT_STACK
	}
	return len(text)
}

default_formatter :: proc() -> Formatter {
	return Formatter{format = default_format}
}

// chart_init prepares a zero Chart. The allocator must support growth and free.
chart_init :: proc(c: ^Chart, allocator: runtime.Allocator) -> Status {
	if c == nil || c.ready || allocator.procedure == nil {
		return .Bad_Argument
	}
	c^ = {}
	c.allocator = allocator
	c.cfg_text = make([dynamic]u8, 0, 0, allocator)
	c.rows_view = make([dynamic][]f64, 0, 0, allocator)
	c.summary = make([dynamic]f64, 0, 0, allocator)
	c.centers = make([dynamic]f32, 0, 0, allocator)
	c.widths = make([dynamic]f32, 0, 0, allocator)
	c.label_bucket = make([dynamic]int, 0, 0, allocator)
	c.x_labels = make([dynamic]X_Label, 0, 0, allocator)
	c.ticks_out = make([dynamic]Tick_Label, 0, 0, allocator)
	c.legend_items = make([dynamic]Legend_Item, 0, 0, allocator)
	c.tt_rows = make([dynamic]Tooltip_Row, 0, 0, allocator)
	c.tt_widths = make([dynamic]charts.RowWidths, 0, 0, allocator)
	c.tt_lines = make([dynamic]u64, 0, 0, allocator)
	c.arena = make([dynamic]u8, 0, 0, allocator)
	charts.init_storage(&c.storage, allocator)
	var_data_zero(c)
	c.theme = theme_dark()
	c.measurer = default_measurer()
	c.formatter = default_formatter()
	c.pinned = true
	c.dirty = true
	c.ready = true
	c.bounds = charts.Rect2{0, 0, 48 + FALLBACK_PLOT_W, 180}
	c.viewport = charts.Size2{c.bounds.width, c.bounds.height}
	if st := chart_set_config(c, default_config()); st != .Ok {
		chart_destroy(c)
		return st
	}
	return .Ok
}

@(private)
var_data_zero :: proc(c: ^Chart) {
	c.data = {}
	c.data.series_text = make([dynamic]u8, 0, 0, c.allocator)
	c.data.series_off = make([dynamic]int, 0, 0, c.allocator)
	c.data.series_color = make([dynamic]Hsla, 0, 0, c.allocator)
	c.data.bucket_text = make([dynamic]u8, 0, 0, c.allocator)
	c.data.bucket_off = make([dynamic]int, 0, 0, c.allocator)
	c.data.values = make([dynamic]f64, 0, 0, c.allocator)
	c.data.row_off = make([dynamic]int, 0, 0, c.allocator)
	c.data.visible = make([dynamic]bool, 0, 0, c.allocator)
}

// chart_destroy releases every owned array in reverse order and zeroes the owner. Safe
// on a zero or partly initialized chart. Every view from the chart expires.
chart_destroy :: proc(c: ^Chart) {
	if c == nil {
		return
	}
	delete(c.arena)
	delete(c.tt_lines)
	delete(c.tt_widths)
	delete(c.tt_rows)
	delete(c.legend_items)
	delete(c.ticks_out)
	delete(c.x_labels)
	delete(c.label_bucket)
	delete(c.widths)
	delete(c.centers)
	delete(c.summary)
	delete(c.rows_view)
	charts.destroy_storage(&c.storage)
	data_destroy(&c.data)
	delete(c.cfg_text)
	c^ = {}
}

// ---------------------------------------------------------------------------
// Change bookkeeping

@(private)
begin_op :: proc(c: ^Chart) {
	c.n_effects = 0
}

@(private)
push_effect :: proc(c: ^Chart, e: Effect) {
	if c.n_effects < MAX_EFFECTS {
		c.effects[c.n_effects] = e
		c.n_effects += 1
	}
}

@(private)
touch :: proc(c: ^Chart) {
	c.state_rev += 1
	c.dirty = true
}

// layout_changed: data, configuration, geometry or visibility changed. Pending clicks
// and legend presses are cancelled and the hover is revalidated against the new window.
@(private)
layout_changed :: proc(c: ^Chart) {
	// The stored offset follows the new extent immediately (never waits for a prepare), so
	// shrink followed by growth cannot resurrect a stale offset.
	c.offset = compute_viewport(c).offset
	c.layout_rev += 1
	c.cap.click_has = false
	c.press_has = false
	touch(c)
	revalidate_hover(c)
}

@(private)
set_hover :: proc(c: ^Chart, has: bool, index: int) -> bool {
	if c.hover_has == has && (!has || c.hover_index == index) {
		return false
	}
	if has && (!c.hover_has || c.hover_index != index) {
		c.tt_travel = 0
	}
	c.hover_has = has
	c.hover_index = has ? index : 0
	if !has {
		c.tt_travel = 0
	}
	push_effect(c, Hover_Changed{has = has, index = c.hover_index})
	touch(c)
	return true
}

// revalidate_hover keeps an in-range hover only while its slot is in the viewport.
@(private)
revalidate_hover :: proc(c: ^Chart) {
	if !c.hover_has {
		return
	}
	v := compute_viewport(c)
	if c.hover_index < 0 || c.hover_index >= c.data.bucket_count || c.hover_index < v.first || c.hover_index >= v.last {
		set_hover(c, false, 0)
	}
}

// ---------------------------------------------------------------------------
// Viewport (shared by prepare, revalidation and input)

@(private)
Viewport :: struct {
	plot_w:     f64,
	content:    f64,
	max_scroll: f64,
	offset:     f64, // resolved
	slot:       f64,
	first:      int,
	last:       int,
}

@(private)
sanitize_f32 :: proc "contextless" (v: f32) -> f32 {
	if v - v == 0 && v > 0 {
		return v
	}
	return 0
}

@(private)
plot_width_of :: proc(c: ^Chart) -> f64 {
	w := f64(c.bounds.width) - f64(sanitize_f32(c.cfg.y_axis_width))
	if finite64(w) && w > 0 {
		return w
	}
	return 0
}

@(private)
min_slot_of :: proc(c: ^Chart) -> f64 {
	if c.cfg.min_slot_width.present {
		return f64(c.cfg.min_slot_width.value)
	}
	return 0
}

@(private)
compute_viewport :: proc(c: ^Chart) -> Viewport {
	v: Viewport
	n := c.data.bucket_count
	v.plot_w = plot_width_of(c)
	v.content = content_width(n, v.plot_w, min_slot_of(c))
	v.max_scroll = max_scroll_of(n, v.plot_w, min_slot_of(c))
	v.offset = resolve_offset(c.pinned, c.offset, v.max_scroll)
	if n > 0 && v.plot_w > 0 {
		v.slot = v.content / f64(n)
		v.first, v.last = visible_range(n, v.slot, v.offset, v.plot_w)
	}
	return v
}

// ---------------------------------------------------------------------------
// Public mutators

// chart_set_data replaces series and buckets. Nothing is retained from the arguments.
// Legend visibility is preserved iff the ordered series labels (and count) match byte for
// byte; otherwise every series becomes visible. A hover stays only while its slot
// remains visible. Failure changes nothing.
chart_set_data :: proc(c: ^Chart, series: []Series_In, buckets: []Bucket_In) -> Status {
	if c == nil || !c.ready {
		return .Bad_Argument
	}
	begin_op(c)
	staged: Data
	if st := data_stage(&staged, series, buckets, &c.data, c.allocator); st != .Ok {
		data_destroy(&staged)
		return st
	}
	old := c.data
	c.data = staged
	data_destroy(&old)
	c.data_rev += 1
	layout_changed(c)
	return .Ok
}

// chart_set_config copies the configuration, including its strings.
chart_set_config :: proc(c: ^Chart, cfg: Config) -> Status {
	if c == nil || !c.ready {
		return .Bad_Argument
	}
	begin_op(c)
	if !utf8.valid_string(cfg.empty_label) || !utf8.valid_string(cfg.total_label) {
		return .Invalid_UTF8
	}
	if len(cfg.empty_label) > max(int) - len(cfg.total_label) {
		return .Overflow
	}
	text: [dynamic]u8
	if !alloc_exact(&text, len(cfg.empty_label) + len(cfg.total_label), c.allocator) {
		delete(text)
		return .Allocation_Failed
	}
	append(&text, ..transmute([]u8)cfg.empty_label)
	append(&text, ..transmute([]u8)cfg.total_label)
	delete(c.cfg_text)
	c.cfg_text = text
	c.empty_len = len(cfg.empty_label)
	c.total_len = len(cfg.total_label)
	c.cfg = cfg
	c.cfg.empty_label = ""
	c.cfg.total_label = ""
	layout_changed(c)
	return .Ok
}

chart_empty_label :: proc(c: ^Chart) -> string {
	return string(c.cfg_text[:c.empty_len])
}

chart_total_label :: proc(c: ^Chart) -> string {
	return string(c.cfg_text[c.empty_len:c.empty_len + c.total_len])
}

// chart_config returns the configuration including its strings. The strings are views of
// chart-owned storage that expire on the next chart_set_config or chart_destroy, and
// passing the result back to chart_set_config is safe (the new text is staged first).
chart_config :: proc(c: ^Chart) -> Config {
	if c == nil || !c.ready {
		return {}
	}
	out := c.cfg
	out.empty_label = chart_empty_label(c)
	out.total_label = chart_total_label(c)
	return out
}

chart_set_theme :: proc(c: ^Chart, theme: Chart_Theme) {
	if c == nil || !c.ready {
		return
	}
	begin_op(c)
	c.theme = theme
	touch(c)
}

chart_theme :: proc(c: ^Chart) -> Chart_Theme {
	return c.theme
}

// chart_set_formatter borrows the formatter until it is replaced or the chart is
// destroyed. A nil procedure restores the default compact formatter.
chart_set_formatter :: proc(c: ^Chart, f: Formatter) {
	if c == nil || !c.ready {
		return
	}
	begin_op(c)
	if f.format == nil {
		c.formatter = default_formatter()
	} else {
		c.formatter = f
	}
	layout_changed(c)
}

// chart_set_measurer borrows the measurer; a nil width or fit restores the estimator.
chart_set_measurer :: proc(c: ^Chart, m: Measurer) {
	if c == nil || !c.ready {
		return
	}
	begin_op(c)
	if m.width == nil || m.fit == nil {
		c.measurer = default_measurer()
	} else {
		c.measurer = m
	}
	layout_changed(c)
}

// chart_set_bounds places the chart (window points, top-left origin) and gives the
// window viewport used to constrain the tooltip. Pointer coordinates are never scaled:
// they are window points like these.
chart_set_bounds :: proc(c: ^Chart, bounds: charts.Rect2, viewport: charts.Size2) -> Status {
	if c == nil || !c.ready {
		return .Bad_Argument
	}
	begin_op(c)
	if !finite64(f64(bounds.x)) || !finite64(f64(bounds.y)) || !finite64(f64(bounds.width)) || !finite64(f64(bounds.height)) {
		return .Bad_Argument
	}
	if !finite64(f64(viewport.width)) || !finite64(f64(viewport.height)) || bounds.width < 0 || bounds.height < 0 || viewport.width < 0 || viewport.height < 0 {
		return .Bad_Argument
	}
	if bounds == c.bounds && viewport == c.viewport {
		return .Ok
	}
	c.bounds = bounds
	c.viewport = viewport
	layout_changed(c)
	return .Ok
}

// chart_set_series_visible sets one flag; invalid indices and unchanged values are
// ignored (false). No effect is emitted.
chart_set_series_visible :: proc(c: ^Chart, index: int, visible: bool) -> bool {
	if c == nil || !c.ready {
		return false
	}
	begin_op(c)
	if index < 0 || index >= len(c.data.visible) || c.data.visible[index] == visible {
		return false
	}
	c.data.visible[index] = visible
	c.data.peak = compute_peak(&c.data)
	layout_changed(c)
	return true
}

// chart_toggle_series flips one flag and emits Legend_Toggled once.
chart_toggle_series :: proc(c: ^Chart, index: int) -> (visible: bool, ok: bool) {
	if c == nil || !c.ready {
		return false, false
	}
	begin_op(c)
	if index < 0 || index >= len(c.data.visible) {
		return false, false
	}
	visible = !c.data.visible[index]
	c.data.visible[index] = visible
	c.data.peak = compute_peak(&c.data)
	layout_changed(c)
	push_effect(c, Legend_Toggled{index = index, visible = visible})
	return visible, true
}

// chart_scroll_to_latest pins the viewport to the end.
chart_scroll_to_latest :: proc(c: ^Chart) {
	if c == nil || !c.ready {
		return
	}
	begin_op(c)
	v := compute_viewport(c)
	c.pinned = true
	c.offset = v.max_scroll
	touch(c)
	revalidate_hover(c)
}

// chart_scroll_to_start unpins the viewport at zero, even when there is no travel.
chart_scroll_to_start :: proc(c: ^Chart) {
	if c == nil || !c.ready {
		return
	}
	begin_op(c)
	c.pinned = false
	c.offset = 0
	touch(c)
	revalidate_hover(c)
}

chart_set_fixture :: proc(c: ^Chart, f: Fixture) {
	if c == nil || !c.ready {
		return
	}
	c.fixture = f
	touch(c)
}

// ---------------------------------------------------------------------------
// Read-only queries

chart_series_count :: proc(c: ^Chart) -> int {
	return c.data.series_count
}

chart_bucket_count :: proc(c: ^Chart) -> int {
	return c.data.bucket_count
}

chart_series_label :: proc(c: ^Chart, i: int) -> string {
	if i < 0 || i >= c.data.series_count {
		return ""
	}
	return string(c.data.series_text[c.data.series_off[i]:c.data.series_off[i + 1]])
}

chart_series_color :: proc(c: ^Chart, i: int) -> Hsla {
	if i < 0 || i >= c.data.series_count {
		return c.theme.value_text
	}
	return c.data.series_color[i]
}

chart_bucket_label :: proc(c: ^Chart, i: int) -> string {
	if i < 0 || i >= c.data.bucket_count {
		return ""
	}
	return string(c.data.bucket_text[c.data.bucket_off[i]:c.data.bucket_off[i + 1]])
}

// chart_row returns the values of one bucket (a view that expires on the next mutation).
chart_row :: proc(c: ^Chart, i: int) -> []f64 {
	if i < 0 || i >= c.data.bucket_count {
		return nil
	}
	return c.data.values[c.data.row_off[i]:c.data.row_off[i + 1]]
}

chart_visible_series :: proc(c: ^Chart) -> []bool {
	return c.data.visible[:]
}

chart_series_visible :: proc(c: ^Chart, i: int) -> bool {
	return series_visible(c.data.visible[:], i)
}

chart_peak :: proc(c: ^Chart) -> f64 {
	return c.data.peak
}

chart_hover :: proc(c: ^Chart) -> (index: int, has: bool) {
	return c.hover_index, c.hover_has
}

chart_offset :: proc(c: ^Chart) -> f64 {
	return compute_viewport(c).offset
}

chart_max_scroll :: proc(c: ^Chart) -> f64 {
	return compute_viewport(c).max_scroll
}

chart_pinned :: proc(c: ^Chart) -> bool {
	return c.pinned
}

chart_capturing :: proc(c: ^Chart) -> bool {
	return c.cap.active
}

chart_capture :: proc(c: ^Chart) -> Capture {
	return c.cap
}

// chart_legend_press reports the legend entry whose press is pending (a press that has not
// been released yet).
chart_legend_press :: proc(c: ^Chart) -> (index: int, has: bool) {
	return c.press_has ? c.press_index : 0, c.press_has
}

chart_tooltip_travel :: proc(c: ^Chart) -> f32 {
	return c.tt_travel
}

// chart_effects returns the effects of the last mutating operation (valid until the next).
chart_effects :: proc(c: ^Chart) -> []Effect {
	return c.effects[:c.n_effects]
}

chart_revision :: proc(c: ^Chart) -> u64 {
	return c.state_rev
}

chart_stats :: proc(c: ^Chart) -> Stats {
	return c.stats
}

chart_bounds :: proc(c: ^Chart) -> charts.Rect2 {
	return c.bounds
}

// chart_text resolves a span of the scene text arena. Valid until the next prepare.
chart_text :: proc(c: ^Chart, s: Text_Span) -> string {
	if s.off < 0 || s.len < 0 || s.off > len(c.arena) || s.len > len(c.arena) - s.off {
		return ""
	}
	return string(c.arena[s.off:s.off + s.len])
}
