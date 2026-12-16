#+test
package element_host

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:testing"

// Allocation fault sweeps. Every allocation ordinal of a scenario is failed once, in turn, from
// identical state. The failing operation must report Out_Of_Memory exactly once, leave the
// observable state unchanged, and succeed on retry. The test harness's own tracking allocator
// (the backing allocator here) reports any leak or bad free for the whole test.

Fault :: struct {
	backing: runtime.Allocator,
	fail_at: int, // 1-based allocation ordinal to fail, 0 for none
	count:   int,
	hit:     bool,
}

fault_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.count == f.fail_at {
			f.hit = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fault_allocator :: proc(f: ^Fault) -> runtime.Allocator {
	return runtime.Allocator{procedure = fault_proc, data = f}
}

// Everything observable about a host and its registry, for before/after comparison.
fingerprint :: proc(r: ^Registry, h: Host) -> []u64 {
	out := make([dynamic]u64, context.temp_allocator)
	append(&out, u64(len(r.routes)), u64(r.open_hosts), r.last_serial)
	snap, err := inspect(r, h)
	if err != .None {
		append(&out, 0xdead)
		return out[:]
	}
	append(&out, 1 if snap.has_rev else 0, snap.rev, 1 if snap.visible else 0, u64(snap.rows_len), u64(snap.fifo_len))
	for i in 0 ..< snap.rows_len {
		k, s := snapshot_row(snap, i)
		append(&out, k.id, s, u64(len(k.kind)), u64(len(k.payload)))
		for j in 0 ..< len(k.kind) { append(&out, u64(k.kind[j])) }
		for j in 0 ..< len(k.payload) { append(&out, u64(k.payload[j])) }
	}
	for i in 0 ..< snap.fifo_len {
		k, s := snapshot_fifo(snap, i)
		append(&out, k.id, s, u64(len(k.kind)), u64(len(k.payload)))
		for j in 0 ..< len(k.kind) { append(&out, u64(k.kind[j])) }
		for j in 0 ..< len(k.payload) { append(&out, u64(k.payload[j])) }
	}
	return out[:]
}

@(test)
fault_fingerprint_distinguishes_equal_length_key_bytes :: proc(t: ^testing.T) {
	g: Rig
	rig_init(t, &g, "a")
	defer rig_free(t, &g)
	testing.expect_value(t, report(&g.r, g.h, 1, []Key{{1, "a", "日a"}}), Error.None)
	before := fingerprint(&g.r, g.h)
	testing.expect_value(t, report(&g.r, g.h, 1, []Key{{1, "a", "日b"}}), Error.None)
	after := fingerprint(&g.r, g.h)
	testing.expect_value(t, len(before), len(after))
	different := false
	if len(before) == len(after) {
		for i in 0 ..< len(before) {
			if before[i] != after[i] { different = true }
		}
	}
	testing.expect(t, different, "equal-length payload changes must alter the rollback fingerprint")
}

Sweep :: struct {
	t:    ^testing.T,
	f:    ^Fault,
	r:    ^Registry,
	h:    Host,
	ooms: int,
	track: ^mem.Tracking_Allocator,
	probe: ^Probe,
	fx: ^Fx,
}

// Capture retained storage and observer state before every fallible operation.
Sweep_Before :: struct {
	state: []u64,
	bytes: i64,
	docs, hidden, shown, retired, released, mounts, draws: int,
	issued, drops, acquires, renders: int,
}

sweep_before :: proc(s: ^Sweep) -> Sweep_Before {
	b := Sweep_Before{state = fingerprint(s.r, s.h)}
	if s.track != nil { b.bytes = s.track.current_memory_allocated }
	if s.probe != nil {
		b.docs = len(s.probe.docs)
		b.hidden = len(s.probe.hidden)
		b.shown = len(s.probe.shown)
		b.retired = len(s.probe.retired)
		b.released = s.probe.released
		b.mounts = s.probe.mounts
		b.draws = s.probe.draws
	}
	if s.fx != nil {
		b.issued = s.fx.issued
		b.drops = s.fx.drops
		b.acquires = s.fx.acquires
		b.renders = s.fx.renders
	}
	return b
}

guard :: proc(s: ^Sweep, err: Error, before: Sweep_Before, drawing := false, loc := #caller_location) -> bool {
	if err != .Out_Of_Memory { return false }
	s.ooms += 1
	after := fingerprint(s.r, s.h)
	testing.expect_value(s.t, len(after), len(before.state), loc)
	if len(after) == len(before.state) {
		for i in 0 ..< len(after) { testing.expect_value(s.t, after[i], before.state[i], loc) }
	}
	if s.track != nil { testing.expect_value(s.t, s.track.current_memory_allocated, before.bytes, loc) }
	if s.probe != nil {
		p := s.probe
		testing.expect_value(s.t, len(p.docs), before.docs, loc)
		testing.expect_value(s.t, len(p.hidden), before.hidden, loc)
		testing.expect_value(s.t, len(p.shown), before.shown, loc)
		testing.expect_value(s.t, p.released, before.released, loc)
		if drawing {
			testing.expect_value(s.t, len(p.retired) - before.retired, p.mounts - before.mounts, loc)
			testing.expect(s.t, p.mounts - before.mounts <= 1)
			testing.expect(s.t, p.draws - before.draws <= 1)
		} else {
			testing.expect_value(s.t, len(p.retired), before.retired, loc)
			testing.expect_value(s.t, p.mounts, before.mounts, loc)
			testing.expect_value(s.t, p.draws, before.draws, loc)
		}
	}
	if s.fx != nil {
		fx := s.fx
		testing.expect_value(s.t, fx.issued - fx.drops, before.issued - before.drops, loc)
		if drawing {
			testing.expect(s.t, fx.acquires - before.acquires <= 1)
			testing.expect(s.t, fx.renders - before.renders <= 1)
			// A failed acquire cannot be followed by a backend render.
			if fx.acquires > before.acquires && fx.issued == before.issued {
				testing.expect_value(s.t, fx.renders, before.renders, loc)
			}
		} else {
			testing.expect_value(s.t, fx.acquires, before.acquires, loc)
			testing.expect_value(s.t, fx.renders, before.renders, loc)
		}
	}
	s.f.fail_at = 0
	return true
}

step_register :: proc(s: ^Sweep, kind: string, rt: ^Renderer) {
	before := sweep_before(s)
	err := register(s.r, kind, rt)
	if guard(s, err, before) {
		err = register(s.r, kind, rt)
	}
	testing.expect_value(s.t, err, Error.None)
}

step_open :: proc(s: ^Sweep) -> Host {
	before := sweep_before(s)
	h, err := open(s.r)
	if guard(s, err, before) {
		h, err = open(s.r)
	}
	testing.expect_value(s.t, err, Error.None)
	return h
}

step_report :: proc(s: ^Sweep, rev: u64, keys: []Key) {
	before := sweep_before(s)
	err := report(s.r, s.h, rev, keys)
	if guard(s, err, before) {
		err = report(s.r, s.h, rev, keys)
	}
	testing.expect_value(s.t, err, Error.None)
}

step_draw :: proc(s: ^Sweep, rev: u64, k: Key, a: runtime.Allocator, index: u64 = 0) {
	before := sweep_before(s)
	req := Request{width = 8, height = 6, index = index, allocator = a}
	res, err := render_element(s.r, Context{s.h, rev, k}, req)
	if err == .Out_Of_Memory {
		testing.expect_value(s.t, res.tag, Result_Tag.Empty)
		testing.expect(s.t, res.pdf.bitmap.pixels == nil)
	}
	if guard(s, err, before, true) {
		res, err = render_element(s.r, Context{s.h, rev, k}, req)
	}
	testing.expect_value(s.t, err, Error.None)
	result_destroy(&res)
}

run_registry_scenario :: proc(t: ^testing.T, f: ^Fault) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, f.backing)
	defer mem.tracking_allocator_destroy(&track)
	backing := f.backing
	f.backing = mem.tracking_allocator(&track)
	defer f.backing = backing
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r: Registry
	testing.expect_value(t, init(&r, fault_allocator(f)), Error.None)
	s := Sweep{t = t, f = f, r = &r, track = &track, probe = &p}
	step_register(&s, "a", (^Renderer)(rawptr(&rt)))
	step_register(&s, "b", (^Renderer)(rawptr(&rt)))
	before := sweep_before(&s)
	err := unregister(&r, "b")
	if guard(&s, err, before) { err = unregister(&r, "b") }
	testing.expect_value(t, err, Error.None)
	s.h = step_open(&s)
	k := [7]Key{}
	for i in 0 ..< 7 {
		k[i] = Key{u64(i), "a", "a payload long enough to matter"}
	}
	step_report(&s, 1, k[0:4])
	for i in 0 ..< 4 {
		step_draw(&s, 1, k[i], context.allocator)
	}
	step_report(&s, 1, []Key{k[1], k[3], k[4]}) // delete two mounted rows, add one cold key
	step_report(&s, 1, []Key{k[0], k[4]}) // undo one deletion, delete another mounted row
	many: [18]Key
	for i in 0 ..< len(many) { many[i] = Key{u64(100 + i), "a", "overflow"} }
	step_report(&s, 1, many[:])
	for key in many { step_draw(&s, 1, key, context.allocator) }
	step_report(&s, 1, nil) // overflow the bounded tombstone queue
	step_report(&s, 1, many[2:3]) // undo a retained tombstone
	step_report(&s, 2, k[5:7]) // higher revision: retire everything
	step_report(&s, 2, nil) // empty replacement
	h2 := step_open(&s)
	testing.expect_value(t, release(&r, s.h), Error.None)
	testing.expect_value(t, release(&r, h2), Error.None)
	testing.expect_value(t, destroy(&r), Error.None)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
	return s.ooms
}

