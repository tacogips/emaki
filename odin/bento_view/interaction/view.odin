package bento_interaction

// The View owner: lifecycle, content replacement and read-only queries.
//
// Single writer, stable address, no copies of a live owner. view_init takes an explicit
// allocator. The view owns its Grid, copied UTF-8 bytes, panel and item records, layout
// banks and bounded effect storage. Inputs are borrowed for one call and copied. Snapshots
// borrow view storage until the next successful mutation or destroy; effects are borrowed
// until the next dispatch.

import "core:slice"
import "core:unicode/utf8"
import bg "../../bento_grid"

Item_Rec :: struct {
	kind:        Item_Kind,
	id:          u64,
	label:       Str,
	title:       Str,
	detail:      Str,
	description: Str,
	icon:        Icon,
	selected:    bool,
	disabled:    bool,
	compact:     bool,
	collapsed:   bool,
	removable:   bool,
	tone:        Tone,
	has_color:   bool,
	color:       Hsla,
	has_target:  bool,
	target:      u64,
	width:       f32,
	min_height:  f32,
	phase:       f32,
}

Panel_Rec :: struct {
	id:           u64,
	height:       f32,
	title:        Str,
	subtitle:     Str,
	has_subtitle: bool,
	first, count: int, // into Store.items (after the toolbar items)
}

Id_Index :: struct {
	id:    u64,
	panel: int,
}

// Store is every allocation tied to one content generation. A replacement stages a whole
// new Store, then swaps it in; a failure at any step frees only the staged one.
Store :: struct {
	bytes:    []u8,
	nbytes:   int,
	items:    []Item_Rec, // toolbar items first, then panel items
	panels:   []Panel_Rec,
	ids:      []Id_Index, // sorted by id
	ntool:    int,
	nitems:   int,
	npanels:  int,
	slots_a:  []Slot, // committed bank (content space)
	slots_b:  []Slot, // preview bank
	pl_a:     []Panel_Layout,
	pl_b:     []Panel_Layout,
	tool:     []Slot,
	order_a:  []Key, // focus order, current
	order_b:  []Key, // focus order, previous layout
}

View :: struct {
	allocator:    Allocator,
	ready:        bool,
	cap:          int,
	grid:         bg.Grid,
	grid_ready:   bool,
	store:        Store,
	theme:        Bento_Theme,
	icons:        Icon_Theme,
	custom_icons: bool, // the caller set the icon theme; do not derive it
	measurer:     Measurer,
	metrics:      View_Metrics,
	have_metrics: bool,
	suspended:    bool,
	content_rev:  u64,
	metrics_rev:  u64,
	visual_rev:   u64,
	spinner_phase: f32,

	// Layout results.
	stamp:        Layout_Stamp,
	stamp_valid:  bool,
	n_tool:       int,
	n_slots_a:    int,
	n_pl_a:       int,
	n_slots_b:    int,
	n_pl_b:       int,
	n_order_a:    int,
	n_order_b:    int,
	preview_bank: bool, // the draw bank is the preview bank
	viewport:     Rect,
	toolbar:      Rect,
	scroll:       f32,
	max_scroll:   f32,
	content_h:    f32,
	narrow:       bool,
	grid_rev_seen: u64,

	// Interaction state.
	focus:        Key,
	has_focus:    bool,
	focus_visible: bool,
	hover:        Key,
	has_hover:    bool,
	ptr:          [2]f32,
	has_ptr:      bool,
	tooltip_on:   bool,
	capture:      Capture,
	capture_seq:  u64,

	// Effects of the current dispatch.
	effects:      [MAX_EFFECTS]Effect,
	n_effects:    int,
	last_grid:    bg.Status,
	last_changed: bool,
	dirty:        bool, // the visible output changed since the last observe
	effect_overflow: bool,
	begin_rev:    u64, // visual_rev at the start of the current dispatch

	stats:        Stats,
}

MAX_TEXT_BYTES :: 1 << 20
MAX_ITEMS_PER_SCOPE :: 1 << 16

// ---------------------------------------------------------------------------
// Lifecycle

