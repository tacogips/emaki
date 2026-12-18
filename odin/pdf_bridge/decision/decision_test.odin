#+test
package decision

import "base:runtime"
import "core:testing"
import eh "../../element_host"
import page "../../page"

Fault :: enum u8 {
	None,
	Acquire,
	Render,
	Cancel_Render,
}

Src :: struct {
	id:   u64,
	prov: ^Prov,
}

Prov :: struct {
	fault:    Fault,
	acquires: int,
	drops:    int,
	renders:  int,
	last_page: u32,
}

test_table: page.Page_Source_Table

src_id :: proc(state: rawptr) -> u64 {
	return (^Src)(state).id
}

src_count :: proc(state: rawptr) -> u32 {
	return 3
}

src_meta :: proc(state: rawptr, p: u32) -> (page.Page_Meta, bool) {
	return page.Page_Meta{width = 200, height = 300, kind = page.source_kind_pdf()}, true
}

src_text :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

src_regions :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

src_render :: proc(
	state: rawptr,
	p, w, h: u32,
	cancel: ^page.Cancel_Token,
	allocator: runtime.Allocator,
) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	prov := (^Src)(state).prov
	prov.renders += 1
	prov.last_page = p
	if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	if prov.fault == .Cancel_Render {
		if cancel != nil {
			page.cancel_token_cancel(cancel^)
		}
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	if prov.fault == .Render {
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	for i in 0 ..< len(bm.pixels) {
		bm.pixels[i] = 200
	}
	return bm, {}, .None
}

prov_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	prov := (^Prov)(user)
	st, merr := new(Src, allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	st.id = 42
	st.prov = prov
	prov.acquires += 1
	lease := eh.Lease{handle = st, source = page.Page_Source{state = st, table = &test_table}}
	if prov.fault == .Acquire {
		return lease, .Unavailable
	}
	return lease, .None
}

prov_drop :: proc(user: rawptr, handle: rawptr) {
	prov := (^Prov)(user)
	prov.drops += 1
	free((^Src)(handle), context.allocator)
}

// Src handles are allocated with the registry allocator, which in these tests
// is context.allocator; drop frees with the same allocator through the saved
// handle allocator below.
Fake_Up :: struct {
	alloc:  runtime.Allocator,
	fail:   bool,
	calls:  int,
	uploads: int,
	frees:  int,
	next:   int,
}

fake_upload :: proc(user: rawptr, width, height: int, pixels: []u8) -> (rawptr, bool) {
	f := (^Fake_Up)(user)
	f.calls += 1
	if f.fail {
		return nil, false
	}
	tok := new(int, f.alloc)
	f.next += 1
	tok^ = f.next
	f.uploads += 1
	return rawptr(tok), true
}

fake_release :: proc(user: rawptr, tex: rawptr) {
	f := (^Fake_Up)(user)
	f.frees += 1
	free((^int)(tex), f.alloc)
}

Fail_Alloc :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
	nonzero: int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	st := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		st.count += 1
		if size > 0 {
			st.nonzero += 1
			if st.fail_at != 0 && st.nonzero == st.fail_at {
				return nil, .Out_Of_Memory
			}
		}
	}
	return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

Probe_Ctx :: struct {
	st:           ^State,
	key:          eh.Key,
	nested_paint: Error,
	nested_page:  Error,
	fired:        bool,
}

Probe_Alloc :: struct {
	backing: runtime.Allocator,
	ctx:     ^Probe_Ctx,
	armed:   bool,
}