run_pdf_scenario :: proc(t: ^testing.T, f: ^Fault) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, f.backing)
	defer mem.tracking_allocator_destroy(&track)
	backing := f.backing
	f.backing = mem.tracking_allocator(&track)
	defer f.backing = backing
	g: Pdf_Rig
	pdf_rig_setup(t, &g)
	a := fault_allocator(f)
	testing.expect_value(t, init(&g.r, a), Error.None)
	s := Sweep{t = t, f = f, r = &g.r, track = &track, fx = &g.fx}
	before := sweep_before(&s)
	err := register_pdf(&g.r, &g.pdf)
	if guard(&s, err, before) {
		err = register_pdf(&g.r, &g.pdf)
	}
	testing.expect_value(t, err, Error.None)
	s.h = step_open(&s)
	page_key := Key{1, "pdf-page", "doc.pdf#page=2&crop=0.25,0.5,0.75,1"}
	book_key := Key{2, "pdf-book", "doc.pdf#pages=1-2"}
	step_report(&s, 1, []Key{page_key, book_key})
	step_draw(&s, 1, page_key, a)
	step_draw(&s, 1, book_key, a, 0)
	step_draw(&s, 1, book_key, a, 1)
	// the provider balance holds after every possible failure of a mount or a draw
	testing.expect_value(t, g.fx.drops + 2, g.fx.issued) // two live leases remain
	step_report(&s, 1, nil) // two mounted deletions stay as tombstones
	step_report(&s, 2, []Key{page_key})
	testing.expect_value(t, release(&g.r, s.h), Error.None)
	testing.expect_value(t, g.fx.drops, g.fx.issued)
	ooms := s.ooms
	pdf_rig_free(t, &g)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
	return ooms
}

