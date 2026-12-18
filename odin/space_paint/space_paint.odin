#+build darwin
package space_paint

// Bounded compositor: rents one of two projected slots, rasterizes the
// current editor panels into bank-owned textures with the dedicated rich
// painters, and encodes ordered projected planes and connector segments
// on the parent command. The parent owns the command, the destination
// and the final commit; this package never commits, presents or waits
// in its hot path. See design.md and implementation.md.

import "core:math"
import "core:mem"
import "core:sync"
import space "../space"
import se "../space_editor"
import re "../rich_editor"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import proj "../../vendor/gekko/projected"
import dec "decisions"

Status :: enum u8 {
	Ok,
	Owner,
	Closed,
	Busy,
	Stale,
	Invalid,
	Empty,
	Capacity,
	Exhausted,
	Allocation,
	Unsupported,
	Alias,
	Device,
	Unavailable,
	Pending,
	GPU_Error,
	Host_Error,
	Panel_Error,
}

Domain :: enum u8 {
	None,
	Host,
	Panel,
	Rich_Paint,
	Projected,
	Provider,
	GPU,
}

Result :: struct {
	status:          Status,
	domain:          Domain,
	original:        u64,
	key:             se.Key,
	index:           int,
	has_index:       bool,
	secondary:       u64,
	panel_error:     re.Error,
	discard_required: bool,
}

ok_result :: proc() -> Result {
	return Result{status = .Ok}
}

fail_result :: proc(status: Status, domain := Domain.None, original: u64 = 0) -> Result {
	return Result{status = status, domain = domain, original = original}
}

// Ticket is a copyable reservation identity. Never follow a pointer
// from a ticket; validate it against the live composer first.
Ticket :: struct {
	owner:    rawptr,
	lifetime: u64,
	slot:     int,
	gen:      u64,
}

Lease :: struct {
	cookie:  u64,
	texture: ^gpu.Texture,
}

Pool_Make :: #type proc(user: rawptr, bank: int, cell: int, pixels: [2]int) -> (Lease, bool)
Pool_Release :: #type proc(user: rawptr, lease: Lease)

Pool :: struct {
	user:    rawptr,
	make:    Pool_Make,
	release: Pool_Release,
}

Cell :: struct {
	occupied:   bool,
	lease:      Lease,
	pixels:     [2]int,
	bytes:      u64,
	valid:      bool,
	epoch:      u64,
	serial:     u64,
	generation: u64,
	logical:    [2]f64,
	dpi:        f64,
}

Rich_Rec :: struct {
	present:   bool,
	handle:    rp.Frame_Handle,
	token:     rp.Token,
	submitted: bool,
	completed: bool,
	aborted:   bool,
}

Plan_Entry :: struct {
	key:       se.Key,
	paint_idx: int,
	work_idx:  int,
	record_idx: int,
	generation: u64,
	logical:   [2]f64,
	dpi:       f64,
	desired:   [2]int,
	hit_cell:  int,
	is_miss:   bool,
	deferred:  bool,
	old_cell:  int,
}

Bank :: struct {
	text:             text.Painter,
	text_inited:      bool,
	painter:          rp.Painter,
	painter_inited:   bool,
	cells:            [32]Cell,
	frames:           [32]Rich_Rec,
	frame_count:      int,
	proj_token:       proj.Token,
	cmd:              ^gpu.Command,
	target:           ^gpu.Target,
	extent:           [2]int,
	raster_entered:   bool,
	proj_retained:    bool,
	cancel_done:      bool,
	submitted_done:   bool,
	terminal_done:    bool,
	terminal_error:   bool,
	quarantine:       bool,
	plan:             []Plan_Entry,
	plan_count:       int,
}

