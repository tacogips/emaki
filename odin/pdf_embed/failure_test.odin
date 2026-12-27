#+test
#+build darwin
package pdf_embed

import "base:runtime"
import "core:mem"
import "core:reflect"
import "core:testing"
import eh "../element_host"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"

// Failure regressions of the page tools: allocation failure while a lasso samples (on down,
// on move after earlier movement, on the final sample of up and on the owned polygon copy)
// must cancel the capture and report Out_Of_Memory, and a callback of the page source or the
// provider that re-enters the same Embeds value must get Busy without changing any state.

// Fail_Alloc forwards to the tracked allocator and refuses every allocation while armed.
Fail_Alloc :: struct {
	backing: runtime.Allocator,
	armed:   bool,
	hits:    int,
}

fail_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := cast(^Fail_Alloc)data
	if f.armed {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			f.hits += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Fenv is an Env whose Embeds value allocates through the failing allocator.
Fenv :: struct {
	env:   Env,
	fa:    Fail_Alloc,
	alloc: runtime.Allocator,
}

fenv_init :: proc(t: ^testing.T, f: ^Fenv) -> bool {
	f^ = {}
	// The tracked allocator is only a procedure and the tracker's address until env_build.
	f.fa.backing = mem.tracking_allocator(&f.env.tr)
	f.alloc = runtime.Allocator{procedure = fail_alloc_proc, data = &f.fa}
	what, ok := env_build(&f.env, init_alloc = f.alloc)
	return testing.expect(t, ok, what)
}

// A constructor that cannot finish leaves nothing behind: no worker, no live allocation.
@(test)
env_build_failure_releases_every_stage :: proc(t: ^testing.T) {
	// The outer tracker backs the Env's own, so it sees whatever the failed build keeps.
	outer: mem.Tracking_Allocator
	mem.tracking_allocator_init(&outer, context.allocator)
	defer mem.tracking_allocator_destroy(&outer)
	context.allocator = mem.tracking_allocator(&outer)

	env: Env
	fa := Fail_Alloc{backing = mem.tracking_allocator(&env.tr), armed = true}
	_, ok := env_build(&env, init_alloc = runtime.Allocator{procedure = fail_alloc_proc, data = &fa})
	testing.expect(t, !ok, "the refused allocation must fail the build")
	testing.expect(t, fa.hits > 0, "init asked the failing allocator")
	testing.expectf(t, len(outer.allocation_map) == 0, "%d live allocations", len(outer.allocation_map))
	testing.expectf(t, len(outer.bad_free_array) == 0, "%d bad frees", len(outer.bad_free_array))

	if env_init(t, &env) {
		env_destroy(t, &env)
	}
	testing.expectf(t, len(outer.allocation_map) == 0, "%d live allocations after the second build", len(outer.allocation_map))
}

fenv_lasso :: proc(t: ^testing.T, f: ^Fenv) -> (h: eh.Host, tok: Token, ok: bool) {
	key := eh.Key{5, "pdf-page", "doc.pdf#page=3"}
	h = host_with(t, &f.env, 1, []eh.Key{key})
	r: Resolved
	r, ok = resolve_ok(t, &f.env, h, 1, key)
	if !ok {
		return
	}
	tok = r.token
	testing.expect_value(t, set_tool(&f.env.e, tok, .Lasso), Error.None)
	testing.expect_value(t, layout(&f.env.e, tok, Rect{0, 0, 400, 300}, Rect{0, 0, 400, 300}), Error.None)
	return
}

// expect_cancelled checks that nothing of an aborted gesture survives.
expect_cancelled :: proc(t: ^testing.T, f: ^Fenv, tok: Token, old: Capture) {
	f.fa.armed = false
	snap, err := snapshot(&f.env.e, tok)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !snap.capture_active, "the failed gesture no longer holds the capture")
	testing.expect_value(t, snap.points, 0)
	if old.serial != 0 {
		late := up(&f.env.e, tok, old, 100, 250)
		testing.expect(t, !late.consumed && late.selection == nil && late.err == .None, "a late up of the cancelled capture emits nothing")
		if sel, has := late.selection.?; has {
			page.selection_destroy(&sel)
		}
	}
}