sweep :: proc(t: ^testing.T, name: string, scenario: proc(t: ^testing.T, f: ^Fault) -> int) {
	sites := 0
	for n in 1 ..= 4000 {
		f := Fault {
			backing = context.allocator,
			fail_at = n,
		}
		ooms := scenario(t, &f)
		if !f.hit {
			// ordinal n lies beyond the scenario: every earlier ordinal was exercised
			testing.expectf(t, sites > 0, "%s: no allocation site was exercised", name)
			fmt.printfln("element_host fault sweep %s: %d allocation sites", name, sites)
			return
		}
		sites += 1
		testing.expectf(t, ooms == 1, "%s: ordinal %d surfaced %d Out_Of_Memory results, want exactly 1", name, n, ooms)
	}
	testing.fail_now(t, "sweep did not terminate")
}

@(test)
fault_sweep_registry_open_and_report :: proc(t: ^testing.T) {
	sweep(t, "registry", run_registry_scenario)
}

@(test)
fault_sweep_pdf_mount_draw_and_crop :: proc(t: ^testing.T) {
	sweep(t, "pdf", run_pdf_scenario)
}

run_markdown_scenario :: proc(t: ^testing.T, f: ^Fault) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, f.backing)
	defer mem.tracking_allocator_destroy(&track)
	backing := f.backing
	f.backing = mem.tracking_allocator(&track)
	defer f.backing = backing
	bytes_before := track.current_memory_allocated
	md: Markdown
	input := "# t\n![[a.pdf#page=1]]\n```\n![[x.pdf]]\n```\n![[b.pdf]]\n日本語\n![[c.pdf#pages=2-3&view=catalog]]"
	err := markdown_init(&md, input, fault_allocator(f))
	ooms := 0
	if err == .Out_Of_Memory {
		ooms = 1
		testing.expect_value(t, track.current_memory_allocated, bytes_before)
		testing.expect(t, !md.ready)
		testing.expect(t, markdown_source(&md) == nil)
		f.fail_at = 0
		err = markdown_init(&md, input, fault_allocator(f))
	}
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(markdown_elements(&md)), 3)
	markdown_destroy(&md)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
	return ooms
}