Storage :: struct {
	allocator:    mem.Allocator,
	renderer:     ^gpu.Renderer,
	host:         ^se.Host,
	pool:         Pool,
	capacities:   se.Capacities,
	pass_cap:     int,
	pass:         proj.Pass,
	pass_inited:  bool,
	banks:        [2]Bank,
	dec:          dec.State,
	records:      []space.Plane_Record,
	handles:      []space.Handle,
	spans:        []space.Connector_Span,
	work:         []se.Work_Item,
	proj_planes:  []proj.Plane,
	proj_segs:    []proj.Segment,
	geom_planes:  [][4][4]f32,
	rasterized:   []se.Key,
	// counters (cumulative saturate, gauges exact)
	submitted_count:   u64,
	submitted_peak:    u64,
	cache_hits:        u64,
	raster_encodes:    u64,
	evictions:         u64,
	failures:          u64,
	overflow:          bool,
	sealed:            bool,
}

Composer :: struct {
	self:      ^Composer,
	thread:    int,
	lifetime:  u64,
	st:        ^Storage,
	busy:      int,
	final:     Stats,
	has_final: bool,
}

Stats :: struct {
	phase:           [2]int,
	gen:             [2]u64,
	extent:          [2][2]int,
	live_leases:     [2]int,
	lease_bytes:     [2]u64,
	active_frames:   [2]int,
	submitted_tokens: [2]int,
	submitted_count: u64,
	submitted_current: u64,
	submitted_peak:  u64,
	cache_hits:      u64,
	raster_encodes:  u64,
	evictions:       u64,
	failures:        u64,
	overflow:        bool,
	projected:       proj.Stats,
}

Report :: struct {
	token:         se.Token,
	rasterized:    []se.Key,
	hits:          int,
	plane_count:   int,
	segment_count: int,
	need_more:     bool,
}

next_lifetime: u64
next_lifetime_mu: sync.Mutex

thread_id :: proc() -> int {
	return int(sync.current_thread_id())
}

finite :: proc "contextless" (v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

alloc_ok :: proc($T: typeid, n: int) -> bool {
	return n >= 0 && (n == 0 || size_of(T) <= max(int) / n)
}

alloc_buf :: proc($T: typeid, n: int, a: mem.Allocator) -> ([]T, bool) {
	buf, err := make([]T, n, a)
	return buf, err == nil
}

sat_add :: proc(st: ^Storage, counter: ^u64, delta: u64) {
	if max(u64) - counter^ < delta {
		counter^ = max(u64)
		st.overflow = true
		return
	}
	counter^ += delta
}

note_fail :: proc(st: ^Storage) {
	if st != nil {
		sat_add(st, &st.failures, 1)
	}
}

extent_code :: proc(pixels: [2]int) -> u64 {
	return u64(pixels.x) * 16384 + u64(pixels.y)
}

is_zero_shell :: proc(c: ^Composer) -> bool {
	return c != nil && c.self == nil && c.thread == 0 && c.lifetime == 0 && c.st == nil && c.busy == 0
}

// begin_op validates owner identity, thread and open state, then takes
// the reentry guard. Wrong address or thread is Owner, a zero or closed
// shell is Closed, and reentry is Busy.
begin_op :: proc(c: ^Composer) -> (^Storage, Result) {
	if c == nil {
		return nil, fail_result(.Owner)
	}
	if is_zero_shell(c) {
		return nil, fail_result(.Closed)
	}
	if c.self != c {
		return nil, fail_result(.Owner)
	}
	if c.thread != thread_id() {
		return nil, fail_result(.Owner)
	}
	if c.st == nil {
		return nil, fail_result(.Closed)
	}
	if c.busy != 0 {
		return nil, fail_result(.Busy)
	}
	c.busy = 1
	return c.st, ok_result()
}

end_op :: proc(c: ^Composer) {
	if c != nil {
		c.busy = 0
	}
}

// check_ticket validates identity and index before any slot indexing,
// then the positive matching generation before phase acceptance.
check_ticket :: proc(c: ^Composer, st: ^Storage, t: Ticket) -> Result {
	if t.owner != rawptr(c) || t.lifetime != c.lifetime {
		return fail_result(.Stale)
	}
	if t.slot < 0 || t.slot > 1 {
		return fail_result(.Stale)
	}
	s := st.dec.slots[t.slot]
	if t.gen == 0 || t.gen != s.gen {
		return fail_result(.Stale)
	}
	return ok_result()
}

map_projected :: proc(e: proj.Error) -> Status {
	switch e {
	case .None:
		return .Ok
	case .Owner:
		return .Owner
	case .Closed:
		return .Closed
	case .Stale:
		return .Stale
	case .Busy:
		return .Busy
	case .Bad_Input:
		return .Invalid
	case .Empty:
		return .Empty
	case .Capacity:
		return .Capacity
	case .Exhausted:
		return .Exhausted
	case .Device:
		return .Device
	case .Unsupported:
		return .Unsupported
	case .Alias:
		return .Alias
	case .Allocation:
		return .Allocation
	case .Unavailable:
		return .Unavailable
	case .Discard_Required:
		return .GPU_Error
	case .Pending:
		return .Pending
	case .GPU_Error:
		return .GPU_Error
	}
	return .Invalid
}

map_host :: proc(s: se.Status) -> Status {
	#partial switch s {
	case .Ok:
		return .Ok
	case .Closed:
		return .Closed
	case .Busy:
		return .Busy
	case .Stale, .Stale_Frame:
		return .Stale
	case .Invalid:
		return .Invalid
	case .Full:
		return .Capacity
	case .Exhausted:
		return .Exhausted
	case .Out_Of_Memory:
		return .Allocation
	case .Hidden:
		return .Invalid
	case .Duplicate:
		return .Alias
	case .Miss:
		return .Invalid
	}
	return .Host_Error
}

