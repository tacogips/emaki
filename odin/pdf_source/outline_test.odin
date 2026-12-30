#+build darwin
#+test
package pdf_source

import pdf "../../vendor/odin-pdf"

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import "core:thread"
import "core:time"
import page "../page"
import fx "fixture"

// Both entry points, selected by a flag so every table runs on both paths.
Path :: enum u8 {
	Source,
	Bytes,
}

// Outline of `data` through the chosen path; the Source path opens and closes its own Source.
read_path :: proc(path: Path, data: []u8, budget: u64, allocator: runtime.Allocator) -> (Outline_Result, Outline_Status) {
	switch path {
	case .Bytes:
		return outline_bytes(data, budget, allocator)
	case .Source:
		s, err, res := open_bytes(data)
		if err != .None || res != .None {
			return {}, .Invalid_Document
		}
		defer close(&s)
		return outline(s, budget, allocator)
	}
	return {}, .Invalid_Document
}

expect_fixture_rows :: proc(t: ^testing.T, r: Outline_Result, loc := #caller_location) {
	rows := fx.OUTLINED_ROWS
	if !testing.expect_value(t, len(r.items), len(rows), loc) {
		return
	}
	for row, i in rows {
		item := r.items[i]
		testing.expect_value(t, item.title, row.title, loc)
		testing.expect_value(t, item.depth, row.depth, loc)
		testing.expect_value(t, item.page, row.page, loc)
		testing.expect_value(t, item.has_page, row.page != 0, loc)
	}
}

@(test)
outline_both_paths_return_fixed_rows :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	for path in Path {
		r, status := read_path(path, data, OUTLINE_UNLIMITED, context.allocator)
		testing.expect_value(t, status, Outline_Status.Ok)
		expect_fixture_rows(t, r)
		release_outline(&r)
		testing.expect(t, r.items == nil)
		release_outline(&r) // repeated release
		release_outline(nil)
		zero := Outline_Result{}
		release_outline(&zero)
	}
}

@(test)
outline_survives_overwrite_close_and_later_calls :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	s := open_ok(t, data)
	kept, status := outline(s)
	testing.expect_value(t, status, Outline_Status.Ok)
	bytes_kept, bstatus := outline_bytes(data)
	testing.expect_value(t, bstatus, Outline_Status.Ok)
	for i in 0 ..< len(data) {
		data[i] = 0xAA
	}
	close(&s)
	// A cleared handle is invalid at any budget; retained results are untouched.
	_, cleared := outline(s, 0)
	testing.expect_value(t, cleared, Outline_Status.Invalid_Document)
	_, again := outline_bytes(data)
	testing.expect_value(t, again, Outline_Status.Invalid_Document)
	expect_fixture_rows(t, kept)
	expect_fixture_rows(t, bytes_kept)
	release_outline(&kept)
	release_outline(&bytes_kept)
	release_outline(&kept)
}

@(test)
outline_without_outline_is_empty_success :: proc(t: ^testing.T) {
	data := fx.multi_page([]string{"Lean", "Second"}, 2)
	defer delete(data)
	for path in Path {
		r, status := read_path(path, data, OUTLINE_UNLIMITED, context.allocator)
		testing.expect_value(t, status, Outline_Status.Ok)
		testing.expect_value(t, len(r.items), 0)
		release_outline(&r)
	}
}

@(test)
outline_work_budget_fails_low_and_recovers :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	budgets := [?]u64{0, 1, 2}
	for path in Path {
		for budget in budgets {
			r: Outline_Result
			status: Outline_Status
			if path == .Bytes {
				r, status = outline_bytes(data, budget)
			} else {
				r, status = outline(s, budget)
			}
			testing.expect_value(t, status, Outline_Status.Work_Limit)
			testing.expect(t, r.items == nil && r.allocator == runtime.Allocator{})
			release_outline(&r)
		}
		// Recovery on the same inputs: nothing is retained between calls.
		for budget in ([?]u64{OUTLINE_UNLIMITED, max(u64) - 1, 64_000_000}) {
			r: Outline_Result
			status: Outline_Status
			if path == .Bytes {
				r, status = outline_bytes(data, budget)
			} else {
				r, status = outline(s, budget)
			}
			testing.expect_value(t, status, Outline_Status.Ok)
			expect_fixture_rows(t, r)
			release_outline(&r)
		}
	}
}