@(test)
fault_sweep_markdown_conversion :: proc(t: ^testing.T) {
	sweep(t, "markdown", run_markdown_scenario)
}

@(test)
fault_sweep_request_allocator_never_leaks_on_cancelled_or_failed_results :: proc(t: ^testing.T) {
	// Failures of the output allocator inside crop copies: every ordinal of one draw.
	sites := 0
	completed := false
	for n in 1 ..= 64 {
		g: Pdf_Rig
		pdf_rig_init(t, &g)
		k := pdf_report(&g, "pdf-page", "doc.pdf#page=1&crop=0.25,0.25,0.75,0.75")
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		f := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		res, err := render_element(&g.r, Context{g.h, g.rev, k}, Request{width = 16, height = 16, allocator = fault_allocator(&f)})
		if !f.hit {
			testing.expect_value(t, err, Error.None)
			result_destroy(&res)
			testing.expect_value(t, track.current_memory_allocated, i64(0))
			testing.expect_value(t, len(track.bad_free_array), 0)
			mem.tracking_allocator_destroy(&track)
			pdf_rig_free(t, &g)
			completed = true
			break
		}
		sites += 1
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect_value(t, res.tag, Result_Tag.Empty)
		testing.expect(t, res.pdf.bitmap.pixels == nil)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.bad_free_array), 0)
		testing.expect_value(t, g.fx.drops, 1) // the failed first draw retired its lease
		f.fail_at = 0
		res, err = render_element(&g.r, Context{g.h, g.rev, k}, Request{width = 16, height = 16, allocator = fault_allocator(&f)})
		testing.expect_value(t, err, Error.None)
		result_destroy(&res)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		pdf_rig_free(t, &g)
	}
	testing.expect(t, completed && sites > 0, "request allocator sweep must fault at least one site and reach an unfaulted draw")
	fmt.printfln("element_host fault sweep request: %d allocation sites", sites)
}

// ---------------------------------------------------------------------------
// Retained bytes with an explicit tracking allocator.