issue_lifetime :: proc() -> (u64, bool) {
	sync.lock(&next_lifetime_mu)
	defer sync.unlock(&next_lifetime_mu)
	if next_lifetime == max(u64) {
		return 0, false
	}
	next_lifetime += 1
	return next_lifetime, true
}

free_storage_buffers :: proc(st: ^Storage) {
	a := st.allocator
	if st.records != nil {delete(st.records, a)}
	if st.handles != nil {delete(st.handles, a)}
	if st.spans != nil {delete(st.spans, a)}
	if st.work != nil {delete(st.work, a)}
	if st.proj_planes != nil {delete(st.proj_planes, a)}
	if st.proj_segs != nil {delete(st.proj_segs, a)}
	if st.geom_planes != nil {delete(st.geom_planes, a)}
	if st.rasterized != nil {delete(st.rasterized, a)}
	for i in 0 ..< 2 {
		if st.banks[i].plan != nil {delete(st.banks[i].plan, a)}
	}
}

destroy_bank_painters :: proc(b: ^Bank) {
	if b.painter_inited {
		_ = rp.painter_destroy(&b.painter)
		b.painter_inited = false
	}
	if b.text_inited {
		text.painter_destroy(&b.text)
		b.text_inited = false
	}
}

// init binds one live host, one ready renderer and a texture provider.
// The caller owns all three, the style backing and the allocator
// through successful drain. Stages unwind in reverse on any failure
// and the shell is published only on success.
init :: proc(c: ^Composer, allocator: mem.Allocator, renderer: ^gpu.Renderer, host: ^se.Host, pool: Pool) -> Result {
	if c == nil {
		return fail_result(.Owner)
	}
	if !is_zero_shell(c) {
		if c.self != c || c.thread != thread_id() {
			return fail_result(.Owner)
		}
		if c.st != nil || c.busy != 0 {
			return fail_result(.Busy)
		}
		return fail_result(.Closed)
	}
	if allocator.procedure == nil || pool.make == nil || pool.release == nil {
		return fail_result(.Invalid)
	}
	if renderer == nil || !gpu.ready(renderer) {
		return fail_result(.Device)
	}
	caps, cst := se.capacities_of(host)
	if cst != .Ok {
		return Result{status = map_host(cst), domain = .Host, original = u64(cst)}
	}
	if caps.planes < 1 || caps.links < 0 || caps.spans < 0 {
		return fail_result(.Invalid)
	}
	if caps.planes > 4096 || caps.links > 65536 || caps.spans > 65536 || caps.planes + caps.spans > 65536 {
		return fail_result(.Capacity)
	}
	pass_cap := caps.planes + caps.spans
	if !alloc_ok(Storage, 1) || !alloc_ok(space.Plane_Record, caps.planes) ||
	   !alloc_ok(space.Handle, caps.planes) || !alloc_ok(space.Connector_Span, caps.spans) ||
	   !alloc_ok(se.Work_Item, caps.planes) || !alloc_ok(proj.Plane, pass_cap) ||
	   !alloc_ok(proj.Segment, pass_cap) || !alloc_ok([4][4]f32, caps.planes) ||
	   !alloc_ok(se.Key, caps.planes) || !alloc_ok(Plan_Entry, caps.planes) {
		return fail_result(.Exhausted)
	}
	lifetime, lok := issue_lifetime()
	if !lok {
		return fail_result(.Exhausted)
	}
	storage, aerr := new(Storage, allocator)
	if aerr != nil || storage == nil {
		return fail_result(.Allocation)
	}
	storage.allocator = allocator
	storage.renderer = renderer
	storage.host = host
	storage.pool = pool
	storage.capacities = caps
	storage.pass_cap = pass_cap
	storage.dec = dec.fresh(max(u64))
	rollback := proc(st: ^Storage) {
		for i := 1; i >= 0; i -= 1 {
			destroy_bank_painters(&st.banks[i])
		}
		if st.pass_inited {
			_ = proj.destroy(&st.pass)
			st.pass_inited = false
		}
		free_storage_buffers(st)
		free(st, st.allocator)
	}
	records, rok := alloc_buf(space.Plane_Record, caps.planes, allocator)
	if !rok {
		rollback(storage)
		return fail_result(.Allocation)
	}
	storage.records = records
	handles, hok := alloc_buf(space.Handle, caps.planes, allocator)
	if !hok {
		rollback(storage)
		return fail_result(.Allocation)
	}
	storage.handles = handles
	spans, sok := alloc_buf(space.Connector_Span, caps.spans, allocator)
	if !sok {
		rollback(storage)
		return fail_result(.Allocation)
	}
	storage.spans = spans
	work, wok := alloc_buf(se.Work_Item, caps.planes, allocator)
	if !wok {
		rollback(storage)
		return fail_result(.Allocation)
	}
	storage.work = work
	planes_buf, pok := alloc_buf(proj.Plane, pass_cap, allocator)
	if !pok {
		rollback(storage)
		return fail_result(.Allocation)
	}
	storage.proj_planes = planes_buf
	segs_buf, gok := alloc_buf(proj.Segment, pass_cap, allocator)
	if !gok {
		rollback(storage)
		return fail_result(.Allocation)
	}
	storage.proj_segs = segs_buf
	geom, geok := alloc_buf([4][4]f32, caps.planes, allocator)
	if !geok {
		rollback(storage)
		return fail_result(.Allocation)
	}
	storage.geom_planes = geom
	rast, raok := alloc_buf(se.Key, caps.planes, allocator)
	if !raok {
		rollback(storage)
		return fail_result(.Allocation)
	}
	storage.rasterized = rast
	for i in 0 ..< 2 {
		plan, plok := alloc_buf(Plan_Entry, caps.planes, allocator)
		if !plok {
			rollback(storage)
			return fail_result(.Allocation)
		}
		storage.banks[i].plan = plan
	}
	if perr := proj.init(&storage.pass, renderer, pass_cap, allocator); perr != .None {
		rollback(storage)
		return Result{status = map_projected(perr), domain = .Projected, original = u64(perr)}
	}
	storage.pass_inited = true
	limits := rp.DEFAULT_LIMITS
	limits.max_frames = 32
	limits.max_panels = 1
	for i in 0 ..< 2 {
		b := &storage.banks[i]
		if terr := text.painter_init(&b.text, renderer, allocator); terr != .None {
			rollback(storage)
			tst: Status = .Device
			#partial switch terr {
			case .Allocation:
				tst = .Allocation
			case .Too_Large:
				tst = .Capacity
			case .Bad_Input:
				tst = .Invalid
			}
			return Result{status = tst, domain = .GPU, original = u64(terr)}
		}
		b.text_inited = true
		if rerr := rp.painter_init(&b.painter, renderer, &b.text, allocator, limits); rerr != .None {
			rollback(storage)
			rst: Status = .Allocation
			#partial switch rerr {
			case .Limit, .Overflow:
				rst = .Capacity
			case .Metal, .Native, .Not_Ready:
				rst = .Device
			case .Bad_Input:
				rst = .Invalid
			case .Exhausted:
				rst = .Exhausted
			}
			return Result{status = rst, domain = .Rich_Paint, original = u64(rerr)}
		}
		b.painter_inited = true
	}
	c.self = c
	c.thread = thread_id()
	c.lifetime = lifetime
	c.st = storage
	c.busy = 0
	c.has_final = false
	c.final = {}
	return ok_result()
}

