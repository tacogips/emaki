#+build darwin
package document_host_native

// Presentation of a document_host.Host through rich_layout. The Host stays the single owner of
// the document; this file only borrows its committed text for one build call and keeps the
// shaped plan. Shaping covers the whole text with one wrap width. Per-line plans and Host
// publication stamps are not implemented here (see implementation.md); media presentation
// goes through the Surface typed providers in providers.odin.

import host ".."
import "core:math"
import dec "../../decor"
import rl "../../rich_layout"
import t_ "../../typography"

Error :: enum u8 {
	None,
	Host,
	Font,
	Layout,
	Bad_Input,
	Busy,
	Encode,
	Paint,
	Limit,
	Out_Of_Memory,
}

Layout :: struct {
	plan:  rl.Plan,
	work:  rl.Workspace,
	ready: bool,
	valid: bool, // a complete layout was built by the most recent attempt
	ticket: host.Row_Ticket,
	width, height: i32,
	scale: f32,
	has_metrics: bool,
	host_lifetime: u64,
	display: []u8, // marker-substituted shaping text owned until the next build
	plans: []rl.Plan, // per-line plans from published prepare (owned)
	tops: []f64, // document top per line for per-line plans
	heights: []f64, // shaped text height per line (excluding media)
	cache_keys: []Shape_Key, // per-line shape inputs; a plan is reused only on exact match
	sel_bgs: [][dynamic]rl.Background, // per-line backgrounds incl. selection, owned
	cache_width: i32,
}

layout_init :: proc(l: ^Layout) -> Error {
	// A live workspace owns allocations and must be destroyed before reuse.
	if l == nil || l.ready {
		return .Layout
	}
	if rl.workspace_init(&l.work, context.allocator) != .None {
		return .Layout
	}
	l.ready = true
	return .None
}

layout_destroy :: proc(l: ^Layout) {
	if l == nil || !l.ready {
		return
	}
	rl.plan_destroy(&l.plan)
	rl.workspace_destroy(&l.work)
	if l.display != nil {
		delete(l.display, context.allocator)
	}
	plans_clear(l)
	l^ = {}
}

// plans_clear destroys per-line plans and their index arrays.
@(private)
plans_clear :: proc(l: ^Layout) {
	for i in 0 ..< len(l.plans) {
		rl.plan_destroy(&l.plans[i])
	}
	if l.plans != nil {
		delete(l.plans, context.allocator)
		l.plans = nil
	}
	if l.tops != nil {
		delete(l.tops, context.allocator)
		l.tops = nil
	}
	if l.heights != nil {
		delete(l.heights, context.allocator)
		l.heights = nil
	}
	if l.cache_keys != nil {
		for &key in l.cache_keys {
			delete(key.display)
			delete(key.spans)
			delete(key.blocks)
			delete(key.marks)
			delete(key.shifts)
			delete(key.pads)
			delete(key.columns)
			delete(key.widths)
			delete(key.words)
		}
		delete(l.cache_keys, context.allocator)
		l.cache_keys = nil
	}
	for bg in l.sel_bgs {
		if bg != nil {
			delete(bg)
		}
	}
	if l.sel_bgs != nil {
		delete(l.sel_bgs, context.allocator)
		l.sel_bgs = nil
	}
	l.cache_width = 0
}

// plans_begin ensures per-line storage for `count` lines. When the count
// already matches, existing plans are retained for exact reuse;
// otherwise all plans are destroyed and fresh zero storage is allocated.
@(private)
plans_begin :: proc(l: ^Layout, count: int) -> bool {
	if count < 0 {
		return false
	}
	if len(l.plans) == count && count > 0 {
		l.valid = false
		return true
	}
	plans_clear(l)
	l.valid = false
	plans, e1 := make([]rl.Plan, count, context.allocator)
	if e1 != nil {
		return false
	}
	tops, e2 := make([]f64, count, context.allocator)
	if e2 != nil {
		delete(plans, context.allocator)
		return false
	}
	heights, e3 := make([]f64, count, context.allocator)
	if e3 != nil {
		delete(plans, context.allocator)
		delete(tops, context.allocator)
		return false
	}
	keys, e4 := make([]Shape_Key, count, context.allocator)
	if e4 != nil {
		delete(plans, context.allocator)
		delete(tops, context.allocator)
		delete(heights, context.allocator)
		return false
	}
	bgs, e5 := make([][dynamic]rl.Background, count, context.allocator)
	if e5 != nil {
		delete(plans, context.allocator)
		delete(tops, context.allocator)
		delete(heights, context.allocator)
		delete(keys, context.allocator)
		return false
	}
	l.plans, l.tops, l.heights, l.cache_keys, l.sel_bgs = plans, tops, heights, keys, bgs
	return true
}

FONT_SIZE :: 16
LINE_HEIGHT :: 20

