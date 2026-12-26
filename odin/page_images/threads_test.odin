#+test
#+build darwin
package page_images

// Multi-threaded and replacement-failure tests:
//   * cancellation at every render barrier, delivered by a different thread that holds its
//     own retained token while the rendering thread is parked at the barrier;
//   * cancellation winning over a pending native failure at every acquisition site;
//   * allocation-failure sweep of OCR replacement with the old layer published and leased;
//   * coordinated writers, failing writers, readers and renderers over barriers, with leases
//     held across swaps and across close, released in varied orders on other threads.

import "base:intrinsics"
import "core:log"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import codec "../../vendor/gekko/image_codec"
import "../page"
import fx "fixtures"

// ---------------------------------------------------------------------------
// Cross-thread handshake

// A checkpoint of this package or one of Gekko's, polled through the same token.
@(private = "file")
Checkpoint :: union {
	Render_Stage,
	codec.Stage,
}

@(private = "file")
Handshake :: struct {
	stage:         Checkpoint,
	row:           int,
	reached:       int, // atomic: the rendering thread is parked at the barrier
	released:      int, // atomic: the canceller has cancelled
	fired:         int, // atomic: only the first matching barrier parks
	// One writer each, read only after the canceller is joined.
	render_timed_out:    bool, // written by the rendering thread
	canceller_timed_out: bool, // written by the canceller
	limit:         time.Duration, // zero: HANDSHAKE_TIMEOUT
	hold:          ^sync.Sema, // when set, the canceller waits for it before it cancels
	canceller_tid: int,
	render_tid:    int,
	token:         page.Cancel_Token, // the canceller's own retained handle
}

@(private = "file", thread_local)
current_handshake: ^Handshake

@(private = "file")
HANDSHAKE_TIMEOUT :: 10 * time.Second

@(private = "file")
handshake_expired :: proc(h: ^Handshake, start: time.Tick) -> bool {
	return time.tick_since(start) > (h.limit if h.limit > 0 else HANDSHAKE_TIMEOUT)
}

// Rendering thread: announce the barrier and park until the other thread has cancelled.
@(private = "file")
park_here :: proc(h: ^Handshake) {
	_, first := intrinsics.atomic_compare_exchange_strong(&h.fired, 0, 1)
	if !first {
		return
	}
	h.render_tid = sync.current_thread_id()
	intrinsics.atomic_store(&h.reached, 1)
	start := time.tick_now()
	for intrinsics.atomic_load(&h.released) == 0 {
		if handshake_expired(h, start) {
			h.render_timed_out = true
			return
		}
		sync.cpu_relax()
	}
}

@(private = "file")
barrier_hook :: proc(stage: Render_Stage, row: int) {
	h := current_handshake
	if h != nil && h.stage == Checkpoint(stage) && (stage != .Row || row == h.row) {
		park_here(h)
	}
}

@(private = "file")
codec_barrier_hook :: proc(stage: codec.Stage) {
	h := current_handshake
	if h != nil && h.stage == Checkpoint(stage) {
		park_here(h)
	}
}

// Runs before each read of the token: parks at the first poll after the injected failure.
@(private = "file")
fault_hook :: proc() {
	if h := current_handshake; h != nil && native_obs().fired {
		park_here(h)
	}
}

@(private = "file")
canceller_main :: proc(h: ^Handshake) {
	h.canceller_tid = sync.current_thread_id()
	start := time.tick_now()
	for intrinsics.atomic_load(&h.reached) == 0 {
		if handshake_expired(h, start) {
			h.canceller_timed_out = true
			intrinsics.atomic_store(&h.released, 1)
			page.cancel_token_release(&h.token)
			return
		}
		sync.cpu_relax()
	}
	if h.hold != nil {
		sync.sema_wait(h.hold)
	}
	page.cancel_token_cancel(h.token)
	page.cancel_token_release(&h.token)
	intrinsics.atomic_store(&h.released, 1)
}

@(private = "file")
Start_Thread :: proc(h: ^Handshake) -> ^thread.Thread

@(private = "file")
start_canceller_thread :: proc(h: ^Handshake) -> ^thread.Thread {
	// lifetime: h is in the frame of the test, which joins the canceller before it returns
	return thread.create_and_start_with_poly_data(h, canceller_main, context)
}

// Start a canceller that owns a retained copy of tok. Nil, with nothing retained, when there is no
// token or no thread: the caller must then install no hook, since nobody would release a barrier.
@(private = "file")
start_canceller :: proc(h: ^Handshake, tok: page.Cancel_Token, start: Start_Thread = start_canceller_thread) -> ^thread.Thread {
	if tok.cell == nil {
		return nil
	}
	h.token = page.cancel_token_retain(tok)
	th := start(h)
	if th == nil {
		page.cancel_token_release(&h.token)
	}
	return th
}