@(test)
outline_rejections_keep_their_class_at_every_budget :: proc(t: ^testing.T) {
	locked := fx.encrypted(true)
	defer delete(locked)
	unlocked := fx.encrypted(false)
	defer delete(unlocked)
	junk := []u8{'n', 'o', 't', ' ', 'a', ' ', 'p', 'd', 'f'}
	budgets := [?]u64{0, 1, OUTLINE_UNLIMITED}
	for budget in budgets {
		_, status := outline_bytes(junk, budget)
		testing.expect_value(t, status, Outline_Status.Invalid_Document)
		_, status = outline_bytes(nil, budget)
		testing.expect_value(t, status, Outline_Status.Invalid_Document)
		_, status = outline_bytes(locked, budget)
		testing.expect_value(t, status, Outline_Status.Locked)
		_, status = outline(Source{}, budget)
		testing.expect_value(t, status, Outline_Status.Invalid_Document)
	}
	// An unlocked encrypted document is admitted: no outline is an empty success.
	r, status := outline_bytes(unlocked)
	testing.expect_value(t, status, Outline_Status.Ok)
	testing.expect_value(t, len(r.items), 0)
	release_outline(&r)
}

@(test)
outline_status_tables_are_exhaustive_and_distinct :: proc(t: ^testing.T) {
	walk := [?]struct {
		in_:  pdf.Outline_Status,
		want: Outline_Status,
	}{{.Ok, .Ok}, {.Invalid, .Invalid_Document}, {.No_Memory, .Out_Of_Memory}, {.Entry_Limit, .Entry_Limit}, {.Byte_Limit, .Byte_Limit}, {.Work_Limit, .Work_Limit}, {.Overflow, .Overflow}}
	seen: [len(Outline_Status)]bool
	for row in walk {
		got := outline_walk_status(row.in_)
		testing.expect_value(t, got, row.want)
		testing.expect(t, !seen[got], "walk statuses map to distinct classes")
		seen[got] = true
	}
	testing.expect_value(t, len(walk), len(pdf.Outline_Status))
	load := [?]struct {
		in_:     pdf.Load_Status,
		want:    Outline_Status,
		proceed: bool,
	}{{.Ok, .Ok, true}, {.Invalid, .Invalid_Document, false}, {.Encrypted, .Locked, false}, {.No_Memory, .Backend, false}}
	testing.expect_value(t, len(load), len(pdf.Load_Status))
	for row in load {
		got, proceed := outline_load_status(row.in_)
		testing.expect_value(t, got, row.want)
		testing.expect_value(t, proceed, row.proceed)
	}
	// Only the load stage can say Locked or Backend; only the walk stage the rest.
	for row in walk {
		got := outline_walk_status(row.in_)
		testing.expect(t, got != .Locked && got != .Backend)
	}
}