// view_init prepares a zero View. On failure nothing stays allocated.
view_init :: proc(v: ^View, cfg: Config, allocator: Allocator) -> Status {
	if v == nil || v.ready {
		return .Bad_Argument
	}
	if cfg.max_panels <= 0 || cfg.max_panels > bg.MAX_IDS || allocator.procedure == nil {
		return .Bad_Argument
	}
	v^ = {}
	v.allocator = allocator
	v.cap = cfg.max_panels
	if st := bg.grid_init(&v.grid, bg.Config{ids = cfg.max_panels, counter_limit = cfg.counter_limit}, allocator); st != .Ok {
		v^ = {}
		return .Capacity
	}
	v.grid_ready = true
	v.theme = theme_default()
	v.icons = icon_theme_from_bento(v.theme)
	v.metrics = View_Metrics {
		width            = 0,
		height           = 0,
		scale            = 1,
		margin           = DEFAULT_MARGIN,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 8,
	}
	v.suspended = true
	v.ready = true
	return .Ok
}

// view_destroy releases everything in reverse acquisition order with the original
// allocator, including a partial init. It destroys the grid exactly once and zeroes the
// owner. Safe on a zero or already destroyed View.
view_destroy :: proc(v: ^View) {
	if v == nil {
		return
	}
	alloc := v.allocator
	store_free(&v.store, alloc)
	if v.grid_ready {
		bg.grid_destroy(&v.grid, alloc)
	}
	v^ = {}
}

@(private)
store_free :: proc(s: ^Store, a: Allocator) {
	delete(s.order_b, a)
	delete(s.order_a, a)
	delete(s.tool, a)
	delete(s.pl_b, a)
	delete(s.pl_a, a)
	delete(s.slots_b, a)
	delete(s.slots_a, a)
	delete(s.ids, a)
	delete(s.panels, a)
	delete(s.items, a)
	delete(s.bytes, a)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Theme, measurer, phase

view_set_theme :: proc(v: ^View, t: Bento_Theme) -> Status {
	if v == nil || !v.ready {
		return .Not_Ready
	}
	if !theme_valid(t) {
		return .Invalid_Input
	}
	v.theme = t
	if !v.custom_icons {
		v.icons = icon_theme_from_bento(t)
	}
	v.content_rev += 1
	v.dirty = true
	return .Ok
}

// view_set_icon_theme installs an independent ten-token IconTheme.
view_set_icon_theme :: proc(v: ^View, t: Icon_Theme) -> Status {
	if v == nil || !v.ready {
		return .Not_Ready
	}
	v.icons = t
	v.custom_icons = true
	v.visual_rev += 1
	v.dirty = true
	return .Ok
}

@(private)
theme_valid :: proc(t: Bento_Theme) -> bool {
	g :: proc(x: f32) -> bool {
		return x == x && x - x == 0
	}
	if !(g(t.card_radius) && g(t.tile_radius) && g(t.card_padding)) {
		return false
	}
	return t.card_radius >= 0 && t.tile_radius >= 0 && t.card_padding >= 0
}

view_theme :: proc(v: ^View) -> Bento_Theme {
	return v.theme
}

// view_set_measurer installs the shaped-text measurer. A change invalidates layout.
view_set_measurer :: proc(v: ^View, m: Measurer) {
	v.measurer = m
	v.content_rev += 1
	v.dirty = true
}

// view_invalidate marks layout stale (for example after a native measurement failure).
view_invalidate :: proc(v: ^View) {
	v.content_rev += 1
	v.dirty = true
}

// view_set_phase sets the global spinner phase. Visual only: no relayout.
view_set_phase :: proc(v: ^View, phase: f32) -> Status {
	if v == nil || !v.ready {
		return .Not_Ready
	}
	if !finite_f(phase) {
		return .Invalid_Input
	}
	if v.spinner_phase != phase {
		v.spinner_phase = phase
		v.visual_rev += 1
		v.dirty = true
	}
	return .Ok
}

// ---------------------------------------------------------------------------
// Content

@(private)
valid_text :: proc(s: string) -> bool {
	return len(s) <= MAX_TEXT_BYTES && utf8.valid_string(s)
}

@(private)
item_valid :: proc(it: Item) -> bool {
	if !valid_text(it.label) || !valid_text(it.title) || !valid_text(it.detail) || !valid_text(it.description) {
		return false
	}
	if !finite_f(it.width) || !finite_f(it.min_height) || !finite_f(it.phase) || it.width < 0 || it.min_height < 0 {
		return false
	}
	if it.has_color && !(finite_f(it.color.h) && finite_f(it.color.s) && finite_f(it.color.l) && finite_f(it.color.a)) {
		return false
	}
	#partial switch it.kind {
	case .Icon_Button, .Icon_Label_Button, .Icon_Glyph:
		if !icon_is_valid(it.icon) {
			return false
		}
	case .Badge:
		if it.icon != .None && !icon_is_valid(it.icon) {
			return false
		}
	}
	return true
}

