// Package emaki_bento_grid is the headless layout and interaction core of a
// draggable one/two column "bento" grid. It owns ordering, visibility, drop
// projection, logical geometry, hit testing and the drag session. It draws
// nothing and imports only base/core. See design.md and implementation.md.
//
// Ownership. grid_init allocates every slice the grid will ever use from the
// allocator it is given, sized from Config.ids. Nothing else allocates: edits,
// drag moves, queries and frame production work in that storage. grid_destroy
// releases it with the same allocator. Slices returned by grid_view stay valid
// until the next successful mutation or grid_destroy. Inputs are borrowed for
// the call and copied.
//
// Atomicity. Every mutation builds its result in staging storage, validates it
// and only then swaps it in. A rejected call leaves rows, catalog, hidden
// flags, geometry, counters and session exactly as they were.
package emaki_bento_grid

import "core:mem"

#assert(size_of(int) == 8, "bento_grid assumes 64-bit int")

// Largest supported catalog. Keeps every offset computation far from overflow.
MAX_IDS :: 1 << 24

Status :: enum u8 {
	Ok,
	Invalid_Input,
	Capacity,
	Unknown_Id,
	Hidden_Id,
	Same_Id,
	Stale_Revision,
	Stale_Token,
	Busy,
	Idle,
	Wrong_Mode,
	No_Target,
	Not_Hit,
	Exhausted,
	Invalid_Geometry,
}

// Outcome separates failure, successful no-op and successful change.
Outcome :: struct {
	status:  Status,
	changed: bool,
}

Placement_Kind :: enum u8 {
	Before_Row_Of,
	After_Row_Of,
	Left_Of,
	Right_Of,
}

Placement :: struct {
	kind:   Placement_Kind,
	anchor: u64,
}

Direction :: enum u8 {
	Up,
	Down,
	Left,
	Right,
}

Modality :: enum u8 {
	Pointer,
	Keyboard,
}

// Item is one catalog entry: an opaque stable id and its card height in
// logical units.
Item :: struct {
	id:     u64,
	height: f32,
}

// Raw_Rows is an untrusted saved arrangement. Row k holds
// ids[ends[k-1]:ends[k]] (ends[-1] is 0). Rows may be empty, wide, duplicated
// or mention unknown ids; grid_load normalizes them.
Raw_Rows :: struct {
	ids:  []u64,
	ends: []int,
}

Rect :: struct {
	x, y, w, h: f32,
}

// Metrics are logical units, x right and y down. Width is the content width.
Metrics :: struct {
	x, y:             f32,
	width:            f32,
	min_column_width: f32,
	column_gap:       f32,
	row_gap:          f32,
	force_single:     bool,
}

DEFAULT_METRICS :: Metrics {
	width            = 1,
	min_column_width = 1,
}

Config :: struct {
	ids:           int, // maximum distinct ids
	counter_limit: u64, // revision and token ceiling; 0 means max(u64)
}

Cell :: struct {
	id:          u64,
	rect:        Rect,
	row:         int, // visual row index
	logical_row: int, // index into the logical rows
	placeholder: bool,
}

Visual_Row :: struct {
	rect:        Rect, // full content width, includes the gutter
	first:       int,
	count:       int,
	logical_row: int,
}

Frame :: struct {
	cells:  []Cell,
	vrows:  []Visual_Row,
	ncells: int,
	nvrows: int,
	height: f32,
	narrow: bool,
}

Index_Entry :: struct {
	id:   u64,
	slot: int,
}

// Bank is one complete copy of the logical state, in dense slots.
Bank :: struct {
	n:      int,
	nrows:  int,
	ids:    []u64, // slot -> id, catalog order
	height: []f32,
	hidden: []bool,
	index:  []Index_Entry, // sorted by id
	order:  []int, // flattened slots, rows concatenated
	lens:   []u8, // row lengths (1 or 2)
}

Session :: struct {
	active:     bool,
	modality:   Modality,
	dragged:    u64,
	slot:       int,
	token:      u64,
	revision:   u64,
	has_target: bool,
	target:     Placement,
	grab:       [2]f32,
	size:       [2]f32,
	point:      [2]f32,
}

Grid :: struct {
	cap:          int,
	limit:        u64,
	revision:     u64,
	tokens:       u64, // tokens issued so far
	metrics:      Metrics,
	live:         Bank,
	stage:        Bank,
	frame:        Frame, // committed frame: the hit frame
	frame_stage:  Frame,
	preview:      Frame,
	work_order:   []int,
	work_lens:    []u8,
	seen:         []bool,
	session:      Session,
}