@(test)
lasso_down_out_of_memory_never_starts_a_capture :: proc(t: ^testing.T) {
	f: Fenv
	if !fenv_init(t, &f) {
		return
	}
	defer env_destroy(t, &f.env)
	h, tok, ok := fenv_lasso(t, &f)
	if !ok {
		return
	}
	f.fa.armed = true
	d := down(&f.env.e, tok, 100, 50)
	f.fa.armed = false
	testing.expect_value(t, d.err, Error.Out_Of_Memory)
	testing.expect(t, f.fa.hits > 0, "the sample buffer really asked for memory")
	testing.expect(t, d.capture.serial == 0 && !d.consumed, "a failed down grants no capture")
	expect_cancelled(t, &f, tok, {})
	// The slot recovers: the next gesture works and emits its selection.
	d = down(&f.env.e, tok, 100, 50)
	testing.expect(t, d.consumed && d.capture.serial != 0)
	testing.expect(t, move(&f.env.e, tok, d.capture, 300, 60).consumed)
	testing.expect(t, move(&f.env.e, tok, d.capture, 300, 250).consumed)
	u := up(&f.env.e, tok, d.capture, 100, 250)
	sel, has := u.selection.?
	testing.expect(t, has, "the slot samples again after the failure")
	if has {
		page.selection_destroy(&sel)
	}
	testing.expect_value(t, release(&f.env.e, h), Error.None)
}

@(test)
lasso_move_out_of_memory_after_movement_cancels_the_capture :: proc(t: ^testing.T) {
	f: Fenv
	if !fenv_init(t, &f) {
		return
	}
	defer env_destroy(t, &f.env)
	h, tok, ok := fenv_lasso(t, &f)
	if !ok {
		return
	}
	d := down(&f.env.e, tok, 100, 50)
	testing.expect(t, d.consumed && d.capture.serial != 0)
	testing.expect(t, move(&f.env.e, tok, d.capture, 200, 60).consumed, "earlier movement succeeds")
	s := slot_of(&f.env.e, tok)
	if !testing.expect(t, s != nil) {
		return
	}
	// Grow the sample buffer until the next append needs memory.
	for i in 0 ..< MAX_POINTS {
		if len(s.points) == cap(s.points) {
			break
		}
		testing.expect(t, move(&f.env.e, tok, d.capture, 200 + f32(i % 50), 60 + f32(i % 40)).consumed)
	}
	if !testing.expect_value(t, len(s.points), cap(s.points)) {
		return
	}
	pre := len(s.points)
	testing.expect(t, pre > 2, "the failure happens after real movement")
	f.fa.armed = true
	m := move(&f.env.e, tok, d.capture, 300, 250)
	f.fa.armed = false
	testing.expect_value(t, m.err, Error.Out_Of_Memory)
	testing.expect(t, m.consumed && m.dirty, "the failed move is consumed and repaints")
	testing.expect(t, f.fa.hits > 0)
	expect_cancelled(t, &f, tok, d.capture)
	// A further move with the old capture is ignored.
	testing.expect(t, !move(&f.env.e, tok, d.capture, 310, 250).consumed, "no sampling after the cancel")
	testing.expect_value(t, release(&f.env.e, h), Error.None)
}

@(test)
lasso_up_final_sample_out_of_memory_cancels_the_capture :: proc(t: ^testing.T) {
	f: Fenv
	if !fenv_init(t, &f) {
		return
	}
	defer env_destroy(t, &f.env)
	h, tok, ok := fenv_lasso(t, &f)
	if !ok {
		return
	}
	d := down(&f.env.e, tok, 100, 50)
	testing.expect(t, d.consumed)
	s := slot_of(&f.env.e, tok)
	if !testing.expect(t, s != nil) {
		return
	}
	for i in 0 ..< MAX_POINTS {
		if len(s.points) == cap(s.points) {
			break
		}
		testing.expect(t, move(&f.env.e, tok, d.capture, 100 + f32(i % 90), 50 + f32(i % 70)).consumed)
	}
	if !testing.expect_value(t, len(s.points), cap(s.points)) {
		return
	}
	f.fa.armed = true
	u := up(&f.env.e, tok, d.capture, 100, 250)
	f.fa.armed = false
	testing.expect_value(t, u.err, Error.Out_Of_Memory)
	testing.expect(t, u.consumed && u.dirty && u.selection == nil, "no selection after the failure")
	testing.expect(t, f.fa.hits > 0)
	expect_cancelled(t, &f, tok, d.capture)
	testing.expect_value(t, release(&f.env.e, h), Error.None)
}