// Counts the slots one item can produce.
@(private)
item_slot_count :: proc(k: Item_Kind) -> int {
	if k == .Chip {
		return 2
	}
	return 1
}

// check_scope rejects duplicate ids among the items of one scope without allocating:
// ids are copied into `scratch` and sorted.
@(private)
check_scope :: proc(items: []Item, scratch: []u64) -> bool {
	for it, i in items {
		scratch[i] = it.id
	}
	s := scratch[:len(items)]
	slice.sort(s)
	for i in 1 ..< len(s) {
		if s[i] == s[i - 1] {
			return false
		}
	}
	return true
}

// view_load replaces the whole content, including the saved arrangement and hidden set,
// through one atomic grid_load. view_update replaces text, controls and metrics inputs of
// the same catalog (same ids, order and heights) without touching the grid at all.
view_load :: proc(v: ^View, c: Content) -> Result {
	return replace_content(v, c, true)
}

view_update :: proc(v: ^View, c: Content) -> Result {
	return replace_content(v, c, false)
}

@(private)
fail :: proc(v: ^View, st: Status) -> Result {
	return Result{status = st, grid = v.last_grid}
}

@(private)
replace_content :: proc(v: ^View, c: Content, load: bool) -> Result {
	if v == nil || !v.ready {
		return Result{status = .Not_Ready}
	}
	begin_dispatch(v)
	n := len(c.panels)
	if n > v.cap {
		return fail(v, .Capacity)
	}
	if !load {
		// The catalog must be identical: the grid is not touched.
		st := &v.store
		if n != st.npanels {
			return fail(v, .Invalid_Input)
		}
		for p, i in c.panels {
			if st.panels[i].id != p.id || st.panels[i].height != p.height {
				return fail(v, .Invalid_Input)
			}
		}
	}
	if len(c.toolbar) > MAX_ITEMS_PER_SCOPE {
		return fail(v, .Capacity)
	}

	// Preflight everything before allocating.
	max_scope := len(c.toolbar)
	total_items := len(c.toolbar)
	total_bytes := 0
	slots_cap := 0
	for it in c.toolbar {
		if !item_valid(it) {
			return fail(v, .Invalid_Input)
		}
		total_bytes += len(it.label) + len(it.title) + len(it.detail) + len(it.description)
		slots_cap += item_slot_count(it.kind)
	}
	for p in c.panels {
		if !(finite_f(p.height) && p.height > 0) || !valid_text(p.title) || !valid_text(p.subtitle) || len(p.items) > MAX_ITEMS_PER_SCOPE {
			return fail(v, .Invalid_Input)
		}
		if p.has_subtitle == false && len(p.subtitle) > 0 {
			return fail(v, .Invalid_Input)
		}
		max_scope = max(max_scope, len(p.items))
		total_items += len(p.items)
		total_bytes += len(p.title) + len(p.subtitle)
		slots_cap += 3 // grip, hide, header
		for it in p.items {
			if !item_valid(it) {
				return fail(v, .Invalid_Input)
			}
			total_bytes += len(it.label) + len(it.title) + len(it.detail) + len(it.description)
			slots_cap += item_slot_count(it.kind)
		}
	}
	if total_bytes > (1 << 31) || total_items > (1 << 26) || slots_cap > (1 << 26) {
		return fail(v, .Capacity)
	}

	a := v.allocator
	failed := false
	// Duplicate-key scratch, freed before returning.
	scratch := alloc_slice(u64, max(max_scope, 1), a, &failed)
	defer delete(scratch, a)
	if failed {
		return fail(v, .Allocation_Failed)
	}
	if !check_scope(c.toolbar, scratch) {
		return fail(v, .Duplicate_Key)
	}
	for p in c.panels {
		if !check_scope(p.items, scratch) {
			return fail(v, .Duplicate_Key)
		}
	}

	// Stage the new Store and a bg.Item list.
	ns: Store
	ns.bytes = alloc_slice(u8, total_bytes, a, &failed)
	ns.items = alloc_slice(Item_Rec, total_items, a, &failed)
	ns.panels = alloc_slice(Panel_Rec, n, a, &failed)
	ns.ids = alloc_slice(Id_Index, n, a, &failed)
	ns.slots_a = alloc_slice(Slot, slots_cap, a, &failed)
	ns.slots_b = alloc_slice(Slot, slots_cap, a, &failed)
	ns.pl_a = alloc_slice(Panel_Layout, n, a, &failed)
	ns.pl_b = alloc_slice(Panel_Layout, n, a, &failed)
	tool_cap := 0
	for it in c.toolbar {
		tool_cap += item_slot_count(it.kind)
	}
	ns.tool = alloc_slice(Slot, tool_cap, a, &failed)
	// Focus repair searches the complete old order, including removed trailing
	// controls. Size for the live count, not the previous allocation high-water mark.
	order_cap := max(slots_cap + 1, v.n_order_a)
	ns.order_a = alloc_slice(Key, order_cap, a, &failed)
	ns.order_b = alloc_slice(Key, order_cap, a, &failed)
	gitems := alloc_slice(bg.Item, n, a, &failed)
	defer delete(gitems, a)
	if failed {
		store_free(&ns, a)
		return fail(v, .Allocation_Failed)
	}

	// Copy.
	ns.ntool = len(c.toolbar)
	ns.nitems = total_items
	ns.npanels = n
	for it, i in c.toolbar {
		ns.items[i] = item_rec(&ns, it)
	}
	next := len(c.toolbar)
	for p, i in c.panels {
		ns.panels[i] = Panel_Rec {
			id           = p.id,
			height       = p.height,
			title        = put_str(&ns, p.title),
			subtitle     = put_str(&ns, p.subtitle),
			has_subtitle = p.has_subtitle,
			first        = next,
			count        = len(p.items),
		}
		for it in p.items {
			ns.items[next] = item_rec(&ns, it)
			next += 1
		}
		ns.ids[i] = Id_Index{p.id, i}
		gitems[i] = bg.Item{id = p.id, height = p.height}
	}
	slice.sort_by(ns.ids, proc(a, b: Id_Index) -> bool {return a.id < b.id})
	for i in 1 ..< n {
		if ns.ids[i].id == ns.ids[i - 1].id {
			store_free(&ns, a)
			return fail(v, .Duplicate_Key)
		}
	}

	// The one fallible grid edit. Everything after it is infallible.
	out: bg.Outcome
	if load {
		out = bg.grid_load(&v.grid, gitems, c.rows, c.hidden)
		v.last_grid = out.status
		v.last_changed = out.changed
		v.stats.grid_calls += 1
		if out.status != .Ok {
			store_free(&ns, a)
			return Result{status = .Grid_Failed, grid = out.status}
		}
	}

	old := v.store
	// Carry the previous focus order across the swap so focus repair can find the next or
	// previous surviving key. relayout copies order_a to order_b before rebuilding.
	n_keep := v.n_order_a
	copy(ns.order_a[:n_keep], old.order_a[:n_keep])
	v.store = ns
	store_free(&old, a)
	v.n_tool = 0
	v.n_slots_a, v.n_pl_a, v.n_slots_b, v.n_pl_b, v.n_order_a, v.n_order_b = 0, 0, 0, 0, n_keep, 0
	v.content_rev += 1
	v.stamp_valid = false
	mark(v)
	// Publish geometry now so focus repair and capture reconciliation report through this
	// result. A layout failure leaves stamp_valid false: hits stay blocked and the next
	// entry retries.
	ensure_layout(v)
	r := finish(v, true)
	r.changed = out.changed
	return r
}