release_cell :: proc(st: ^Storage, bank_idx: int, cell_idx: int) {
	b := &st.banks[bank_idx]
	cell := &b.cells[cell_idx]
	if cell.occupied && cell.lease.cookie != 0 {
		st.pool.release(st.pool.user, cell.lease)
	}
	cell^ = {}
}

bank_usage :: proc(b: ^Bank) -> dec.Usage {
	u := dec.Usage{}
	for cell in b.cells {
		if cell.occupied {
			u.count += 1
			u.bytes += cell.bytes
		}
	}
	return u
}

reset_reservation :: proc(b: ^Bank) {
	b.frame_count = 0
	for i in 0 ..< len(b.frames) {
		b.frames[i] = {}
	}
	b.proj_token = {}
	b.cmd = nil
	b.target = nil
	b.extent = {}
	b.raster_entered = false
	b.proj_retained = false
	b.cancel_done = false
	b.submitted_done = false
	b.terminal_done = false
	b.terminal_error = false
	b.quarantine = false
	b.plan_count = 0
}

acquire :: proc(c: ^Composer, slot: int, pixels: [2]int) -> (Ticket, Result) {
	st, res := begin_op(c)
	if res.status != .Ok {
		return {}, res
	}
	defer end_op(c)
	if st.sealed {
		note_fail(st)
		return {}, fail_result(.Busy)
	}
	if slot < 0 || slot > 1 {
		note_fail(st)
		return {}, fail_result(.Stale)
	}
	if pixels.x < 1 || pixels.y < 1 {
		note_fail(st)
		return {}, fail_result(.Invalid)
	}
	if pixels.x > 8192 || pixels.y > 8192 {
		note_fail(st)
		return {}, fail_result(.Capacity)
	}
	s := st.dec.slots[slot]
	if s.phase != 0 || st.banks[slot].quarantine {
		note_fail(st)
		return {}, fail_result(.Busy)
	}
	if s.gen == max(u64) {
		note_fail(st)
		return {}, fail_result(.Exhausted)
	}
	tok, perr := proj.acquire(&st.pass, slot, pixels)
	if perr != .None {
		_ = dec.apply(&st.dec, dec.Event{op = 0, idx = slot, dim = extent_code(pixels), obs = 0})
		note_fail(st)
		return {}, Result{status = map_projected(perr), domain = .Projected, original = u64(perr)}
	}
	code := dec.apply(&st.dec, dec.Event{op = 0, idx = slot, dim = extent_code(pixels), obs = 1})
	if code != .Ok {
		note_fail(st)
		return {}, fail_result(.Busy)
	}
	b := &st.banks[slot]
	reset_reservation(b)
	b.proj_token = tok
	b.extent = pixels
	return Ticket{owner = rawptr(c), lifetime = c.lifetime, slot = slot, gen = st.dec.slots[slot].gen}, ok_result()
}