@(test)
lasso_up_polygon_copy_out_of_memory_cancels_the_capture :: proc(t: ^testing.T) {
	f: Fenv
	if !fenv_init(t, &f) {
		return
	}
	defer env_destroy(t, &f.env)
	h, tok, ok := fenv_lasso(t, &f)
	if !ok {
		return
	}
	d := down(&f.env.e, tok, 100, 50)
	testing.expect(t, move(&f.env.e, tok, d.capture, 300, 60).consumed)
	testing.expect(t, move(&f.env.e, tok, d.capture, 300, 250).consumed)
	s := slot_of(&f.env.e, tok)
	if !testing.expect(t, s != nil) {
		return
	}
	testing.expect(t, len(s.points) < cap(s.points), "the final sample fits, only the polygon copy allocates")
	f.fa.armed = true
	u := up(&f.env.e, tok, d.capture, 100, 250)
	f.fa.armed = false
	testing.expect_value(t, u.err, Error.Out_Of_Memory)
	testing.expect(t, u.consumed && u.dirty && u.selection == nil)
	testing.expect(t, f.fa.hits > 0)
	expect_cancelled(t, &f, tok, d.capture)
	testing.expect_value(t, release(&f.env.e, h), Error.None)
}

// ---------------------------------------------------------------------------
// Reentrant callbacks

Re_Probe :: struct {
	e:           ^Embeds,
	tok:         Token,
	cap:         Capture,
	ctx:         eh.Context,
	text_runs:   int,
	text_errs:   [8]Error,
	acq_runs:    int,
	acq_resolve: bool,
	acq_open:    Error,
	acq_report:  Error,
}

re_probe: Re_Probe

re_table := page.Page_Source_Table {
	source_id     = fx_id,
	page_count    = fx_count,
	page_meta     = fx_meta,
	text_layer    = re_text,
	image_regions = fx_regions,
	render        = fx_render,
}

// re_text runs inside up: every entry point must refuse with Busy.
re_text :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	p := &re_probe
	if p.e != nil {
		p.text_runs += 1
		in_down := down(p.e, p.tok, 10, 10)
		in_move := move(p.e, p.tok, p.cap, 20, 20)
		in_up := up(p.e, p.tok, p.cap, 30, 30)
		in_cancel := cancel(p.e, p.tok)
		_, in_snap := snapshot(p.e, p.tok)
		p.text_errs = {
			in_down.err,
			in_move.err,
			in_up.err,
			in_cancel.err,
			set_tool(p.e, p.tok, .Browse),
			layout(p.e, p.tok, Rect{0, 0, 10, 10}, Rect{0, 0, 10, 10}),
			in_snap,
			destroy(p.e),
		}
	}
	return fx_text(raw, pg, allocator)
}

re_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	env := cast(^Env)user
	p := &re_probe
	if p.e != nil {
		p.acq_runs += 1
		res := resolve(p.e, p.ctx, 0)
		p.acq_resolve = res.ok
		_, p.acq_open = open(p.e)
		p.acq_report = report(p.e, p.ctx.host, p.ctx.rev, nil)
	}
	env.acquired += 1
	return eh.Lease{handle = env, source = page.Page_Source{state = &env.fx, table = &re_table}}, .None
}