// Both deadlines, forced by events and not by scheduling, and both refused startups.
@(test)
test_handshake_timeouts_and_refused_start :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	tok, res := page.cancel_token_create(a)
	if !testing.expect_value(t, res, page.Resource_Error.None) {
		return
	}
	defer page.cancel_token_release(&tok)

	// The rendering side: the canceller is held until the renderer has given up.
	hold: sync.Sema
	render := Handshake{limit = time.Nanosecond, hold = &hold}
	// its own deadline for the barrier stays the long one until it has seen the renderer arrive
	canceller_view := render
	canceller_view.limit = 0
	canceller_view.reached = 1
	held := start_canceller(&canceller_view, tok)
	if !testing.expect(t, held != nil) {
		return
	}
	park_here(&render)
	testing.expect(t, render.render_timed_out)
	sync.sema_post(&hold)
	thread.destroy(held)
	testing.expect(t, !canceller_view.canceller_timed_out && page.cancel_token_is_cancelled(tok))

	// The cancelling side: nothing ever reaches the barrier.
	missed := Handshake{limit = time.Nanosecond}
	gave_up := start_canceller(&missed, tok)
	if !testing.expect(t, gave_up != nil) {
		return
	}
	thread.destroy(gave_up)
	testing.expect(t, missed.canceller_timed_out && !missed.render_timed_out && missed.released == 1 && missed.token.cell == nil)

	// Refused startup: no thread, or no token, retains nothing.
	refused := Handshake{}
	no_thread: Start_Thread = proc(h: ^Handshake) -> ^thread.Thread {return nil}
	testing.expect(t, start_canceller(&refused, tok, no_thread) == nil && refused.token.cell == nil)
	testing.expect(t, start_canceller(&refused, {}) == nil && refused.token.cell == nil)
}

@(test)
test_cancellation_at_every_barrier :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "cancel")
	defer scratch_destroy(&s)
	png := fx.png_solid(8, 8, 1, 2, 3, 255)
	defer delete(png)
	deck, _ := deck_open([]string{scratch_write(&s, "p.png", png)}, a)
	defer deck_destroy(&deck)
	src := deck_source(deck)
	defer native_reset()
	defer render_barrier = nil
	defer current_handshake = nil
	base := len(tr.allocation_map)
	// Gekko's After_Decode is directly before the allocation.
	stages := [?]Checkpoint {
		Render_Stage.Entry,
		codec.Stage.Entry,
		codec.Stage.After_Source,
		codec.Stage.After_Decode,
		codec.Stage.After_Draw,
		codec.Stage.Publish,
		Render_Stage.Row,
		Render_Stage.Before_Transfer,
	}
	for stage in stages {
		for row in ([]int{0, 3, 7}) {
			if stage != Checkpoint(Render_Stage.Row) && row != 0 {
				continue
			}
			tok, tres := page.cancel_token_create(a)
			if !testing.expect_value(t, tres, page.Resource_Error.None) {
				return
			}
			h := Handshake {
				stage = stage,
				row   = row,
			}
			canceller := start_canceller(&h, tok)
			if !testing.expect(t, canceller != nil, "no canceller thread") {
				page.cancel_token_release(&tok)
				return
			}
			worker := page.cancel_token_retain(tok) // the renderer's own handle
			current_handshake = &h
			render_barrier = barrier_hook
			native_reset()
			native_barrier(codec_barrier_hook)
			bm, rerr, res := page.page_source_render(src, 0, 8, 8, &worker, a)
			render_barrier = nil
			current_handshake = nil
			thread.destroy(canceller) // joins
			testing.expectf(t, !h.render_timed_out && !h.canceller_timed_out && intrinsics.atomic_load(&h.reached) == 1, "stage %v row %d: barrier never reached or canceller timed out", stage, row)
			testing.expectf(t, h.canceller_tid != 0 && h.canceller_tid != h.render_tid, "stage %v: cancelled on the rendering thread (%d vs %d)", stage, h.canceller_tid, h.render_tid)
			testing.expectf(t, rerr.kind == .Cancelled && res == .None && bm.pixels == nil && len(rerr.message) == 0, "stage %v row %d: kind=%v res=%v", stage, row, rerr.kind, res)
			testing.expect(t, page.cancel_token_is_cancelled(worker))
			page.cancel_token_release(&worker)
			page.cancel_token_release(&tok)
			testing.expect_value(t, native_balance(), 0)
			testing.expectf(t, len(tr.allocation_map) == base, "stage %v leaked (live allocations %d, expected %d)", stage, len(tr.allocation_map), base)
		}
	}
}