probe_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	a := (^Probe_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if a.armed && size > 0 && !a.ctx.fired {
			a.ctx.fired = true
			a.armed = false
			a.ctx.nested_paint = paint(a.ctx.st, 1, Demand{key = a.ctx.key, page = 0, width = 1, height = 1}, nil).status
			a.ctx.nested_page = set_page(a.ctx.st, 1, a.ctx.key, 1)
			return nil, .Out_Of_Memory
		}
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

KEY1 :: eh.Key{id = 7, kind = "pdf-book", payload = "s.pdf#pages=1-2"}
KEY2 :: eh.Key{id = 8, kind = "pdf-book", payload = "s.pdf#pages=2-3"}

Rig :: struct {
	st:   ^State,
	prov: Prov,
	up:   Fake_Up,
}

rig_init :: proc(tt: ^testing.T, r: ^Rig, limits := DEFAULT_LIMITS, allocator := context.allocator) -> bool {
	test_table = page.Page_Source_Table {
		source_id     = src_id,
		page_count    = src_count,
		page_meta     = src_meta,
		text_layer    = src_text,
		image_regions = src_regions,
		render        = src_render,
	}
	r.st = new(State)
	r.up.alloc = context.allocator
	provider := eh.Provider{user = &r.prov, acquire = prov_acquire, drop = prov_drop}
	e := init(r.st, provider, &r.up, fake_upload, fake_release, allocator, limits)
	return testing.expect_value(tt, e, Error.None)
}

rig_destroy :: proc(tt: ^testing.T, r: ^Rig) {
	testing.expect_value(tt, destroy(r.st), Error.None)
	free(r.st)
}

demand :: proc(key: eh.Key, page_: u64 = 0, w: int = 2, h: int = 1) -> Demand {
	return Demand{key = key, page = page_, width = w, height = h}
}

@(test)
paint_hit_and_counters :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	oc := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, oc.authorized && oc.status == .None && oc.charge == 8, "first paint publishes")
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, r.prov.acquires, 1)
	oc2 := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, oc2.authorized, "second paint hits")
	testing.expect_value(t, r.prov.renders, 1)
	st := stats(r.st)
	testing.expect(t, st.hits == 1 && st.uploads == 1 && st.retained == 8 && st.rows == 1, "stats")
	// Single-field mismatches are stale, never a hit.
	testing.expect_value(t, paint(r.st, 2, demand(KEY1), nil).status, Error.Stale)
	bad_id := KEY1; bad_id.id = 99
	testing.expect_value(t, paint(r.st, 1, demand(bad_id), nil).status, Error.Stale)
	bad_kind := KEY1; bad_kind.kind = "pdf-page"
	testing.expect_value(t, paint(r.st, 1, demand(bad_kind), nil).status, Error.Stale)
	bad_pay := KEY1; bad_pay.payload = "s.pdf#pages=1-3"
	testing.expect_value(t, paint(r.st, 1, demand(bad_pay), nil).status, Error.Stale)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 1), nil).status, Error.Stale)
	// Width change is a miss, not a hit.
	oc3 := paint(r.st, 1, demand(KEY1, 0, 1), nil)
	testing.expect(t, oc3.authorized && oc3.charge == 4, "width change re-renders")
	testing.expect_value(t, r.prov.renders, 2)
}

@(test)
failure_suppression_retry_and_width_change :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	r.prov.fault = .Render
	oc := paint(r.st, 1, demand(KEY1), nil)
	testing.expect_value(t, oc.status, Error.Backend)
	testing.expect(t, !oc.authorized, "failure publishes nothing")
	r.prov.fault = .None
	oc2 := paint(r.st, 1, demand(KEY1), nil)
	testing.expect_value(t, oc2.status, Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, retry(r.st, 2, KEY1), Error.Stale)
	oc3 := paint(r.st, 1, demand(KEY1), nil)
	testing.expect_value(t, oc3.status, Error.Backend)
	testing.expect_value(t, retry(r.st, 1, KEY1), Error.None)
	oc4 := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, oc4.authorized, "retry recovers")
	// Width change without retry also recovers from a fresh failure.
	r2: Rig
	if !rig_init(t, &r2) {return}
	defer rig_destroy(t, &r2)
	testing.expect_value(t, sync(r2.st, 1, keys), Error.None)
	r2.prov.fault = .Render
	testing.expect_value(t, paint(r2.st, 1, demand(KEY1, 0, 1), nil).status, Error.Backend)
	r2.prov.fault = .None
	oc5 := paint(r2.st, 1, demand(KEY1, 0, 2), nil)
	testing.expect(t, oc5.authorized, "different admissible raster bypasses suppression")
}

@(test)
cancel_and_hidden_preserve_failure :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	r.prov.fault = .Render
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Backend)
	r.prov.fault = .None
	tok, tres := page.cancel_token_create()
	testing.expect_value(t, tres, page.Resource_Error.None)
	page.cancel_token_cancel(tok)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), &tok).status, Error.Cancelled)
	page.cancel_token_release(&tok)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, set_visible(r.st, 1, false), Error.None)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Hidden)
	testing.expect_value(t, set_visible(r.st, 1, true), Error.None)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	// Cancellation during render clears the superseded failure record.
	r.prov.fault = .Cancel_Render
	tok2, _ := page.cancel_token_create()
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 1), &tok2).status, Error.Cancelled)
	page.cancel_token_release(&tok2)
	r.prov.fault = .None
	oc := paint(r.st, 1, demand(KEY1, 0, 1), nil)
	testing.expect(t, oc.authorized, "cancel during render cleared the record")
}