@(test)
reentrant_source_callback_gets_busy_and_the_selection_is_unchanged :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	env.e.user.acquire = re_acquire
	re_probe = {}
	defer re_probe = {}
	key := eh.Key{5, "pdf-page", "doc.pdf#page=3"}
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key)
	if !ok {
		return
	}
	testing.expect_value(t, set_tool(&env.e, r.token, .Lasso), Error.None)
	testing.expect_value(t, layout(&env.e, r.token, Rect{0, 0, 400, 300}, Rect{0, 0, 400, 300}), Error.None)
	d := down(&env.e, r.token, 100, 50)
	testing.expect(t, d.consumed)
	testing.expect(t, move(&env.e, r.token, d.capture, 300, 60).consumed)
	testing.expect(t, move(&env.e, r.token, d.capture, 300, 250).consumed)
	re_probe.e, re_probe.tok, re_probe.cap = &env.e, r.token, d.capture
	u := up(&env.e, r.token, d.capture, 100, 250)
	re_probe.e = nil
	testing.expect_value(t, re_probe.text_runs, 1)
	for err, i in re_probe.text_errs {
		testing.expectf(t, err == .Busy, "reentrant call %d returned %v, want Busy", i, err)
	}
	testing.expect_value(t, u.err, Error.None)
	sel, has := u.selection.?
	testing.expect(t, has, "the outer up still emits its selection")
	if has {
		testing.expect_value(t, sel.abs_page, u32(2))
		testing.expect_value(t, len(sel.image_regions), 1)
		page.selection_destroy(&sel)
	}
	snap, serr := snapshot(&env.e, r.token)
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, !snap.capture_active, "the finished gesture released the capture")
	testing.expect_value(t, snap.tool, rd.Tool.Lasso)
	testing.expect(t, snap.has_layout, "the reentrant layout did not run")
	testing.expect_value(t, snap.content, Rect{0, 0, 400, 300})
	// The Embeds value is still usable and the busy flag was released.
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
reentrant_provider_acquire_gets_busy_and_the_mount_completes :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	env.e.user.acquire = re_acquire
	re_probe = {}
	defer re_probe = {}
	key := eh.Key{6, "pdf-page", "doc.pdf#page=1"}
	h := host_with(t, &env, 1, []eh.Key{key})
	re_probe.e, re_probe.ctx = &env.e, eh.Context{h, 1, key}
	res := resolve(&env.e, re_probe.ctx, 0)
	re_probe.e = nil
	testing.expectf(t, res.ok, "the outer resolve still succeeds: %v", res.fallback.err)
	testing.expect_value(t, re_probe.acq_runs, 1)
	testing.expect(t, !re_probe.acq_resolve, "a nested resolve falls back")
	testing.expect_value(t, re_probe.acq_open, Error.Busy)
	testing.expect_value(t, re_probe.acq_report, Error.Busy)
	if res.ok {
		snap, err := snapshot(&env.e, res.resolved.token)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, snap.element_id, u64(6))
	}
	testing.expect_value(t, release(&env.e, h), Error.None)
}

// ---------------------------------------------------------------------------
// Mounting

// Count_Alloc counts allocations of one byte size and refuses the fail_at-th allocation.
Count_Alloc :: struct {
	backing: runtime.Allocator,
	size:    int,
	matched: int,
	calls:   int,
	fail_at: int, // zero refuses nothing
	refused: int,
}