// layout_host shapes the Host's committed text for a pane of the given logical size. The
// returned View borrows the plan and is valid until the next call or layout_destroy.
layout_host :: proc(l: ^Layout, h: ^host.Host, width, height: i32, selection_color := rl.DEFAULT_SELECTION, scale: f32 = 1) -> (rl.View, Error) {
	if l == nil || !l.ready {
		return {}, .Layout
	}
	if width < 0 || height < 0 || math.is_nan(scale) || math.is_inf(scale) || scale <= 0 {
		return {}, .Layout
	}
	// Never answer a later hit query from a previous document after a failed
	// build, even when failure occurs before rich_layout is called.
	l.valid = false
	plans_clear(l)
	// Attaching a layout or resizing retires rows and deferred row tickets before
	// new shaping. The Host may already have geometry from another consumer.
	// Do this even when shaping subsequently fails: old-width geometry must not
	// become usable again after a partial failure.
	current_lifetime := host.lifetime(h)
	if current_lifetime == 0 {
		return {}, .Host
	}
	if !l.has_metrics || l.host_lifetime != current_lifetime || l.width != width || l.height != height || l.scale != scale {
		if host.invalidate_rows(h) != .None {
			return {}, .Host
		}
	}
	// Remember attempted metrics as well as successful ones, so reverting
	// after a failed build also retires work started for the failed size.
	l.width, l.height, l.has_metrics = width, height, true
	l.scale = scale
	l.host_lifetime = current_lifetime
	body, ok := host.text(h)
	if !ok {
		return {}, .Host
	}
	selection, selected := host.selection_bytes(h)
	if !selected {
		return {}, .Host
	}
	scroll, scroll_ok := host.scroll_top(h)
	if !scroll_ok {
		return {}, .Host
	}
	// Capture the source and metrics revision before shaping. A plan must not
	// be labeled with a newer ticket if the Host changes during the build.
	ticket, ticket_err := host.row_ticket(h)
	if ticket_err != .None {
		return {}, .Host
	}
	// Registered markers are shaped as same-length zero-width spaces so the
	// placeholder carries no ink and no text target; rich_layout clones the
	// display text into the plan, and the buffer is freed at the next build.
	if l.display != nil {
		delete(l.display, context.allocator)
		l.display = nil
	}
	shaping := body
	if elements, has_elements := host.rich_elements(h); has_elements && len(elements) > 0 {
		buf, berr := make([]u8, len(body), context.allocator)
		if berr != nil {
			return {}, .Layout
		}
		copy(buf, body)
		for el in elements {
			if el.pos + 3 <= uint(len(buf)) {
				buf[el.pos] = 0xE2
				buf[el.pos + 1] = 0x80
				buf[el.pos + 2] = 0x8B
			}
		}
		l.display = buf
		shaping = string(buf)
	}
	palette := dec.Palette{selection = selection_color}
	font, status := t_.named_font("Helvetica")
	if status != .Ok {
		return {}, .Font
	}
	options := rl.Options {
		palette    = &palette,
		inputs     = rl.Inputs{viewport = rl.IRect{0, 0, width, height}, scroll_y = scroll, wrap_width = width, wrap = true},
		font       = t_.Text_Style_Spec{size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = font},
		foreground = rl.Color{0, 0, 0, 1},
	}
	if rl.build(&l.plan, &l.work, rl.Content{text = shaping, selection = selection}, options) != .None {
		return {}, .Layout
	}
	current, current_err := host.row_ticket(h)
	if current_err != .None || current != ticket {
		return {}, .Host
	}
	l.ticket = ticket
	l.valid = true
	return rl.view(&l.plan), .None
}

// Reject plans after source replacement, row invalidation, or another row install.
// layout_host invalidates rows on viewport size and supplied scale changes.
// Callers must invalidate rows for any other shaping metric changes.
index_at_point :: proc(l: ^Layout, h: ^host.Host, x, y: f64) -> (int, bool) {
	if l == nil || !l.ready || !l.valid {
		return 0, false
	}
	// Match the Host's coordinate domain before narrowing to rich_layout's
	// f32 points. In particular, NaN or infinity must not reach its hit test.
	if _, ok := host.lattice_key(x); !ok {
		return 0, false
	}
	if _, ok := host.lattice_key(y); !ok {
		return 0, false
	}
	ticket, ticket_err := host.row_ticket(h)
	if ticket_err != .None || ticket != l.ticket {
		return 0, false
	}
	if len(l.plans) > 0 {
		scroll, scroll_ok := host.scroll_top(h)
		if !scroll_ok {
			return 0, false
		}
		doc_y := y + f64(scroll)
		line := len(l.plans) - 1
		if doc_y < l.tops[0] {
			line = 0
		} else {
			lo, hi := 0, len(l.plans)
			for lo < hi {
				mid := lo + (hi - lo) / 2
				if doc_y < l.tops[mid] {
					hi = mid
				} else {
					lo = mid + 1
				}
			}
			line = max(lo - 1, 0)
		}
		ln, lok := host.line(h, uint(line))
		if !lok {
			return 0, false
		}
		local_y := doc_y - l.tops[line]
		if local_y < 0 {
			local_y = 0
		}
		pview := rl.view(&l.plans[line])
		units, ok := rl.character_index_window(&l.plans[line], pview.inputs, {f32(x), f32(local_y)}, {})
		if !ok {
			return 0, false
		}
		return int(byte_to_units16(h, ln.range.from) + u64(units)), true
	}
	view := rl.view(&l.plan)
	// A scroll changes the window-space positions even when the source and
	// shaping ticket are unchanged. Do not query a plan for the old offset.
	scroll, scroll_ok := host.scroll_top(h)
	if !scroll_ok || scroll != view.inputs.scroll_y {
		return 0, false
	}
	units, ok := rl.character_index_window(&l.plan, view.inputs, {f32(x), f32(y)}, {})
	return int(units), ok
}