// A native failure and a cancellation are pending together: cancellation wins at every
// acquisition site, and no native object or byte is left behind.
@(test)
test_cancellation_beats_native_failure :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "cancel-fault")
	defer scratch_destroy(&s)
	png := fx.png_solid(3, 3, 1, 2, 3, 255)
	defer delete(png)
	deck, _ := deck_open([]string{scratch_write(&s, "p.png", png)}, a)
	defer deck_destroy(&deck)
	src := deck_source(deck)
	defer native_reset()
	defer poll_hook = nil
	defer current_handshake = nil
	native_reset()
	bm0, e0, r0 := page.page_source_render(src, 0, 3, 3, nil, a)
	testing.expect(t, e0.kind == .None && r0 == .None)
	page.bitmap_destroy(&bm0)
	clean := native_obs()
	sites := 0
	base := len(tr.allocation_map)
	for site in codec.Site {
		if clean.reached[site] == 0 {
			continue
		}
		sites += 1
		// control: the same failure without a cancellation is a Backend error
		native_reset()
		native_arm(site)
		_, plain, pres := page.page_source_render(src, 0, 3, 3, nil, a)
		testing.expectf(t, plain.kind == .Backend && pres == .None, "%v control: kind=%v res=%v", site, plain.kind, pres)
		page.render_error_destroy(&plain)

		// the cancel arrives, from another thread, at the moment the failure is reported
		tok, tres := page.cancel_token_create(a)
		if !testing.expect_value(t, tres, page.Resource_Error.None) {
			return
		}
		h := Handshake{}
		canceller := start_canceller(&h, tok)
		if !testing.expect(t, canceller != nil, "no canceller thread") {
			page.cancel_token_release(&tok)
			return
		}
		worker := page.cancel_token_retain(tok)
		current_handshake = &h
		poll_hook = fault_hook
		native_reset()
		native_arm(site)
		bm, rerr, res := page.page_source_render(src, 0, 3, 3, &worker, a)
		poll_hook = nil
		current_handshake = nil
		thread.destroy(canceller) // joins
		testing.expectf(t, !h.render_timed_out && !h.canceller_timed_out && h.reached == 1, "%v: the failure was never reached", site)
		testing.expectf(t, rerr.kind == .Cancelled && res == .None && bm.pixels == nil && len(rerr.message) == 0, "%v: kind=%v res=%v (cancellation must beat the native failure)", site, rerr.kind, res)
		page.cancel_token_release(&worker)
		page.cancel_token_release(&tok)
		testing.expectf(t, native_balance() == 0, "%v leaked %d native objects", site, native_balance())
		testing.expectf(t, len(tr.allocation_map) == base, "%v leaked memory", site)
	}
	testing.expect_value(t, sites, 9)
}

// ---------------------------------------------------------------------------
// OCR replacement under allocation failure