// A fresh counting allocator per step, the Nth request refused. Works for both paths.
@(test)
outline_allocation_sweep_leaves_nothing :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	for path in Path {
		source_alloc: Counting
		src_allocator := counting_make(&source_alloc, 0)
		s: Source
		if path == .Source {
			var_s, err, res := open_bytes(data, src_allocator)
			testing.expect_value(t, err, Open_Error.None)
			testing.expect_value(t, res, page.Resource_Error.None)
			s = var_s
		}
		src_count, src_live := source_alloc.count, source_alloc.live
		done := false
		for fail_at in 1 ..= 4096 {
			c: Counting
			a := counting_make(&c, fail_at)
			r: Outline_Result
			status: Outline_Status
			if path == .Source {
				r, status = outline(s, OUTLINE_UNLIMITED, a)
			} else {
				r, status = outline_bytes(data, OUTLINE_UNLIMITED, a)
			}
			if c.count < fail_at {
				// The refusal was never reached: this is the first success.
				testing.expect_value(t, status, Outline_Status.Ok)
				expect_fixture_rows(t, r)
				testing.expect(t, cast(^Counting)r.allocator.data == &c)
				// Rows and each title are the only blocks left, all owned by `a`.
				testing.expect_value(t, c.live, len(r.items) + 1)
				release_outline(&r)
				testing.expect_value(t, c.live, 0)
				done = true
				break
			}
			testing.expect_value(t, status, Outline_Status.Out_Of_Memory)
			testing.expect(t, r.items == nil && r.allocator == runtime.Allocator{})
			testing.expect_value(t, c.live, 0)
			// Immediate retry on the same inputs succeeds.
			retry_alloc: Counting
			ra := counting_make(&retry_alloc, 0)
			var_r: Outline_Result
			var_status: Outline_Status
			if path == .Source {
				var_r, var_status = outline(s, OUTLINE_UNLIMITED, ra)
			} else {
				var_r, var_status = outline_bytes(data, OUTLINE_UNLIMITED, ra)
			}
			testing.expect_value(t, var_status, Outline_Status.Ok)
			expect_fixture_rows(t, var_r)
			release_outline(&var_r)
			testing.expect_value(t, retry_alloc.live, 0)
		}
		testing.expect(t, done, "the sweep reached a success")
		// The Source's own allocator saw nothing during any outline call.
		testing.expect_value(t, source_alloc.count, src_count)
		testing.expect_value(t, source_alloc.live, src_live)
		if path == .Source {
			close(&s)
			testing.expect_value(t, source_alloc.live, 0)
		}
	}
}

// A budget failure after the walk has started must hand back every scratch block it took from
// the caller's allocator, on both paths, and a rejection before the walk must not touch it.
@(test)
outline_work_limit_and_rejections_leave_caller_allocator_clean :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	locked := fx.encrypted(true)
	defer delete(locked)
	for path in Path {
		for budget in ([?]u64{0, 1, 2}) {
			c: Counting
			a := counting_make(&c, 0)
			r, status := read_path(path, data, budget, a)
			testing.expect_value(t, status, Outline_Status.Work_Limit)
			testing.expect(t, r.items == nil && r.allocator == runtime.Allocator{})
			testing.expect_value(t, c.live, 0)
		}
	}
	c: Counting
	a := counting_make(&c, 0)
	_, status := outline_bytes(locked, OUTLINE_UNLIMITED, a)
	testing.expect_value(t, status, Outline_Status.Locked)
	_, status = outline_bytes([]u8{'x'}, OUTLINE_UNLIMITED, a)
	testing.expect_value(t, status, Outline_Status.Invalid_Document)
	testing.expect_value(t, c.count, 0)
	testing.expect_value(t, c.live, 0)
}

Outline_Job :: struct {
	source: Source,
	rounds: int,
	ok:     bool,
	done:   bool,
	mode:   int, // 0 outline, 1 render, 2 first text access
}

// lifetime: the job belongs to the caller of outline_concurrent, which joins the worker before it returns.
outline_job_main :: proc(j: ^Outline_Job) {
	j.ok = true
	for _ in 0 ..< j.rounds {
		switch j.mode {
		case 0:
			r, status := outline(j.source)
			if status != .Ok || len(r.items) != 4 || r.items[1].title != fx.NESTED_TITLE {
				j.ok = false
			}
			release_outline(&r)
		case 1:
			bm, rerr, rres := page.page_source_render(page_source(j.source), 0, 90, 60, nil)
			if rerr.kind != .None || rres != .None {
				j.ok = false
			}
			page.bitmap_destroy(&bm)
		case 2:
			_, _, res := extract_page_text(j.source, 0)
			if res != .None {
				j.ok = false
			}
		}
	}
}

// Runs one worker per job over one source, two of each mode, four rounds each. Start number
// `deny` (from 1, 0 for none) is refused and ends the starts. Every started worker is joined
// before this returns.
outline_concurrent :: proc(source: Source, jobs: []Outline_Job, deny: int) -> (started, joined: int) {
	threads: [6]^thread.Thread
	for i in 0 ..< len(jobs) {
		jobs[i] = Outline_Job{source = source, rounds = 4, mode = i % 3}
		th: ^thread.Thread
		if deny != i + 1 {
			// lifetime: the worker borrows jobs[i] from the caller's frame and is joined below.
			th = thread.create_and_start_with_poly_data(&jobs[i], outline_job_main)
		}
		if th == nil {break}
		threads[i] = th
		started += 1
	}
	// Join every user before the caller closes the source.
	for th in threads[:started] {
		thread.destroy(th) // joins
		joined += 1
	}
	return
}