open_frame_count :: proc(b: ^Bank) -> int {
	n := 0
	for i in 0 ..< b.frame_count {
		if b.frames[i].present && !b.frames[i].aborted && !b.frames[i].completed {
			n += 1
		}
	}
	return n
}

// abort abandons a reservation irrevocably. When the projected pass
// holds no command pin and raster work was entered, the original
// command must first prove it was never enqueued; any other evidence
// is Pending and leaves every pin and journal entry unchanged.
abort :: proc(c: ^Composer, t: Ticket) -> Result {
	st, res := begin_op(c)
	if res.status != .Ok {
		return res
	}
	defer end_op(c)
	if tres := check_ticket(c, st, t); tres.status != .Ok {
		note_fail(st)
		return tres
	}
	s := st.dec.slots[t.slot]
	if s.phase < 1 || s.phase > 3 {
		note_fail(st)
		return fail_result(.Busy)
	}
	b := &st.banks[t.slot]
	if b.submitted_done {
		// A submitted token must never receive the opposite
		// native cancel transition, even on a quarantined retry.
		note_fail(st)
		return fail_result(.Busy)
	}
	if !b.cancel_done {
		if !b.proj_retained && b.raster_entered {
			ev := gpu.check_overlay(st.renderer, b.cmd, b.target, b.extent)
			if ev != .None {
				_ = dec.apply(&st.dec, dec.Event{op = 2, idx = t.slot, token = t.gen, obs = 0})
				note_fail(st)
				return Result{status = .Pending, domain = .GPU, original = u64(ev)}
			}
		}
		cerr := proj.cancel(&st.pass, b.proj_token)
		if cerr != .None {
			_ = dec.apply(&st.dec, dec.Event{op = 2, idx = t.slot, token = t.gen, obs = 0})
			note_fail(st)
			return Result{status = map_projected(cerr), domain = .Projected, original = u64(cerr)}
		}
		b.cancel_done = true
	}
	first_err: Result
	have_err := false
	for i in 0 ..< b.frame_count {
		rec := &b.frames[i]
		if !rec.present || rec.aborted || rec.completed {
			continue
		}
		if rerr := rp.abort(&b.painter, rec.handle); rerr != .None {
			b.quarantine = true
			if !have_err {
				first_err = Result{status = .Panel_Error, domain = .Rich_Paint, original = u64(rerr), index = i, has_index = true}
				have_err = true
			}
			continue
		}
		rec.aborted = true
	}
	if have_err {
		note_fail(st)
		return first_err
	}
	_ = dec.apply(&st.dec, dec.Event{op = 2, idx = t.slot, token = t.gen, obs = 1})
	reset_reservation(b)
	return ok_result()
}