@(test)
test_alloc_failure_ocr_replacement :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	f: Fail_Alloc
	a := begin_track(&tr, fail_alloc_make(&f, context.allocator))
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "oom-replace")
	defer scratch_destroy(&s)
	png := fx.png_solid(12, 16, 1, 2, 3, 255)
	defer delete(png)
	arm(&f, 0)
	deck, derr := deck_open([]string{scratch_write(&s, "p.png", png)}, a)
	testing.expect(t, error_is_ok(derr))
	defer deck_destroy(&deck)
	src := deck_source(deck)
	doc_a, _ := parse_ocr_sidecar(REPEATED_JSON)
	doc_b, _ := parse_ocr_sidecar(JAPANESE_JSON)
	defer ocr_destroy(&doc_a)
	defer ocr_destroy(&doc_b)

	// generation A published and leased
	arm(&f, 0)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc_a.view)))
	held, present, hres := page.page_source_text_layer(src, 0, a)
	testing.expect(t, present && hres == .None)
	defer page.text_layer_lease_release(&held)
	live_with_a := len(tr.allocation_map)

	// measure a successful replacement, then restore A (B is unleased and frees at once)
	arm(&f, 0)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc_b.view)))
	n := f.calls
	testing.expect(t, n > 0)
	arm(&f, 0)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc_a.view)))
	// The held snapshot (displaced by B) and the new A' are both live now; B was freed.
	live_two_a := len(tr.allocation_map)
	testing.expect(t, live_two_a > live_with_a)

	for k in 1 ..= n {
		arm(&f, k)
		err := deck_attach_ocr(deck, 0, doc_b.view)
		testing.expectf(t, f.failed, "injection %d of %d never happened", k, n)
		testing.expectf(t, err.res == .Out_Of_Memory && err.status == .None, "injection %d gave %v", k, err)
		testing.expectf(t, len(tr.allocation_map) == live_two_a, "injection %d changed live allocations %d -> %d", k, live_two_a, len(tr.allocation_map))
		meta, _ := page.page_source_page_meta(src, 0)
		testing.expectf(t, meta.kind.has_ocr, "injection %d dropped the published layer", k)
		cur, cp, cres := page.page_source_text_layer(src, 0, a)
		testing.expect(t, cp && cres == .None)
		testing.expectf(t, cur.layer.blocks[0].text == "猫 猫" && len(cur.layer.blocks[0].words) == 2 && cur.layer.blocks[0].words[1].start == 4, "injection %d: current layer is not generation A", k)
		testing.expectf(t, held.layer.blocks[0].text == "猫 猫" && held.layer.blocks[0].words[1].end == 7, "injection %d: the held lease changed", k)
		testing.expectf(t, len(tr.allocation_map) == live_two_a, "injection %d: acquisition allocated", k)
		page.text_layer_lease_release(&cur)
		testing.expectf(t, len(tr.allocation_map) == live_two_a, "injection %d: release freed the shared snapshot", k)
	}
	// retry with allocation enabled publishes B cleanly; the held A lease is still intact
	arm(&f, 0)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc_b.view)))
	cur, cp, _ := page.page_source_text_layer(src, 0, a)
	testing.expect(t, cp)
	testing.expect_value(t, cur.layer.blocks[0].text, "猫です。犬です。")
	testing.expect_value(t, cur.layer.blocks[0].words[1].start, uint(12))
	testing.expect_value(t, held.layer.blocks[0].text, "猫 猫")
	page.text_layer_lease_release(&cur)
}

// ---------------------------------------------------------------------------
// Coordinated concurrency

@(private = "file")
Barrier :: struct {
	n:       int,
	arrived: int, // atomic
	phase:   int, // atomic
}

@(private = "file")
barrier_wait :: proc(b: ^Barrier) {
	phase := intrinsics.atomic_load(&b.phase)
	if intrinsics.atomic_add(&b.arrived, 1) + 1 == b.n {
		intrinsics.atomic_store(&b.arrived, 0)
		intrinsics.atomic_add(&b.phase, 1)
		return
	}
	start := time.tick_now()
	for intrinsics.atomic_load(&b.phase) == phase {
		if time.tick_since(start) > 30 * time.Second {
			return // a stuck peer is reported through the failure count by its own checks
		}
		sync.cpu_relax()
	}
}

@(private = "file")
Role :: enum {
	Writer,
	Failing_Writer,
	Reader,
	Renderer,
}

@(private = "file")
HOLD_PER_READER :: 4
@(private = "file")
READERS :: 2
@(private = "file")
EPOCHS :: 20
@(private = "file")
ITERS :: 12

@(private = "file")
Env :: struct {
	deck:     Deck,
	docs:     [2]^Ocr_Doc,
	bar:      Barrier,
	failed:   int, // atomic
	renders:  int, // atomic
	checks:   int, // atomic
	held:     [READERS * HOLD_PER_READER]page.Text_Layer_Lease,
	held_gen: [READERS * HOLD_PER_READER]int,
	held_set: [READERS * HOLD_PER_READER]bool,
}

@(private = "file")
Thread_Arg :: struct {
	env:  ^Env,
	role: Role,
	id:   int,
}

@(private = "file")
fail :: proc(e: ^Env) {
	intrinsics.atomic_add(&e.failed, 1)
}

// 0 = generation A, 1 = generation B, -1 = not a whole snapshot of either: text, word
// ranges and word boxes must all belong to the same generation.
@(private = "file")
snapshot_gen :: proc(e: ^Env, layer: page.Text_Layer) -> int {
	if len(layer.blocks) != 1 {
		return -1
	}
	b := layer.blocks[0]
	for g in 0 ..< 2 {
		view := e.docs[g].view
		if len(view.blocks) != 1 || b.text != view.blocks[0].text || len(b.words) != len(view.blocks[0].words) {
			continue
		}
		whole := true
		for w, i in b.words {
			expected := view.blocks[0].words[i]
			// the byte range must lie inside the text and spell the expected word
			if w.start > w.end || w.end > uint(len(b.text)) || w.rect != expected.rect || b.text[w.start:w.end] != expected.text {
				whole = false
			}
		}
		if whole {
			return g
		}
	}
	return -1
}