@(test)
retained_bytes_shrink_to_current_data_and_tombstones_are_bounded :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r: Registry
	testing.expect_value(t, init(&r, a), Error.None)
	testing.expect_value(t, register(&r, "a", &rt), Error.None)
	h, _ := open(&r)
	baseline := track.current_memory_allocated
	// large to empty: a thousand cold keys with long payloads leave nothing behind
	big := make([]Key, 1000, context.temp_allocator)
	long := string(make([]u8, 512, context.temp_allocator))
	for i in 0 ..< len(big) {
		big[i] = Key{u64(i), "a", long}
	}
	testing.expect_value(t, report(&r, h, 1, big), Error.None)
	peak := track.current_memory_allocated
	testing.expect(t, peak > baseline + 1000 * 512)
	testing.expect_value(t, report(&r, h, 1, nil), Error.None)
	testing.expect_value(t, track.current_memory_allocated, baseline)
	// sixteen large tombstones are retained, the rest retired
	for i in 0 ..< 40 {
		k := Key{u64(i), "a", long}
		testing.expect_value(t, report(&r, h, 1, []Key{k}), Error.None)
		res, err := render_element(&r, Context{h, 1, k}, small_req())
		testing.expect_value(t, err, Error.None)
		result_destroy(&res)
	}
	testing.expect_value(t, report(&r, h, 1, nil), Error.None)
	snap, _ := inspect(&r, h)
	testing.expect_value(t, snap.fifo_len, TOMBSTONES)
	retained := track.current_memory_allocated - baseline
	testing.expect(t, retained >= i64(TOMBSTONES * 512))
	testing.expect(t, retained < i64(TOMBSTONES * 512 + 4096)) // 16 payloads plus slot bookkeeping
	// a new revision releases all of it
	testing.expect_value(t, report(&r, h, 2, nil), Error.None)
	testing.expect_value(t, track.current_memory_allocated, baseline)
	// long unique-id churn never grows the retained set
	for i in 0 ..< 200 {
		k := Key{u64(1000 + i), "a", long}
		testing.expect_value(t, report(&r, h, 2, []Key{k}), Error.None)
		res, _ := render_element(&r, Context{h, 2, k}, small_req())
		result_destroy(&res)
	}
	testing.expect(t, track.current_memory_allocated - baseline < i64(TOMBSTONES * 512 + 4096 + 1024))
	testing.expect_value(t, release(&r, h), Error.None)
	testing.expect_value(t, destroy(&r), Error.None)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
every_acquired_mount_has_one_eventual_release_across_failure_paths :: proc(t: ^testing.T) {
	p: Probe
	defer probe_free(&p)
	rt := make_renderer(&p)
	r: Registry
	testing.expect_value(t, init(&r, context.allocator), Error.None)
	_ = register(&r, "a", &rt)
	h, _ := open(&r)
	keys: [6]Key
	for i in 0 ..< 6 {
		keys[i] = Key{u64(i), "a", ""}
	}
	_ = report(&r, h, 1, keys[:])
	// a mix of failed first draws, failed mounts, cancelled draws and successes
	for i in 0 ..< 6 {
		p.fail_draw = .None
		p.fail_mount = .None
		p.cancel = nil
		switch i % 3 {
		case 0:
			p.fail_draw = .Backend
		case 1:
			p.fail_mount = .Unavailable
		case 2:
		}
		res, _ := render_element(&r, Context{h, 1, keys[i]}, small_req())
		result_destroy(&res)
		p.fail_draw = .None
		p.fail_mount = .None
		res, _ = render_element(&r, Context{h, 1, keys[i]}, small_req())
		result_destroy(&res)
	}
	_ = report(&r, h, 1, nil)
	testing.expect_value(t, destroy(&r), Error.None)
	// handles handed out == handles retired, each exactly once
	testing.expect_value(t, len(p.retired), int(p.next_handle))
	seen := make([]bool, int(p.next_handle) + 1, context.temp_allocator)
	for handle in p.retired {
		testing.expect(t, !seen[int(handle)])
		seen[int(handle)] = true
	}
}