@(test)
acquire_rollback_and_upload_failure_keeps_mount :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	r.prov.fault = .Acquire
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Unavailable)
	testing.expect(t, r.prov.acquires == 1 && r.prov.drops == 1, "cold acquire rolled back")
	r.prov.fault = .None
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Unavailable)
	testing.expect_value(t, r.prov.renders, 0)
	testing.expect_value(t, retry(r.st, 1, KEY1), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "paint after retry")
	testing.expect_value(t, r.prov.renders, 1)
	r.up.fail = true
	calls_before := r.up.calls
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 1), nil).status, Error.GPU)
	testing.expect_value(t, r.up.calls, calls_before + 1)
	testing.expect_value(t, r.prov.drops, 1)
	r.up.fail = false
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 1), nil).status, Error.GPU)
	testing.expect_value(t, r.up.calls, calls_before + 1)
}

@(test)
page_selection :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "page zero")
	testing.expect_value(t, set_page(r.st, 2, KEY1, 1), Error.Stale)
	testing.expect_value(t, set_page(r.st, 1, KEY1, 0), Error.None)
	testing.expect_value(t, r.up.frees, 0)
	testing.expect_value(t, set_page(r.st, 1, KEY1, 1), Error.None)
	testing.expect_value(t, r.up.frees, 1)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0), nil).status, Error.Stale)
	oc := paint(r.st, 1, demand(KEY1, 1), nil)
	testing.expect(t, oc.authorized, "page one")
	testing.expect_value(t, r.prov.last_page, u32(1))
	// Too-large index resolves on demand, with no clamping.
	testing.expect_value(t, set_page(r.st, 1, KEY1, 9), Error.None)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 9), nil).status, Error.Out_Of_Range)
}

@(test)
delete_undo_and_payload_swap :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	both := []eh.Key{KEY1, KEY2}
	testing.expect_value(t, sync(r.st, 1, both), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "k1")
	testing.expect(t, paint(r.st, 1, demand(KEY2), nil).authorized, "k2")
	testing.expect_value(t, stats(r.st).retained, u64(16))
	one := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, one), Error.None)
	testing.expect_value(t, stats(r.st).retained, u64(8))
	testing.expect_value(t, stats(r.st).rows, 1)
	testing.expect_value(t, sync(r.st, 1, both), Error.None)
	testing.expect_value(t, set_page(r.st, 1, KEY2, 0), Error.None)
	oc := paint(r.st, 1, demand(KEY2), nil)
	testing.expect(t, oc.authorized, "undo restores lease and re-renders")
	testing.expect_value(t, r.prov.acquires, 2)
	// Payload swap on the same ID releases the old texture immediately.
	swapped := KEY1
	swapped.payload = "s.pdf#pages=1-3"
	frees_before := r.up.frees
	testing.expect_value(t, sync(r.st, 1, []eh.Key{swapped, KEY2}), Error.None)
	testing.expect_value(t, r.up.frees, frees_before + 1)
	testing.expect_value(t, stats(r.st).retained, u64(8))
}

@(test)
revision_advance_and_empty_to_empty :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "rev1 paint")
	testing.expect_value(t, sync(r.st, 2, keys), Error.None)
	testing.expect_value(t, stats(r.st).retained, u64(0))
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Stale)
	testing.expect(t, paint(r.st, 2, demand(KEY1), nil).authorized, "rev2 paint")
	// Delete (tombstone), then empty-to-empty advance allocates nothing.
	testing.expect_value(t, sync(r.st, 2, nil), Error.None)
	drops_before := r.prov.drops
	testing.expect_value(t, sync(r.st, 3, nil), Error.None)
	testing.expect_value(t, r.prov.drops, drops_before + 1)
	rev, has := committed(r.st)
	testing.expect(t, has && rev == 3, "empty advance commits")
	testing.expect_value(t, sync(r.st, 2, nil), Error.Stale)
}

@(test)
alloc_fault_report_is_atomic :: proc(t: ^testing.T) {
	r: Rig
	fa := Fail_Alloc{backing = context.allocator}
	if !rig_init(t, &r, DEFAULT_LIMITS, runtime.Allocator{fail_proc, &fa}) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "paint")
	fa.nonzero = 0
	fa.fail_at = 1
	testing.expect_value(t, sync(r.st, 2, keys), Error.Out_Of_Memory)
	rev, has := committed(r.st)
	testing.expect(t, has && rev == 1, "failed report keeps revision")
	testing.expect_value(t, stats(r.st).retained, u64(8))
	fa.fail_at = 0
	testing.expect_value(t, sync(r.st, 2, keys), Error.None)
	testing.expect_value(t, stats(r.st).retained, u64(0))
}