submitted :: proc(c: ^Composer, t: Ticket) -> Result {
	st, res := begin_op(c)
	if res.status != .Ok {
		return res
	}
	defer end_op(c)
	if tres := check_ticket(c, st, t); tres.status != .Ok {
		note_fail(st)
		return tres
	}
	s := st.dec.slots[t.slot]
	if s.phase != 2 {
		note_fail(st)
		return fail_result(.Busy)
	}
	b := &st.banks[t.slot]
	if b.cancel_done {
		// A cancelled token must never receive the opposite
		// native submitted transition, even on a quarantined retry.
		note_fail(st)
		return fail_result(.Busy)
	}
	if !b.submitted_done {
		serr := proj.submitted(&st.pass, b.proj_token)
		if serr != .None {
			_ = dec.apply(&st.dec, dec.Event{op = 3, idx = t.slot, token = t.gen, obs = 0})
			note_fail(st)
			return Result{status = map_projected(serr), domain = .Projected, original = u64(serr)}
		}
		b.submitted_done = true
	}
	first_err: Result
	have_err := false
	for i in 0 ..< b.frame_count {
		rec := &b.frames[i]
		if !rec.present || rec.submitted || rec.aborted {
			continue
		}
		tok, rerr := rp.submit(&b.painter, rec.handle)
		if rerr != .None {
			b.quarantine = true
			if !have_err {
				first_err = Result{status = .Panel_Error, domain = .Rich_Paint, original = u64(rerr), index = i, has_index = true}
				have_err = true
			}
			continue
		}
		rec.token = tok
		rec.submitted = true
	}
	if have_err {
		note_fail(st)
		return first_err
	}
	code := dec.apply(&st.dec, dec.Event{op = 3, idx = t.slot, token = t.gen, obs = 1})
	if code != .Ok {
		note_fail(st)
		return fail_result(.Busy)
	}
	sat_add(st, &st.submitted_count, 1)
	current: u64 = 0
	for sl in st.dec.slots {
		if sl.phase == 4 {
			current += 1
		}
	}
	if current > st.submitted_peak {
		st.submitted_peak = current
	}
	return ok_result()
}