@(private)
alloc_slice :: proc($T: typeid, n: int, a: Allocator, failed: ^bool) -> []T {
	if failed^ {
		return nil
	}
	s, err := make([]T, n, a)
	if err != nil {
		failed^ = true
		return nil
	}
	return s
}

@(private)
put_str :: proc(s: ^Store, text: string) -> Str {
	if len(text) == 0 {
		return Str{}
	}
	off := s.nbytes
	copy(s.bytes[off:], text)
	s.nbytes += len(text)
	return Str{u32(off), u32(len(text))}
}

@(private)
item_rec :: proc(s: ^Store, it: Item) -> Item_Rec {
	return Item_Rec {
		kind        = it.kind,
		id          = it.id,
		label       = put_str(s, it.label),
		title       = put_str(s, it.title),
		detail      = put_str(s, it.detail),
		description = put_str(s, it.description),
		icon        = it.icon,
		selected    = it.selected,
		disabled    = it.disabled,
		compact     = it.compact,
		collapsed   = it.collapsed,
		removable   = it.removable,
		tone        = it.tone,
		has_color   = it.has_color,
		color       = it.color,
		has_target  = it.has_target,
		target      = it.target,
		width       = it.width,
		min_height  = it.min_height,
		phase       = it.phase,
	}
}

