#+test
#+build darwin
package pdf_embed

import "base:runtime"
import "core:mem"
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
	env := &f.env
	mem.tracking_allocator_init(&env.tr, context.allocator)
	env.alloc = mem.tracking_allocator(&env.tr)
	f.fa.backing = env.alloc
	f.alloc = runtime.Allocator{procedure = fail_alloc_proc, data = &f.fa}
	fx_init(&env.fx)
	if res := pc.cache_init(&env.cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, nil, env.alloc); !testing.expectf(t, res == .None, "cache_init %v", res) {
		return false
	}
	if err := rd.registry_init(&env.reg, &env.cache, rd.Drop_Sink{state = env, drop = env_sink}, env.alloc); !testing.expectf(t, err == .None, "registry_init %v", err) {
		return false
	}
	err := init(&env.e, f.alloc, eh.Provider{user = env, acquire = env_acquire, drop = env_drop}, &env.cache, &env.reg)
	return testing.expectf(t, err == .None, "init %v", err)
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