publish_plan :: proc(st: ^Storage, bank_idx: int, b: ^Bank) {
	for i in 0 ..< b.plan_count {
		e := &b.plan[i]
		if !e.is_miss || e.hit_cell < 0 {
			continue
		}
		cell := &b.cells[e.hit_cell]
		cell.valid = true
		cell.epoch = e.key.epoch
		cell.serial = e.key.serial
		cell.generation = e.generation
		cell.logical = e.logical
		cell.dpi = e.dpi
	}
	// Retire obsolete same-content alternate sizes after promotion.
	for i in 0 ..< b.plan_count {
		e := b.plan[i]
		if !e.is_miss {
			continue
		}
		for ci in 0 ..< 32 {
			cell := &b.cells[ci]
			if !cell.occupied || !cell.valid || ci == e.hit_cell {
				continue
			}
			if cell.epoch == e.key.epoch && cell.serial == e.key.serial &&
			   cell.generation == e.generation && cell.logical == e.logical &&
			   cell.dpi == e.dpi && cell.pixels != e.desired {
				release_cell(st, bank_idx, ci)
				sat_add(st, &st.evictions, 1)
			}
		}
	}
}

complete :: proc(c: ^Composer, t: Ticket) -> Result {
	st, res := begin_op(c)
	if res.status != .Ok {
		return res
	}
	defer end_op(c)
	if tres := check_ticket(c, st, t); tres.status != .Ok {
		note_fail(st)
		return tres
	}
	s := st.dec.slots[t.slot]
	if s.phase != 4 {
		note_fail(st)
		return fail_result(.Busy)
	}
	b := &st.banks[t.slot]
	obs := 0
	gpu_failed := false
	if !b.terminal_done {
		perr := proj.complete(&st.pass, b.proj_token)
		#partial switch perr {
		case .None:
			obs = 1
		case .GPU_Error:
			obs = 2
			gpu_failed = true
		case .Pending:
			_ = dec.apply(&st.dec, dec.Event{op = 4, idx = t.slot, token = t.gen, obs = 0})
			return Result{status = .Pending, domain = .Projected, original = u64(perr)}
		case:
			_ = dec.apply(&st.dec, dec.Event{op = 4, idx = t.slot, token = t.gen, obs = 0})
			note_fail(st)
			return Result{status = map_projected(perr), domain = .Projected, original = u64(perr)}
		}
		b.terminal_done = true
		b.terminal_error = gpu_failed
	} else {
		gpu_failed = b.terminal_error
		obs = 2 if gpu_failed else 1
	}
	_ = obs
	first_err: Result
	have_err := false
	for i in 0 ..< b.frame_count {
		rec := &b.frames[i]
		if !rec.present || rec.completed || rec.aborted {
			continue
		}
		if rerr := rp.complete(&b.painter, rec.token); rerr != .None {
			b.quarantine = true
			if !have_err {
				first_err = Result{status = .Panel_Error, domain = .Rich_Paint, original = u64(rerr), index = i, has_index = true}
				have_err = true
			}
			continue
		}
		rec.completed = true
	}
	if have_err {
		note_fail(st)
		return first_err
	}
	feed_obs := 2 if gpu_failed else 1
	_ = dec.apply(&st.dec, dec.Event{op = 4, idx = t.slot, token = t.gen, obs = feed_obs})
	if gpu_failed {
		for ci in 0 ..< 32 {
			b.cells[ci].valid = false
		}
		note_fail(st)
		reset_reservation(b)
		return fail_result(.GPU_Error)
	}
	publish_plan(st, t.slot, b)
	reset_reservation(b)
	return ok_result()
}