// ---------------------------------------------------------------------------
// Small helpers

@(private)
finite :: proc "contextless" (x: f32) -> bool {
	return x == x && x - x == 0
}

@(private)
take :: proc($T: typeid, n: int, a: mem.Allocator, failed: ^bool) -> []T {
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
bank_alloc :: proc(b: ^Bank, n: int, a: mem.Allocator, failed: ^bool) {
	b.ids = take(u64, n, a, failed)
	b.height = take(f32, n, a, failed)
	b.hidden = take(bool, n, a, failed)
	b.index = take(Index_Entry, n, a, failed)
	b.order = take(int, n, a, failed)
	b.lens = take(u8, n, a, failed)
}

@(private)
bank_free :: proc(b: ^Bank, a: mem.Allocator) {
	delete(b.ids, a)
	delete(b.height, a)
	delete(b.hidden, a)
	delete(b.index, a)
	delete(b.order, a)
	delete(b.lens, a)
	b^ = {}
}

@(private)
frame_alloc :: proc(f: ^Frame, n: int, a: mem.Allocator, failed: ^bool) {
	f.cells = take(Cell, n, a, failed)
	f.vrows = take(Visual_Row, n, a, failed)
}

@(private)
frame_free :: proc(f: ^Frame, a: mem.Allocator) {
	delete(f.cells, a)
	delete(f.vrows, a)
	f^ = {}
}

// grid_init sizes all storage once. On failure nothing stays allocated.
grid_init :: proc(g: ^Grid, cfg: Config, allocator := context.allocator) -> Status {
	g^ = {}
	if cfg.ids < 0 || cfg.ids > MAX_IDS {
		return .Capacity
	}
	n := cfg.ids
	failed := false
	bank_alloc(&g.live, n, allocator, &failed)
	bank_alloc(&g.stage, n, allocator, &failed)
	frame_alloc(&g.frame, n, allocator, &failed)
	frame_alloc(&g.frame_stage, n, allocator, &failed)
	frame_alloc(&g.preview, n, allocator, &failed)
	g.work_order = take(int, n, allocator, &failed)
	g.work_lens = take(u8, n, allocator, &failed)
	g.seen = take(bool, n, allocator, &failed)
	if failed {
		grid_destroy(g, allocator)
		return .Capacity
	}
	g.cap = n
	g.limit = cfg.counter_limit if cfg.counter_limit != 0 else max(u64)
	g.metrics = DEFAULT_METRICS
	g.frame.narrow = is_narrow(g.metrics)
	return .Ok
}

// grid_destroy releases storage with the allocator given to grid_init.
grid_destroy :: proc(g: ^Grid, allocator := context.allocator) {
	bank_free(&g.live, allocator)
	bank_free(&g.stage, allocator)
	frame_free(&g.frame, allocator)
	frame_free(&g.frame_stage, allocator)
	frame_free(&g.preview, allocator)
	delete(g.work_order, allocator)
	delete(g.work_lens, allocator)
	delete(g.seen, allocator)
	g^ = {}
}

@(private)
bank_copy :: proc(dst, src: ^Bank) {
	n := src.n
	copy(dst.ids[:n], src.ids[:n])
	copy(dst.height[:n], src.height[:n])
	copy(dst.hidden[:n], src.hidden[:n])
	copy(dst.index[:n], src.index[:n])
	copy(dst.order[:n], src.order[:n])
	copy(dst.lens[:src.nrows], src.lens[:src.nrows])
	dst.n = n
	dst.nrows = src.nrows
}

@(private)
bank_equal :: proc(a, b: ^Bank) -> bool {
	if a.n != b.n || a.nrows != b.nrows {
		return false
	}
	for i in 0 ..< a.n {
		if a.ids[i] != b.ids[i] || a.height[i] != b.height[i] || a.hidden[i] != b.hidden[i] || a.order[i] != b.order[i] {
			return false
		}
	}
	for r in 0 ..< a.nrows {
		if a.lens[r] != b.lens[r] {
			return false
		}
	}
	return true
}

@(private)
rows_equal :: proc(a: ^Bank, order: []int, lens: []u8, nrows: int) -> bool {
	if a.nrows != nrows {
		return false
	}
	for i in 0 ..< a.n {
		if a.order[i] != order[i] {
			return false
		}
	}
	for r in 0 ..< nrows {
		if a.lens[r] != lens[r] {
			return false
		}
	}
	return true
}

// bank_find binary searches the sorted index. pos is the match or the
// insertion point.
@(private)
bank_find :: proc(b: ^Bank, id: u64) -> (pos: int, found: bool) {
	lo, hi := 0, b.n
	for lo < hi {
		mid := lo + (hi - lo) / 2
		e := b.index[mid].id
		if e == id {
			return mid, true
		}
		if e < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, false
}

@(private)
bank_slot :: proc(b: ^Bank, id: u64) -> (slot: int, ok: bool) {
	pos, found := bank_find(b, id)
	if !found {
		return -1, false
	}
	return b.index[pos].slot, true
}

@(private)
can_bump :: proc(g: ^Grid) -> bool {
	return g.revision < g.limit
}

// publish_bank swaps in the staged bank and frame. Callers have validated
// everything and checked can_bump, so this cannot fail.
@(private)
publish_bank :: proc(g: ^Grid) {
	g.live, g.stage = g.stage, g.live
	g.frame, g.frame_stage = g.frame_stage, g.frame
	g.revision += 1
	g.session = {}
}

// ---------------------------------------------------------------------------
// Row writer used by normalization and projection.

@(private)
Row_Writer :: struct {
	order: []int,
	lens:  []u8,
	m:     int,
	nrows: int,
}

@(private)
writer_push :: proc(w: ^Row_Writer, slots: []int) {
	for s in slots {
		w.order[w.m] = s
		w.m += 1
	}
	w.lens[w.nrows] = u8(len(slots))
	w.nrows += 1
}

// ---------------------------------------------------------------------------
// Normalizing import

// grid_load replaces the catalog, hidden set and arrangement from untrusted
// input and normalizes it: the catalog keeps first occurrences, hidden ids are
// intersected with it, saved rows keep the first global occurrence of each
// known id and are chunked into pairs plus a trailing single, empty rows are
// dropped, and unseen catalog members are appended as singles. It is the only
// operation that changes membership. Item heights must be finite and positive.
// An identical result is a successful no-op.
grid_load :: proc(g: ^Grid, items: []Item, raw: Raw_Rows, hidden: []u64) -> Outcome {
	// Validate the borrowed spans before touching anything.
	prev := 0
	for e in raw.ends {
		if e < prev || e > len(raw.ids) {
			return {.Invalid_Input, false}
		}
		prev = e
	}
	if len(raw.ends) == 0 {
		if len(raw.ids) != 0 {
			return {.Invalid_Input, false}
		}
	} else if prev != len(raw.ids) {
		return {.Invalid_Input, false}
	}
	for it in items {
		if !finite(it.height) || it.height <= 0 {
			return {.Invalid_Input, false}
		}
	}

	st := &g.stage
	st.n = 0
	st.nrows = 0
	for it in items {
		pos, found := bank_find(st, it.id)
		if found {
			continue
		}
		if st.n == g.cap {
			return {.Capacity, false}
		}
		// Insert into the sorted index.
		j := st.n
		for j > pos {
			st.index[j] = st.index[j - 1]
			j -= 1
		}
		st.index[pos] = Index_Entry{it.id, st.n}
		st.ids[st.n] = it.id
		st.height[st.n] = it.height
		st.hidden[st.n] = false
		st.n += 1
	}
	n := st.n
	for i in 0 ..< n {
		g.seen[i] = false
	}
	for id in hidden {
		if slot, ok := bank_slot(st, id); ok {
			st.hidden[slot] = true
		}
	}

	w := Row_Writer {
		order = st.order,
		lens  = st.lens,
	}
	start := 0
	for e in raw.ends {
		pend: [2]int
		np := 0
		for k in start ..< e {
			slot, ok := bank_slot(st, raw.ids[k])
			if !ok || g.seen[slot] {
				continue
			}
			g.seen[slot] = true
			pend[np] = slot
			np += 1
			if np == 2 {
				writer_push(&w, pend[:2])
				np = 0
			}
		}
		if np == 1 {
			writer_push(&w, pend[:1])
		}
		start = e
	}
	for i in 0 ..< n {
		if !g.seen[i] {
			s := [1]int{i}
			writer_push(&w, s[:])
		}
	}
	st.nrows = w.nrows

	if !build_frame(&g.frame_stage, st, st.order, st.lens, st.nrows, g.metrics, -1) {
		return {.Invalid_Geometry, false}
	}
	if bank_equal(&g.live, st) {
		return {.Ok, false}
	}
	if !can_bump(g) {
		return {.Exhausted, false}
	}
	publish_bank(g)
	return {.Ok, true}
}

// ---------------------------------------------------------------------------
// Queries

// grid_revision is the generation of the committed frame.
grid_revision :: proc(g: ^Grid) -> u64 {
	return g.revision
}

grid_len :: proc(g: ^Grid) -> int {
	return g.live.n
}

// grid_visibility distinguishes an unknown id from a visible one.
grid_visibility :: proc(g: ^Grid, id: u64) -> (visible: bool, known: bool) {
	slot, ok := bank_slot(&g.live, id)
	if !ok {
		return false, false
	}
	return !g.live.hidden[slot], true
}

// export_rows copies rows as ids plus row lengths. With only_visible the
// hidden members and emptied rows are filtered. Sizes are checked first so a
// short buffer writes nothing.
@(private)
export_rows :: proc(b: ^Bank, order: []int, lens: []u8, nrows: int, only_visible: bool, ids_out: []u64, lens_out: []u8) -> (nids: int, nr: int, status: Status) {
	cnt_ids, cnt_rows := 0, 0
	pos := 0
	for r in 0 ..< nrows {
		l := int(lens[r])
		c := 0
		for k in 0 ..< l {
			if !only_visible || !b.hidden[order[pos + k]] {
				c += 1
			}
		}
		pos += l
		if c > 0 {
			cnt_ids += c
			cnt_rows += 1
		}
	}
	if len(ids_out) < cnt_ids || len(lens_out) < cnt_rows {
		return 0, 0, .Capacity
	}
	pos = 0
	wi, wr := 0, 0
	for r in 0 ..< nrows {
		l := int(lens[r])
		c := 0
		for k in 0 ..< l {
			s := order[pos + k]
			if !only_visible || !b.hidden[s] {
				ids_out[wi] = b.ids[s]
				wi += 1
				c += 1
			}
		}
		pos += l
		if c > 0 {
			lens_out[wr] = u8(c)
			wr += 1
		}
	}
	return cnt_ids, cnt_rows, .Ok
}

// grid_all_items flattens every id, hidden ones included, in row order.
grid_all_items :: proc(g: ^Grid, out: []u64) -> (n: int, status: Status) {
	b := &g.live
	if len(out) < b.n {
		return 0, .Capacity
	}
	for i in 0 ..< b.n {
		out[i] = b.ids[b.order[i]]
	}
	return b.n, .Ok
}

// grid_rows copies the full logical arrangement, hidden members included.
grid_rows :: proc(g: ^Grid, ids_out: []u64, lens_out: []u8) -> (nids: int, nrows: int, status: Status) {
	b := &g.live
	return export_rows(b, b.order, b.lens, b.nrows, false, ids_out, lens_out)
}

// grid_visible_rows copies the displayed rows: hidden members and emptied
// rows are filtered, and nothing is merged.
grid_visible_rows :: proc(g: ^Grid, ids_out: []u64, lens_out: []u8) -> (nids: int, nrows: int, status: Status) {
	b := &g.live
	return export_rows(b, b.order, b.lens, b.nrows, true, ids_out, lens_out)
}

// ---------------------------------------------------------------------------
// Visibility

@(private)
check_revision :: proc(g: ^Grid, expected: u64) -> Status {
	if expected != g.revision {
		return .Stale_Revision
	}
	return .Ok
}

// grid_set_visible changes only the hidden set. Unknown ids are rejected.
grid_set_visible :: proc(g: ^Grid, expected: u64, id: u64, visible: bool) -> Outcome {
	if s := check_revision(g, expected); s != .Ok {
		return {s, false}
	}
	slot, ok := bank_slot(&g.live, id)
	if !ok {
		return {.Unknown_Id, false}
	}
	if g.live.hidden[slot] == !visible {
		return {.Ok, false}
	}
	bank_copy(&g.stage, &g.live)
	g.stage.hidden[slot] = !visible
	st := &g.stage
	if !build_frame(&g.frame_stage, st, st.order, st.lens, st.nrows, g.metrics, -1) {
		return {.Invalid_Geometry, false}
	}
	if !can_bump(g) {
		return {.Exhausted, false}
	}
	publish_bank(g)
	return {.Ok, true}
}

grid_toggle_visible :: proc(g: ^Grid, expected: u64, id: u64) -> Outcome {
	visible, known := grid_visibility(g, id)
	if !known {
		if s := check_revision(g, expected); s != .Ok {
			return {s, false}
		}
		return {.Unknown_Id, false}
	}
	return grid_set_visible(g, expected, id, !visible)
}

// ---------------------------------------------------------------------------
// Drop projection

// project_rows applies the drop table once. d and a are distinct slots that
// both occur in src. d is removed (emptied rows shed), the row holding a is
// located after removal, and the replacement for kind is spliced in:
//
//   kind     B = [a]    B has two ids
//   before   [d],[a]    [d],B
//   after    [a],[d]    B,[d]
//   left     [d,a]      [d],B
//   right    [a,d]      B,[d]
//
// out_order and out_lens need room for src.n and src.n entries.
@(private)
project_rows :: proc(src: ^Bank, d, a: int, kind: Placement_Kind, out_order: []int, out_lens: []u8) -> int {
	w := Row_Writer {
		order = out_order,
		lens  = out_lens,
	}
	pos := 0
	for r in 0 ..< src.nrows {
		l := int(src.lens[r])
		f: [2]int
		fl := 0
		has_a := false
		for k in 0 ..< l {
			s := src.order[pos + k]
			if s == d {
				continue
			}
			if s == a {
				has_a = true
			}
			f[fl] = s
			fl += 1
		}
		pos += l
		if fl == 0 {
			continue
		}
		if !has_a {
			writer_push(&w, f[:fl])
			continue
		}
		one := [1]int{d}
		switch kind {
		case .Before_Row_Of:
			writer_push(&w, one[:])
			writer_push(&w, f[:fl])
		case .After_Row_Of:
			writer_push(&w, f[:fl])
			writer_push(&w, one[:])
		case .Left_Of:
			if fl == 1 {
				pair := [2]int{d, f[0]}
				writer_push(&w, pair[:])
			} else {
				writer_push(&w, one[:])
				writer_push(&w, f[:fl])
			}
		case .Right_Of:
			if fl == 1 {
				pair := [2]int{f[0], d}
				writer_push(&w, pair[:])
			} else {
				writer_push(&w, f[:fl])
				writer_push(&w, one[:])
			}
		}
	}
	return w.nrows
}

// validate_drop resolves and checks both endpoints. Precedence: unknown, same,
// hidden.
@(private)
validate_drop :: proc(b: ^Bank, dragged: u64, p: Placement) -> (d: int, a: int, status: Status) {
	ds, dok := bank_slot(b, dragged)
	as, aok := bank_slot(b, p.anchor)
	if !dok || !aok {
		return -1, -1, .Unknown_Id
	}
	if ds == as {
		return -1, -1, .Same_Id
	}
	if b.hidden[ds] || b.hidden[as] {
		return -1, -1, .Hidden_Id
	}
	return ds, as, .Ok
}

// grid_preview_rows writes the arrangement a drop would produce into caller
// buffers, hidden members included, without changing the grid.
grid_preview_rows :: proc(g: ^Grid, dragged: u64, p: Placement, ids_out: []u64, lens_out: []u8) -> (nids: int, nrows: int, status: Status) {
	d, a, s := validate_drop(&g.live, dragged, p)
	if s != .Ok {
		return 0, 0, s
	}
	nr := project_rows(&g.live, d, a, p.kind, g.work_order, g.work_lens)
	return export_rows(&g.live, g.work_order, g.work_lens, nr, false, ids_out, lens_out)
}

// grid_drop commits a drop. It rejects missing, identical and hidden
// endpoints instead of repairing them. An arrangement that does not change is
// a successful no-op and keeps any session.
grid_drop :: proc(g: ^Grid, expected: u64, dragged: u64, p: Placement) -> Outcome {
	if s := check_revision(g, expected); s != .Ok {
		return {s, false}
	}
	d, a, s := validate_drop(&g.live, dragged, p)
	if s != .Ok {
		return {s, false}
	}
	return apply_drop(g, d, a, p.kind)
}

// apply_drop is the shared commit: project once into staging, compare, swap.
@(private)
apply_drop :: proc(g: ^Grid, d, a: int, kind: Placement_Kind) -> Outcome {
	nr := project_rows(&g.live, d, a, kind, g.work_order, g.work_lens)
	if rows_equal(&g.live, g.work_order, g.work_lens, nr) {
		return {.Ok, false}
	}
	st := &g.stage
	bank_copy(st, &g.live)
	copy(st.order[:st.n], g.work_order[:st.n])
	copy(st.lens[:nr], g.work_lens[:nr])
	st.nrows = nr
	if !build_frame(&g.frame_stage, st, st.order, st.lens, st.nrows, g.metrics, -1) {
		return {.Invalid_Geometry, false}
	}
	if !can_bump(g) {
		return {.Exhausted, false}
	}
	publish_bank(g)
	return {.Ok, true}
}