@(test)
nested_probe_is_busy :: proc(t: ^testing.T) {
	r: Rig
	pc := Probe_Ctx{}
	pa := Probe_Alloc{backing = context.allocator, ctx = &pc}
	if !rig_init(t, &r, DEFAULT_LIMITS, runtime.Allocator{probe_proc, &pa}) {return}
	defer rig_destroy(t, &r)
	pc.st = r.st
	pc.key = KEY1
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "paint")
	pa.armed = true
	testing.expect_value(t, sync(r.st, 2, keys), Error.Out_Of_Memory)
	testing.expect(t, pc.fired, "probe fired during staging")
	testing.expect_value(t, pc.nested_paint, Error.Busy)
	testing.expect_value(t, pc.nested_page, Error.Busy)
	rev, has := committed(r.st)
	testing.expect(t, has && rev == 1, "outer OOM keeps binding")
	testing.expect_value(t, stats(r.st).retained, u64(8))
}

@(test)
limits_eviction_and_pinned_hits :: proc(t: ^testing.T) {
	r: Rig
	lim := Limits{max_keys = 64, max_payload = 4096, max_bytes = 8}
	if !rig_init(t, &r, lim) {return}
	defer rig_destroy(t, &r)
	both := []eh.Key{KEY1, KEY2}
	testing.expect_value(t, sync(r.st, 1, both), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY2), nil).authorized, "k2 fills cap")
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 3), nil).status, Error.Limit)
	testing.expect_value(t, stats(r.st).retained, u64(8))
	// Prepare: k2 is a pinned hit, k1 cannot evict it.
	demands := []Demand{demand(KEY1), demand(KEY2)}
	outcomes := make([]Outcome, 2, context.temp_allocator)
	testing.expect_value(t, prepare(r.st, 1, demands, nil, outcomes), Error.None)
	testing.expect_value(t, outcomes[0].status, Error.Limit)
	testing.expect(t, outcomes[1].authorized, "pinned hit survives")
	// Invalid limits rejected at init.
	bad: Rig
	bad.st = new(State)
	bad.up.alloc = context.allocator
	provider := eh.Provider{user = &bad.prov, acquire = prov_acquire, drop = prov_drop}
	testing.expect_value(t, init(bad.st, provider, &bad.up, fake_upload, fake_release, context.allocator, Limits{max_keys = 0, max_payload = 1, max_bytes = 1}), Error.Invalid)
	free(bad.st)
}

@(test)
closed_semantics :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "paint")
	testing.expect_value(t, destroy(r.st), Error.None)
	testing.expect_value(t, destroy(r.st), Error.None)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Closed)
	testing.expect_value(t, sync(r.st, 2, keys), Error.Closed)
	testing.expect_value(t, set_visible(r.st, 1, false), Error.Closed)
	testing.expect_value(t, retry(r.st, 1, KEY1), Error.Closed)
	testing.expect_value(t, set_page(r.st, 1, KEY1, 1), Error.Closed)
	testing.expect(t, r.prov.acquires == r.prov.drops, "leases balanced")
	testing.expect(t, r.up.uploads == r.up.frees, "textures balanced")
	// Re-init after close works.
	r.prov.fault = .None
	provider := eh.Provider{user = &r.prov, acquire = prov_acquire, drop = prov_drop}
	testing.expect_value(t, init(r.st, provider, &r.up, fake_upload, fake_release, context.allocator, DEFAULT_LIMITS), Error.None)
}

@(test)
allocator_sweep :: proc(t: ^testing.T) {
	keys := []eh.Key{KEY1, KEY2}
	for fail_at in 1 ..= 28 {
		r: Rig
		fa := Fail_Alloc{backing = context.allocator}
		if !rig_init(t, &r, DEFAULT_LIMITS, runtime.Allocator{fail_proc, &fa}) {return}
		fa.nonzero = 0
		fa.fail_at = fail_at
		e := sync(r.st, 1, keys)
		rev, has := committed(r.st)
		if e == .None {
			testing.expect(t, has && rev == 1 && len(r.st.rows) == 2, "sweep committed state")
		} else {
			testing.expect_value(t, e, Error.Out_Of_Memory)
			testing.expect(t, !has && len(r.st.rows) == 0, "sweep rolled back state")
		}
		fa.fail_at = 0
		testing.expect_value(t, destroy(r.st), Error.None)
		testing.expect(t, r.prov.acquires == r.prov.drops, "sweep leases balanced")
		free(r.st)
	}
}