@(private = "file")
check_lease :: proc(e: ^Env, l: page.Text_Layer_Lease, want := -1) -> int {
	g := snapshot_gen(e, l.layer)
	if g < 0 || (want >= 0 && g != want) {
		fail(e)
	}
	intrinsics.atomic_add(&e.checks, 1)
	return g
}

@(private = "file")
writer_role :: proc(e: ^Env, id: int) {
	barrier_wait(&e.bar)
	for epoch in 0 ..< EPOCHS {
		for i in 0 ..< ITERS {
			err := deck_attach_ocr(e.deck, 0, e.docs[(epoch + i + id) % 2].view)
			if !error_is_ok(err) {
				fail(e)
			}
		}
		barrier_wait(&e.bar)
	}
}

@(private = "file")
failing_writer_role :: proc(e: ^Env) {
	words1, words2: [1]Ocr_Word
	blocks1, blocks2: [1]Ocr_Block
	bad := single_view(page.Norm_Rect{5, 0, 4, 1}, &words1, &blocks1) // reversed box
	mismatch := single_view(page.Norm_Rect{1, 1, 2, 2}, &words2, &blocks2)
	mismatch.page_width = 13
	barrier_wait(&e.bar)
	for _ in 0 ..< EPOCHS {
		for _ in 0 ..< ITERS {
			if deck_attach_ocr(e.deck, 0, bad).status != .Geometry {
				fail(e)
			}
			if deck_attach_ocr(e.deck, 0, mismatch).status != .Dimension_Mismatch {
				fail(e)
			}
			if deck_attach_ocr(e.deck, 7, bad).status != .Bad_Page {
				fail(e)
			}
			// a failed swap never exposes anything but a whole earlier generation
			l, present, res := page.page_source_text_layer(deck_source(e.deck), 0)
			if !present || res != .None {
				fail(e)
			} else {
				check_lease(e, l)
			}
			page.text_layer_lease_release(&l)
		}
		barrier_wait(&e.bar)
	}
}

@(private = "file")
reader_role :: proc(e: ^Env, id: int) {
	src := deck_source(e.deck)
	barrier_wait(&e.bar)
	for epoch in 0 ..< EPOCHS {
		for _ in 0 ..< ITERS {
			lease, present, res := page.page_source_text_layer(src, 0)
			if !present || res != .None {
				fail(e)
			} else {
				check_lease(e, lease)
			}
			page.text_layer_lease_release(&lease)
			meta, ok := page.page_source_page_meta(src, 0)
			if !ok || !meta.kind.has_ocr || meta.width != 12 || meta.height != 16 {
				fail(e)
			}
			m, mres := page.find_text(src, "猫")
			if mres != .None {
				fail(e)
			}
			switch len(m.items) {
			case 2:
				if m.items[0].start != 0 || m.items[0].end != 3 || m.items[1].start != 4 || m.items[1].end != 7 {
					fail(e)
				}
			case 1:
				if m.items[0].start != 0 || m.items[0].end != 3 {
					fail(e)
				}
			case:
				fail(e)
			}
			for item in m.items {
				if len(item.rects) != 1 {
					fail(e)
				}
			}
			page.match_list_destroy(&m)
			// a lasso over the first word works on whichever whole snapshot was leased
			sl, sp, sres := page.page_source_text_layer(src, 0)
			if sp && sres == .None {
				poly := [4]page.Norm_Pt{{500, 500}, {2500, 500}, {2500, 2500}, {500, 2500}}
				sel, sok, selres := page.select_lasso(sl.layer, nil, poly[:], page.Lasso_Ctx{})
				if selres != .None || !sok || len(sel.text) < 3 || sel.text[:3] != "猫" {
					fail(e)
				}
				page.selection_destroy(&sel)
			} else {
				fail(e)
			}
			page.text_layer_lease_release(&sl)
		}
		// keep a few leases from different epochs; verify every held one after each epoch
		slot := id * HOLD_PER_READER + epoch / 5
		if epoch % 5 == 0 && epoch / 5 < HOLD_PER_READER {
			l, present, res := page.page_source_text_layer(src, 0)
			if present && res == .None {
				e.held[slot] = l
				e.held_gen[slot] = check_lease(e, l)
				e.held_set[slot] = true
			} else {
				fail(e)
			}
		}
		for j in 0 ..< HOLD_PER_READER {
			s := id * HOLD_PER_READER + j
			if e.held_set[s] {
				check_lease(e, e.held[s], e.held_gen[s])
			}
		}
		barrier_wait(&e.bar)
	}
}