@(test)
outline_concurrent_with_render_and_text :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	jobs: [6]Outline_Job
	started, joined := outline_concurrent(s, jobs[:], 0)
	testing.expect_value(t, started, 6)
	testing.expect_value(t, joined, 6)
	for job in jobs {
		testing.expect(t, job.ok)
	}
}

@(test)
outline_concurrent_refused_start_joins_the_started_workers :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	for deny in 1 ..= 6 {
		s := open_ok(t, data)
		defer close(&s)
		jobs: [6]Outline_Job
		started, joined := outline_concurrent(s, jobs[:], deny)
		testing.expect_value(t, started, deny - 1)
		testing.expect_value(t, joined, deny - 1)
		for job, i in jobs {
			// A started worker completed; a refused or later one never ran.
			testing.expect_value(t, job.ok, i < deny - 1)
		}
	}
}

@(test)
outline_alone_leaves_lazy_text_untouched :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	st := state_of(s.state)
	r, status := outline(s)
	testing.expect_value(t, status, Outline_Status.Ok)
	release_outline(&r)
	testing.expect_value(t, st.kit_state, KIT_UNTRIED)
	testing.expect(t, st.document.kit == nil)
	// The borrow taken at open is the same document handle.
	testing.expect(t, st.outline_doc.cg == st.document.cg)
	_, _, res := extract_page_text(s, 0)
	testing.expect_value(t, res, page.Resource_Error.None)
	// After the lazy text field is written, the immutable borrow is unchanged and still walks.
	testing.expect(t, st.outline_doc.kit == nil)
	r, status = outline(s)
	testing.expect_value(t, status, Outline_Status.Ok)
	expect_fixture_rows(t, r)
	release_outline(&r)
}

// lifetime: the job lives in the test's frame, which joins the worker before it returns.
outline_late_job :: proc(j: ^Outline_Job) {
	time.sleep(200 * time.Millisecond) // a late start must not look like waiting
	r, status := outline(j.source)
	j.ok = status == .Ok && len(r.items) == 4 && r.items[1].title == fx.NESTED_TITLE
	release_outline(&r)
	intrinsics.atomic_store(&j.done, true)
}

@(test)
outline_waits_for_the_cg_lock :: proc(t: ^testing.T) {
	data := fx.outlined()
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	st := state_of(s.state)
	job := Outline_Job{source = s}
	lock_cg(st)
	// lifetime: job is in this frame, which joins the worker below
	th := thread.create_and_start_with_poly_data(&job, outline_late_job, context)
	if !testing.expect(t, th != nil, "outline thread") {
		unlock_cg(st)
		return
	}
	// Either the contention on the held lock is observed or outline returns without it. The
	// deadline only bounds a hang and is never a success.
	start := time.tick_now()
	for intrinsics.atomic_load(&st.outline_contended) == 0 && !intrinsics.atomic_load(&job.done) &&
	    time.tick_since(start) < 10 * time.Second {
		thread.yield()
	}
	testing.expect_value(t, intrinsics.atomic_load(&st.outline_contended), 1)
	testing.expect_value(t, intrinsics.atomic_load(&st.outline_entered), 0)
	testing.expect(t, !intrinsics.atomic_load(&job.done), "outline must wait for the CG lock")
	unlock_cg(st)
	thread.destroy(th) // joins
	testing.expect(t, job.done && job.ok)
	testing.expect_value(t, intrinsics.atomic_load(&st.outline_entered), 1)
	// The lock is released on every exit: a following call does not deadlock, nor a failing one.
	_, status := outline(s, 0)
	testing.expect_value(t, status, Outline_Status.Work_Limit)
	r, status2 := outline(s)
	testing.expect_value(t, status2, Outline_Status.Ok)
	release_outline(&r)
}