// view_str resolves stored text. The slice borrows view storage until the next mutation.
view_str :: proc(v: ^View, s: Str) -> string {
	if s.len == 0 {
		return ""
	}
	return string(v.store.bytes[s.off:s.off + s.len])
}

// view_item returns a pointer to one stored item record (borrowed like a snapshot).
view_item :: proc(v: ^View, idx: i32) -> ^Item_Rec {
	if idx < 0 || int(idx) >= v.store.nitems {
		return nil
	}
	return &v.store.items[idx]
}

view_panel_count :: proc(v: ^View) -> int {
	return v.store.npanels
}

// view_panel_id is the id of the panel at catalog index i.
view_panel_id :: proc(v: ^View, i: int) -> (id: u64, ok: bool) {
	if i < 0 || i >= v.store.npanels {
		return 0, false
	}
	return v.store.panels[i].id, true
}

// view_panel_title is the stored title of the panel at catalog index i.
view_panel_title :: proc(v: ^View, i: int) -> string {
	if i < 0 || i >= v.store.npanels {
		return ""
	}
	return view_str(v, v.store.panels[i].title)
}

// view_panel_title_by_id is the stored title of the panel with the given key ("" if absent).
view_panel_title_by_id :: proc(v: ^View, id: u64) -> string {
	i, ok := panel_index(v, id)
	if !ok {
		return ""
	}
	return view_panel_title(v, i)
}

@(private)
panel_index :: proc(v: ^View, id: u64) -> (idx: int, ok: bool) {
	ids := v.store.ids[:v.store.npanels]
	lo, hi := 0, len(ids)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		e := ids[mid].id
		if e == id {
			return ids[mid].panel, true
		}
		if e < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return -1, false
}

// ---------------------------------------------------------------------------
// Grid pass-through queries. The view never reads grid storage directly.

view_grid :: proc(v: ^View) -> ^bg.Grid {
	return &v.grid
}

view_revision :: proc(v: ^View) -> u64 {
	return bg.grid_revision(&v.grid)
}

view_visibility :: proc(v: ^View, id: u64) -> (visible: bool, known: bool) {
	return bg.grid_visibility(&v.grid, id)
}

view_capture :: proc(v: ^View) -> Capture {
	return v.capture
}

view_focus :: proc(v: ^View) -> (key: Key, ok: bool) {
	return v.focus, v.has_focus
}

view_hover :: proc(v: ^View) -> (key: Key, ok: bool) {
	return v.hover, v.has_hover
}

view_scroll :: proc(v: ^View) -> (offset, max_offset: f32) {
	return v.scroll, v.max_scroll
}

view_stats :: proc(v: ^View) -> Stats {
	return v.stats
}

view_dirty :: proc(v: ^View) -> bool {
	return v.dirty
}

view_take_dirty :: proc(v: ^View) -> bool {
	d := v.dirty
	v.dirty = false
	return d
}

// view_catalog_ids copies the all-items order (hidden included) into out.
view_all_items :: proc(v: ^View, out: []u64) -> (n: int, st: bg.Status) {
	return bg.grid_all_items(&v.grid, out)
}