@(private = "file")
renderer_role :: proc(e: ^Env, id: int) {
	src := deck_source(e.deck)
	barrier_wait(&e.bar)
	for _ in 0 ..< EPOCHS {
		for _ in 0 ..< ITERS / 2 {
			bm, rerr, res := page.page_source_render(src, 0, 6, 8, nil)
			good := rerr.kind == .None && res == .None && len(bm.pixels) == 6 * 8 * 4
			if good {
				for i in 0 ..< 6 * 8 {
					if bm.pixels[i * 4] != 1 || bm.pixels[i * 4 + 1] != 2 || bm.pixels[i * 4 + 2] != 3 || bm.pixels[i * 4 + 3] != 255 {
						good = false
					}
				}
			}
			if !good {
				fail(e)
			}
			intrinsics.atomic_add(&e.renders, 1)
			page.bitmap_destroy(&bm)
			page.render_error_destroy(&rerr)
		}
		barrier_wait(&e.bar)
	}
}

// Started threads wait here until their whole group exists. A refused start aborts the group,
// so no barrier is ever entered short of a thread. The fixture owns it and joins before it ends.
@(private = "file")
Start_Gate :: struct {
	sema:  sync.Sema,
	abort: bool, // atomic: written before the posts
}

@(private = "file")
gate_wait :: proc(g: ^Start_Gate) -> (go: bool) {
	sync.sema_wait(&g.sema)
	return !intrinsics.atomic_load(&g.abort)
}

@(private = "file")
gate_open :: proc(g: ^Start_Gate, started: int, abort: bool) {
	intrinsics.atomic_store(&g.abort, abort)
	sync.sema_post(&g.sema, started)
}

@(private = "file")
Role_Job :: struct {
	env:  ^Env,
	gate: ^Start_Gate,
	role: Role,
	id:   int,
}

@(private = "file")
role_main :: proc(job: Role_Job) {
	if !gate_wait(job.gate) {
		return
	}
	switch job.role {
	case .Writer:
		writer_role(job.env, job.id)
	case .Failing_Writer:
		failing_writer_role(job.env)
	case .Reader:
		reader_role(job.env, job.id)
	case .Renderer:
		renderer_role(job.env, job.id)
	}
}

// Post-close release: each thread verifies its leases, then drops them in its own order.
@(private = "file")
Release_Job :: struct {
	env:   ^Env,
	gate:  ^Start_Gate,
	start: ^Barrier,
	order: [3]int,
	count: int,
}

@(private = "file")
release_main :: proc(job: Release_Job) {
	if !gate_wait(job.gate) {
		return
	}
	barrier_wait(job.start)
	order := job.order
	for i in order[:job.count] {
		check_lease(job.env, job.env.held[i], job.env.held_gen[i])
		page.text_layer_lease_release(&job.env.held[i])
		job.env.held_set[i] = false
	}
}

// What a run refuses. Starts are counted from one; zero refuses none.
@(private = "file")
Plan :: struct {
	refuse_role:     int,
	refuse_releaser: int,
	setup:           ^Fail_Alloc, // armed for the setup only; nil denies nothing
}

@(private = "file")
Stage :: enum {
	Complete,
	Setup_Refused,
	Role_Refused,
	Releaser_Refused,
}

@(private = "file")
Outcome :: struct {
	stage:           Stage,
	started:         int, // threads of the refused group that did start, all joined
	bar_entries:     int, // arrivals and phases of the role barrier after a refused role
	setup_requests:  int,
}

@(private = "file")
ROLE_COUNT :: 7
@(private = "file")
RELEASER_COUNT :: 3

// The held snapshots outlive the deck only if something besides the fixture is still live.
@(private = "file")
snapshots_survive :: proc(live, fixture: int) -> bool {
	return live > fixture
}