count_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	c := cast(^Count_Alloc)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		c.calls += 1
		if c.calls == c.fail_at {
			c.refused += 1
			return nil, .Out_Of_Memory
		}
		if size == c.size {
			c.matched += 1
		}
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// count_env_init is crop_env_init with the Embeds value behind a counting allocator. It
// returns the setup error without failing the test, after unwinding every completed stage.
// On success env_destroy tears the fixture down.
count_env_init :: proc(t: ^testing.T, env: ^Env, c: ^Count_Alloc) -> Error {
	env^ = {}
	mem.tracking_allocator_init(&env.tr, context.allocator)
	env.alloc = mem.tracking_allocator(&env.tr)
	// lifetime: the caller owns env and c, both at stable addresses. The cache worker, the
	// registry and e borrow env, and e borrows c, until env_destroy or the unwind below.
	c.backing = env.alloc
	fx_init(&env.fx)
	err := Error.None
	if res := pc.cache_init(&env.cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, nil, env.alloc); res != .None {
		err = .Out_Of_Memory
	} else if rerr := rd.registry_init(&env.reg, &env.cache, rd.Drop_Sink{state = env, drop = env_sink}, env.alloc); rerr != .None {
		err = .Backend
	} else {
		counted := runtime.Allocator{procedure = count_alloc_proc, data = c}
		err = init(&env.e, counted, eh.Provider{user = env, acquire = env_acquire, drop = env_drop}, &env.cache, &env.reg, Derive{id = crop_derive})
	}
	if err != .None {
		pc.cache_shutdown(&env.cache) // wakes and joins the worker
		rd.registry_destroy(&env.reg)
		testing.expectf(t, len(env.tr.allocation_map) == 0, "failed setup: %d leaked allocations", len(env.tr.allocation_map))
		testing.expectf(t, len(env.tr.bad_free_array) == 0, "failed setup: %d bad frees", len(env.tr.bad_free_array))
		mem.tracking_allocator_destroy(&env.tr)
	}
	return err
}

// A source name whose length no other allocation of a mount has: a parse clones it once.
COUNTED_SOURCE :: "a-source-name-that-is-counted-once-per-parse-of-the-spec-0123456789.pdf"

Mount_Case :: struct {
	kind, payload: string,
	leases:        int,
}

MOUNT_CASES := [5]Mount_Case {
	{"pdf-page", COUNTED_SOURCE + "#page=3", 1},
	{"pdf-book", COUNTED_SOURCE + "#pages=1-2", 1},
	{"pdf-book", COUNTED_SOURCE + "#pages=1-2&view=catalog", 1},
	{"pdf-book", COUNTED_SOURCE + "#pages=1-2" + CROP_SPEC, 2},
	{"pdf-book", COUNTED_SOURCE + "#pages=1-2&view=catalog" + CROP_SPEC, 2},
}

@(test)
a_mount_parses_its_spec_once_and_holds_one_lease_per_owner :: proc(t: ^testing.T) {
	for mc in MOUNT_CASES {
		env: Env
		c := Count_Alloc{size = len(COUNTED_SOURCE)}
		if !testing.expect_value(t, count_env_init(t, &env, &c), Error.None) {
			return
		}
		key := eh.Key{7, mc.kind, mc.payload}
		h := host_with(t, &env, 1, []eh.Key{key})
		c.matched = 0
		_, ok := resolve_ok(t, &env, h, 1, key)
		if ok {
			testing.expectf(t, c.matched == 1, "%s: %d parses, want 1", mc.payload, c.matched)
			testing.expect_value(t, env.acquired - env.dropped, mc.leases)
		}
		testing.expect_value(t, release(&env.e, h), Error.None)
		testing.expect_value(t, env.acquired, env.dropped)
		env_destroy(t, &env)
	}
}