snapshot_stats :: proc(st: ^Storage) -> Stats {
	s: Stats
	for i in 0 ..< 2 {
		s.phase[i] = st.dec.slots[i].phase
		s.gen[i] = st.dec.slots[i].gen
		s.extent[i] = st.banks[i].extent
		u := bank_usage(&st.banks[i])
		s.live_leases[i] = u.count
		s.lease_bytes[i] = u.bytes
		s.active_frames[i] = open_frame_count(&st.banks[i])
		n := 0
		for ri in 0 ..< st.banks[i].frame_count {
			if st.banks[i].frames[ri].present && st.banks[i].frames[ri].submitted && !st.banks[i].frames[ri].completed {
				n += 1
			}
		}
		s.submitted_tokens[i] = n
	}
	cur: u64 = 0
	for sl in st.dec.slots {
		if sl.phase == 4 {
			cur += 1
		}
	}
	s.submitted_current = cur
	s.submitted_count = st.submitted_count
	s.submitted_peak = st.submitted_peak
	s.cache_hits = st.cache_hits
	s.raster_encodes = st.raster_encodes
	s.evictions = st.evictions
	s.failures = st.failures
	s.overflow = st.overflow
	if st.pass_inited {
		ps, _ := proj.stats(&st.pass)
		s.projected = ps
	}
	return s
}

stats :: proc(c: ^Composer) -> (Stats, Result) {
	if c == nil {
		return {}, fail_result(.Owner)
	}
	if is_zero_shell(c) {
		if c.has_final {
			return c.final, fail_result(.Closed)
		}
		return {}, fail_result(.Closed)
	}
	st, res := begin_op(c)
	if res.status != .Ok {
		if c.has_final && c.st == nil {
			return c.final, fail_result(.Closed)
		}
		return {}, res
	}
	defer end_op(c)
	return snapshot_stats(st), ok_result()
}

// drain refuses any live slot with Busy. On success it destroys the
// projected pass, releases every bank lease, destroys the rich then
// text painters and frees storage with the original allocator,
// keeping a final zero-live summary on the shell.
drain :: proc(c: ^Composer) -> Result {
	if c == nil {
		return fail_result(.Owner)
	}
	if is_zero_shell(c) {
		return ok_result()
	}
	st, res := begin_op(c)
	if res.status != .Ok {
		if c.st == nil && c.has_final {
			return ok_result()
		}
		return res
	}
	defer end_op(c)
	if st.dec.slots[0].phase != 0 || st.dec.slots[1].phase != 0 {
		note_fail(st)
		return fail_result(.Busy)
	}
	saved_dec := st.dec
	code := dec.apply(&st.dec, dec.Event{op = 5, idx = 0})
	if code != .Ok {
		note_fail(st)
		return fail_result(.Busy)
	}
	final := snapshot_stats(st)
	if st.pass_inited {
		if derr := proj.destroy(&st.pass); derr != .None {
			st.dec = saved_dec
			st.sealed = true
			note_fail(st)
			return Result{status = map_projected(derr), domain = .Projected, original = u64(derr)}
		}
		st.pass_inited = false
	}
	for bi in 0 ..< 2 {
		for ci in 0 ..< 32 {
			if st.banks[bi].cells[ci].occupied {
				release_cell(st, bi, ci)
			}
		}
	}
	teardown_err: Status = .Ok
	for i := 1; i >= 0; i -= 1 {
		b := &st.banks[i]
		painter_ok := true
		if b.painter_inited {
			if rerr := rp.painter_destroy(&b.painter); rerr != .None {
				teardown_err = .Panel_Error
				painter_ok = false
			} else {
				b.painter_inited = false
			}
		}
		// The text painter is borrowed by the rich painter: only
		// destroy it once the rich painter is gone, so a failed
		// rich destroy leaves both retryable instead of dangling.
		if painter_ok && b.text_inited {
			text.painter_destroy(&b.text)
			b.text_inited = false
		}
	}
	if teardown_err != .Ok {
		st.dec = saved_dec
		st.sealed = true
		note_fail(st)
		return fail_result(teardown_err)
	}
	final.live_leases = {}
	final.lease_bytes = {}
	final.active_frames = {}
	final.submitted_tokens = {}
	final.phase = {}
	final.extent = {}
	allocator := st.allocator
	free_storage_buffers(st)
	free(st, allocator)
	c^ = {}
	c.final = final
	c.has_final = true
	return ok_result()
}