// One whole run under the plan. Every exit joins what it started, releases every lease and
// closes the deck, so the caller's tracking allocator must end empty.
@(private = "file")
concurrency :: proc(t: ^testing.T, a: mem.Allocator, tr: ^mem.Tracking_Allocator, path: string, plan: Plan) -> (out: Outcome) {
	out.stage = .Setup_Refused
	doc_a, aerr := parse_ocr_sidecar(REPEATED_JSON, a)
	defer ocr_destroy(&doc_a)
	if !error_is_ok(aerr) {
		return
	}
	doc_b, berr := parse_ocr_sidecar(JAPANESE_JSON, a)
	defer ocr_destroy(&doc_b)
	if !error_is_ok(berr) {
		return
	}
	// lifetime: env is freed here, after the threads of both groups are joined
	env, eerr := new(Env, a)
	if eerr != nil || env == nil {
		return
	}
	defer free(env, a)
	// Leases that no releaser took are dropped here, after the joins and before env is freed.
	defer for i in 0 ..< len(env.held) {
		if env.held_set[i] {
			page.text_layer_lease_release(&env.held[i])
		}
	}
	// The parsed documents and env share the tracker with the deck and stay until the return.
	fixture_blocks := len(tr.allocation_map)
	derr: Error
	env.deck, derr = deck_open([]string{path}, a)
	defer deck_destroy(&env.deck)
	if !error_is_ok(derr) {
		return
	}
	env.docs = {&doc_a, &doc_b}
	if !error_is_ok(deck_attach_ocr(env.deck, 0, doc_a.view)) {
		return
	}
	if plan.setup != nil {
		out.setup_requests = plan.setup.calls
		plan.setup.fail_at = 0 // the threads allocate freely
	}

	roles := [ROLE_COUNT]Role_Job{
		{role = .Writer, id = 0},
		{role = .Writer, id = 1},
		{role = .Failing_Writer},
		{role = .Reader, id = 0},
		{role = .Reader, id = 1},
		{role = .Renderer, id = 0},
		{role = .Renderer, id = 1},
	}
	env.bar.n = len(roles)
	gate: Start_Gate
	threads: [ROLE_COUNT]^thread.Thread
	started := 0
	for role, i in roles {
		job := role
		job.env, job.gate = env, &gate
		if i + 1 != plan.refuse_role {
			// lifetime: env and gate are in this frame, which joins every started thread below
			threads[i] = thread.create_and_start_with_poly_data(job, role_main)
		}
		if threads[i] == nil {
			break
		}
		started += 1
	}
	gate_open(&gate, started, started != len(roles))
	for th in threads[:started] {
		thread.destroy(th) // joins
	}
	if started != len(roles) {
		out.stage, out.started = .Role_Refused, started
		out.bar_entries = intrinsics.atomic_load(&env.bar.arrived) + intrinsics.atomic_load(&env.bar.phase)
		return
	}
	testing.expect_value(t, intrinsics.atomic_load(&env.failed), 0)
	testing.expect_value(t, intrinsics.atomic_load(&env.renders), 2 * EPOCHS * (ITERS / 2))
	testing.expect(t, intrinsics.atomic_load(&env.checks) > 0)

	// Leases taken at different epochs must each be a whole generation (checked by
	// check_lease). Which generations they are depends on thread timing, so only "at least one
	// recorded" is asserted: requiring both A and B would make this test flaky.
	seen := [2]bool{}
	held_count := 0
	for i in 0 ..< len(env.held) {
		testing.expectf(t, env.held_set[i], "held slot %d was never filled", i)
		if env.held_set[i] {
			held_count += 1
			testing.expectf(t, env.held_gen[i] == 0 || env.held_gen[i] == 1, "held slot %d recorded generation %d", i, env.held_gen[i])
			if env.held_gen[i] == 0 || env.held_gen[i] == 1 {
				seen[env.held_gen[i]] = true
			}
		}
	}
	testing.expect_value(t, held_count, READERS * HOLD_PER_READER)
	testing.expectf(t, seen[0] || seen[1], "no held generation was recorded")

	// close while 8 leases are still held: each snapshot stays whole and alive
	deck_destroy(&env.deck)
	live_after_close := len(tr.allocation_map)
	log.infof("blocks: fixture %d, after close %d", fixture_blocks, live_after_close)
	// Equality must fail: a count of the fixture alone says no snapshot survived.
	testing.expect(t, !snapshots_survive(fixture_blocks, fixture_blocks), "the fixture alone counted as a snapshot")
	if !testing.expectf(t, snapshots_survive(live_after_close, fixture_blocks), "no snapshot outlived the deck: %d blocks, fixture %d", live_after_close, fixture_blocks) {
		return // the leases are not read
	}

	// release from three threads in varied orders (forward, reverse, interleaved):
	// slots 0..3 are the first reader's leases (oldest epoch first), 4..7 the second's;
	// each thread drops an interleaving of old and new leases in its own order
	releases := [RELEASER_COUNT]Release_Job{
		{order = {0, 3, 6}, count = 3},
		{order = {7, 4, 1}, count = 3},
		{order = {5, 2, 0}, count = 2},
	}
	testing.expect_value(t, releases[0].count + releases[1].count + releases[2].count, len(env.held))
	release_gate: Start_Gate
	start := Barrier {
		n = RELEASER_COUNT,
	}
	releasers: [RELEASER_COUNT]^thread.Thread
	started = 0
	for release, i in releases {
		job := release
		job.env, job.gate, job.start = env, &release_gate, &start
		if i + 1 != plan.refuse_releaser {
			// lifetime: env, the gate and the barrier are in this frame, which joins below
			releasers[i] = thread.create_and_start_with_poly_data(job, release_main)
		}
		if releasers[i] == nil {
			break
		}
		started += 1
	}
	gate_open(&release_gate, started, started != len(releases))
	for th in releasers[:started] {
		thread.destroy(th) // joins
	}
	if started != len(releases) {
		out.stage, out.started = .Releaser_Refused, started
		return
	}
	testing.expect_value(t, intrinsics.atomic_load(&env.failed), 0)
	// Every releaser joined: the snapshots are gone and only the fixture is left.
	log.infof("blocks: fixture %d, after release %d", fixture_blocks, len(tr.allocation_map))
	testing.expect_value(t, len(tr.allocation_map), fixture_blocks)
	out.stage = .Complete
	return
}