// Every allocation of a mount is refused in turn: after the lease, after the slot and after
// the child. Each refusal leaves no lease and no adapter, and the same key then mounts.
@(test)
a_refused_mount_allocation_releases_every_lease_and_the_retry_mounts :: proc(t: ^testing.T) {
	// Setup: each allocation of init, two route tables and two names, is refused in turn.
	setup_refusals := 0
	for n := 1; n < 20; n += 1 {
		env: Env
		c := Count_Alloc{fail_at = n}
		err := count_env_init(t, &env, &c)
		if c.refused == 0 {
			if testing.expect_value(t, err, Error.None) {
				env_destroy(t, &env)
			}
			break
		}
		setup_refusals += 1
		testing.expect_value(t, c.refused, 1)
		if !testing.expectf(t, err == .Out_Of_Memory, "setup refusal %d returned %v", n, err) {
			if err == .None {
				env_destroy(t, &env)
			}
			return
		}
		testing.expectf(t, env.cache.thread == nil, "setup refusal %d left the worker running", n)
		testing.expectf(t, env.reg.self == nil, "setup refusal %d left the registry open", n)
		c.fail_at = 0
		if !testing.expect_value(t, count_env_init(t, &env, &c), Error.None) {
			return
		}
		env_destroy(t, &env)
	}
	testing.expect_value(t, setup_refusals, 4)
	for mc in MOUNT_CASES {
		refusals := 0
		for n := 1; n < 200; n += 1 {
			env: Env
			c := Count_Alloc{}
			if !testing.expect_value(t, count_env_init(t, &env, &c), Error.None) {
				return
			}
			key := eh.Key{7, mc.kind, mc.payload}
			h := host_with(t, &env, 1, []eh.Key{key})
			c.calls, c.fail_at = 0, n
			res := resolve(&env.e, eh.Context{h, 1, key}, 0)
			c.fail_at = 0
			done := c.refused == 0
			if !res.ok {
				refusals += 1
				testing.expectf(t, env.acquired == env.dropped, "%s refusal %d kept %d leases", mc.payload, n, env.acquired - env.dropped)
				adapters, refs := crop_adapters(&env.e)
				testing.expect_value(t, adapters, 0)
				testing.expect_value(t, refs, 0)
				res = resolve(&env.e, eh.Context{h, 1, key}, 0)
			}
			testing.expectf(t, res.ok, "%s does not mount after refusal %d: %v", mc.payload, n, res.fallback.err)
			testing.expect_value(t, release(&env.e, h), Error.None)
			env_destroy(t, &env)
			if done {
				break
			}
		}
		testing.expectf(t, refusals > 0, "%s: no refusal reached the caller", mc.payload)
	}
}

// One state names the child of a slot. A kind tag beside independent child flags has no
// single meaning when they disagree.
@(test)
a_slot_names_its_child_with_one_state :: proc(t: ^testing.T) {
	for name in ([]string{"kind", "has_reader", "has_catalog"}) {
		field := reflect.struct_field_by_name(Slot, name)
		testing.expectf(t, field.type == nil, "Slot still keeps %s", name)
	}
	field := reflect.struct_field_by_name(Slot, "state")
	testing.expect(t, field.type != nil, "Slot has no state")
}

// Drop_Order records whether a lease was dropped while a child still read the derived source.
// Each fixture holds its own record, so it names no fixture and outlives none.
Drop_Order :: struct {
	derived: u64,
	drops:   int,
	early:   int,
}

order_drop :: proc(user: rawptr, handle: rawptr) {
	// lifetime: user is the Env that crop_env_init gave the provider. Each loop iteration of
	// the test owns its Env until env_destroy returns, and no drop runs after that.
	env := cast(^Env)user
	env.order.drops += 1
	if rd.registry_source_live(&env.reg, env.order.derived) {
		env.order.early += 1
	}
	env_drop(user, handle)
}

// The child of a cropped book is closed before the shared crop lease is dropped, and closing
// it is what takes the derived source out of the registry.
@(test)
a_cropped_child_closes_before_its_crop_lease_is_dropped :: proc(t: ^testing.T) {
	for payload in ([]string{CROP_FIRST_BOOK, CROP_FIRST_CATALOG}) {
		env: Env
		if !crop_env_init(t, &env) {
			return
		}
		key := eh.Key{9, "pdf-book", payload}
		h := host_with(t, &env, 1, []eh.Key{key})
		r, ok := resolve_ok(t, &env, h, 1, key)
		if ok {
			s := slot_of(&env.e, r.token)
			env.order = Drop_Order{derived = page.page_source_id(s.child_source)}
			testing.expect(t, rd.registry_source_live(&env.reg, env.order.derived), "the child reads the derived source")
			env.e.user.drop = order_drop
			testing.expect_value(t, release(&env.e, h), Error.None)
			testing.expect_value(t, env.order.drops, 2)
			testing.expectf(t, env.order.early == 0, "%s: %d leases dropped while the child was live", payload, env.order.early)
			testing.expectf(t, !rd.registry_source_live(&env.reg, env.order.derived), "%s: the child is still open", payload)
		}
		env_destroy(t, &env)
	}
}