// The deck image for a concurrency run; the caller removes it with the scratch directory.
@(private = "file")
concurrency_page :: proc(s: ^Scratch) -> string {
	png := fx.png_solid(12, 16, 1, 2, 3, 255)
	defer delete(png)
	return scratch_write(s, "p.png", png)
}

@(test)
test_concurrent_readers_and_writers :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "race")
	defer scratch_destroy(&s)
	out := concurrency(t, a, &tr, concurrency_page(&s), {})
	testing.expect_value(t, out.stage, Stage.Complete)
	// every generation reclaimed; end_track also requires zero bad (double or unknown) frees
	log.infof("blocks after cleanup: %d, bad frees: %d", len(tr.allocation_map), len(tr.bad_free_array))
	testing.expect_value(t, len(tr.allocation_map), 0)
	testing.expect_value(t, len(tr.bad_free_array), 0)
}

// Each of the seven role starts and three releaser starts refused in turn.
@(test)
test_concurrency_refused_starts :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "race-refused")
	defer scratch_destroy(&s)
	path := concurrency_page(&s)
	for k in 1 ..= ROLE_COUNT {
		out := concurrency(t, a, &tr, path, {refuse_role = k})
		testing.expectf(t, out.stage == .Role_Refused && out.started == k - 1 && out.bar_entries == 0,
			"role %d refused: %v", k, out)
		testing.expectf(t, len(tr.allocation_map) == 0, "role %d refused: %d blocks live", k, len(tr.allocation_map))
		log.infof("role %d refused: %v, %d blocks live", k, out.stage, len(tr.allocation_map))
	}
	for k in 1 ..= RELEASER_COUNT {
		out := concurrency(t, a, &tr, path, {refuse_releaser = k})
		testing.expectf(t, out.stage == .Releaser_Refused && out.started == k - 1, "releaser %d refused: %v", k, out)
		testing.expectf(t, len(tr.allocation_map) == 0, "releaser %d refused: %d blocks live", k, len(tr.allocation_map))
		log.infof("releaser %d refused: %v, %d blocks live", k, out.stage, len(tr.allocation_map))
	}
}

// Each allocation request of the setup refused in turn: no thread starts and nothing stays.
@(test)
test_concurrency_refused_setup_allocations :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	f: Fail_Alloc
	a := begin_track(&tr, fail_alloc_make(&f, context.allocator))
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "race-oom")
	defer scratch_destroy(&s)
	path := concurrency_page(&s)
	arm(&f, 0)
	// A refused first role stops the control right after the setup, whose requests it counts.
	control := concurrency(t, a, &tr, path, {refuse_role = 1, setup = &f})
	testing.expect_value(t, control.stage, Stage.Role_Refused)
	if !testing.expect(t, control.setup_requests > 0) {
		return
	}
	for k in 1 ..= control.setup_requests {
		arm(&f, k)
		out := concurrency(t, a, &tr, path, {refuse_role = 1, setup = &f})
		testing.expectf(t, f.failed, "setup request %d never happened", k)
		testing.expectf(t, out.stage == .Setup_Refused, "setup request %d refused: %v", k, out)
		testing.expectf(t, len(tr.allocation_map) == 0, "setup request %d refused: %d blocks live", k, len(tr.allocation_map))
	}
}
