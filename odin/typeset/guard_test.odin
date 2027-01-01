#+test
#+build darwin
package typeset

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import m "../markup"
import mc "../markup_cache"

foreign import libsystem "system:System"
foreign libsystem {
	@(link_name = "mach_timebase_info")
	test_timebase :: proc "c" (scale: ^[2]u32) -> i32 ---
}

@(test)
a_missing_last_page_is_refused :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok do return
	doc, source, parsed := parse_fixture(t, "pagebreak.typ", .Typst)
	if !parsed do return
	defer delete(source)
	defer m.destroy(&doc)
	tamper := Tamper{kind = "missing", page = 2}
	// lifetime: tamper belongs to this call and is borrowed by before_collect.
	r := direct(&cfg, &doc, 0, Hooks{data = &tamper, before_collect = tamper_output})
	defer m.result_destroy(&r.res)
	testing.expect_value(t, m.view(&r.res).status, m.Status.Invalid_Result)
	testing.expect_value(t, r.info.pages, 0)
	testing.expect_value(t, detail_message(&r.detail), "the compiler wrote 1 of 2 pages")
}

@(test)
page_sets_must_be_complete :: proc(t: ^testing.T) {
	for name in ([?]string{"page-01-of-2.png", "page-1-of-0.png", "page-1-of-1000000000.png", "page-1.png", "notes.txt"}) {
		_, _, ok := page_name(name)
		testing.expectf(t, !ok, "%q parsed", name)
	}
	page, total, parsed := page_name("page-32-of-33.png")
	testing.expect(t, parsed && page == 32 && total == 33)
	Cases :: struct { pages, totals: []u64, ok: bool }
	for c in ([?]Cases {
		{{1}, {1}, true}, {{1}, {2}, false}, {{1, 3}, {3, 3}, false},
		{{1, 1}, {2, 2}, false}, {{1, 2}, {2, 3}, false}, {{1}, {0}, false},
		{{1}, {33}, false}, {{}, {}, false}, {{1}, {}, false},
	}) {
		_, ok := page_set(c.pages, c.totals)
		testing.expect_value(t, ok, c.ok)
	}
	pages, totals: [MAX_PAGES]u64
	for &n, i in pages {
		n, totals[i] = u64(i+1), MAX_PAGES
	}
	_, ok := page_set(pages[:], totals[:])
	testing.expect(t, ok)
}

guard_config :: proc(t: ^testing.T) -> (Config, bool) {
	cfg, ok := real_config(t)
	if !ok do return {}, false
	cfg.compiler, ok = stall_compiler(t, cfg)
	cfg.deadline_ms = 50
	return cfg, ok
}

@(test)
a_child_that_ignores_the_kill_does_not_block :: proc(t: ^testing.T) {
	cfg, ok := guard_config(t)
	if !ok do return
	history: Stops
	// lifetime: this test owns history until both direct calls return.
	cfg.stops = &history
	doc, parsed := parse_text(t, "x", .Typst)
	if !parsed do return
	defer m.destroy(&doc)
	still_running :: proc(data: rawptr, pid: i32, status: ^i32, options: i32) -> (i32, i32) {
		if options == 0 do time.sleep(5 * time.Second)
		return 0, 0
	}
	before := stats_snapshot()
	start := time.tick_now()
	r := direct(&cfg, &doc, 0, Hooks{wait = still_running})
	defer m.result_destroy(&r.res)
	testing.expect(t, time.tick_since(start) < 4 * time.Second)
	testing.expect_value(t, r.detail.reason, Reason.Timed_Out)
	testing.expect(t, r.detail.unresolved)
	testing.expect_value(t, stats_snapshot().lost - before.lost, u64(1))
	testing.expect(t, !stats_balanced(stats_snapshot()))
	// The second request sweeps the real PID and is refused.
	again := direct(&cfg, &doc, 0)
	testing.expect(t, again.detail.remembered && !again.info.launched)
	m.result_destroy(&again.res)
	expect_clean(t, &cfg, before)
}

@(test)
a_loop_ends_without_polling :: proc(t: ^testing.T) {
	cfg, ok := guard_config(t)
	if !ok do return
	doc, parsed := parse_text(t, "stall:spin", .Typst)
	if !parsed do return
	defer m.destroy(&doc)
	scale: [2]u32
	if !testing.expect(t, test_timebase(&scale) == 0 && scale[0] > 0 && scale[1] > 0) do return
	Observed_Exit :: struct {
		pid, status: i32,
		cpu_ticks: u64,
	}
	observe :: proc(data: rawptr, child: ^Child) {
		// The production polling loop has not started. Observe and hand off the
		// exit status so the child has the same accounting as a normal wait.
		exit := (^Observed_Exit)(data)
		start := time.tick_now()
		// Allow a loaded scheduler to deliver one CPU second. A mutant that
		// keeps running past two CPU seconds can fail without waiting that long.
		for time.tick_since(start) < 90 * time.Second {
			pid := c_waitpid(child.pid, &exit.status, WNOHANG)
			if pid == child.pid {
				exit.pid = pid
				return
			}
			if pid < 0 && c_errno()^ != EINTR do return
			usage: RUsage_V2
			if c_pid_rusage(child.pid, RUSAGE_INFO_V2, &usage) == 0 {
				user_ticks := min(usage.counters[0], exit.cpu_ticks)
				system_ticks := min(usage.counters[1], exit.cpu_ticks)
				if user_ticks + system_ticks >= exit.cpu_ticks do return
			}
			time.sleep(10 * time.Millisecond)
		}
	}
	wait_observed :: proc(data: rawptr, pid: i32, status: ^i32, options: i32) -> (i32, i32) {
		exit := (^Observed_Exit)(data)
		if exit.pid == pid {
			status^, exit.pid = exit.status, 0
			return pid, 0
		}
		rc := c_waitpid(pid, status, options)
		return rc, c_errno()^ if rc < 0 else 0
	}
	// Darwin reports rusage CPU time in Mach ticks. The SDK timebase converts
	// these to nanoseconds as ticks * numerator / denominator.
	observed := Observed_Exit{cpu_ticks = u64(2 * time.Second) * u64(scale[1]) / u64(scale[0])}
	// lifetime: this call owns the exit status borrowed by both synchronous hooks.
	before := stats_snapshot()
	r := direct(&cfg, &doc, 0, Hooks{data = &observed, after_launch = observe, wait = wait_observed, cpu_seconds = 1})
	defer m.result_destroy(&r.res)
	testing.expect_value(t, r.detail.reason, Reason.Timed_Out)
	testing.expect_value(t, observed.status & 0x7f, i32(SIGXCPU))
	testing.expect_value(t, stats_snapshot().killed, before.killed)
	expect_clean(t, &cfg, before)
}

@(test)
closing_the_lifeline_ends_the_compiler :: proc(t: ^testing.T) {
	cfg, ok := guard_config(t)
	if !ok do return
	cfg.deadline_ms = 4000
	doc, parsed := parse_text(t, "x", .Typst)
	if !parsed do return
	defer m.destroy(&doc)
	close_life :: proc(data: rawptr, child: ^Child) { proc_close_life(child) }
	before := stats_snapshot()
	start := time.tick_now()
	r := direct(&cfg, &doc, 0, Hooks{after_launch = close_life})
	defer m.result_destroy(&r.res)
	testing.expect_value(t, r.detail.reason, Reason.Compiler_Failed)
	testing.expect_value(t, detail_message(&r.detail), "the compiler was stopped by a signal")
	testing.expect_value(t, stats_snapshot().killed, before.killed)
	testing.expect(t, time.tick_since(start) < 5 * time.Second)
	expect_clean(t, &cfg, before)
}

@(test)
a_stopped_source_runs_once :: proc(t: ^testing.T) {
	cfg, ok := guard_config(t)
	if !ok do return
	doc, parsed := parse_text(t, "x", .Typst)
	if !parsed do return
	defer m.destroy(&doc)
	history: Stops
	// lifetime: this test owns the history for every synchronous render.
	cfg.stops = &history
	before := stats_snapshot()
	for deadline, i in ([?]int{50, 50, 100, 101, 50}) {
		cfg.deadline_ms = deadline
		cfg.again = i == 4
		r := direct(&cfg, &doc, 0)
		testing.expect_value(t, r.detail.reason, Reason.Timed_Out)
		testing.expect_value(t, r.info.launched, i == 0 || i >= 3)
		testing.expect_value(t, r.detail.remembered, i == 1 || i == 2)
		if r.detail.remembered {
			testing.expect_value(t, detail_message(&r.detail), "not run again: this source was stopped before")
		}
		m.result_destroy(&r.res)
	}
	testing.expect_value(t, stats_snapshot().launches - before.launches, u64(3))
	cfg.again = false
	other, other_ok := parse_text(t, "y", .Typst)
	if !other_ok do return
	defer m.destroy(&other)
	changed := direct(&cfg, &other, 0)
	testing.expect(t, changed.info.launched)
	m.result_destroy(&changed.res)

	copy_path := strings.concatenate({cfg.scratch_root, "/another-compiler"})
	defer delete(copy_path)
	if !testing.expect_value(t, os.copy_file(copy_path, cfg.compiler), os.Error(nil)) do return
	defer os.remove(copy_path)
	if !testing.expect_value(t, os.chmod(copy_path, os.Permissions{.Read_User, .Write_User, .Execute_User}), os.Error(nil)) do return
	replaced := cfg
	replaced.compiler = copy_path
	changed = direct(&replaced, &doc, 0)
	testing.expect(t, changed.info.launched)
	m.result_destroy(&changed.res)

	stops_clear(&history)
	cache, cache_ok := new_cache(t)
	if !cache_ok do return
	defer mc.destroy(&cache)
	before = stats_snapshot()
	for i in 0..<2 {
		detail: Detail
		res, failure := render_cached(&cfg, &cache, &doc, 0, context.allocator, &detail)
		testing.expect_value(t, failure, mc.Failure.None)
		testing.expect_value(t, detail.remembered, i == 1)
		testing.expect_value(t, detail.reason, Reason.Timed_Out)
		m.result_destroy(&res)
	}
	testing.expect_value(t, stats_snapshot().launches - before.launches, u64(1))
}

@(test)
document_time_is_shared :: proc(t: ^testing.T) {
	cfg, ok := guard_config(t)
	if !ok do return
	budget := Document_Time{limit_ms = 1000}
	// lifetime: the test owns budget until every synchronous render returns.
	cfg.document = &budget
	for text, i in ([?]string{"x", "y", "z"}) {
		doc, parsed := parse_text(t, text, .Typst)
		if !parsed do return
		if i == 1 {
			sync.atomic_store(&budget.spent_ms, 990)
			cfg.deadline_ms = DEFAULT_DEADLINE_MS
		}
		start := time.tick_now()
		r := direct(&cfg, &doc, 0)
		testing.expect_value(t, r.detail.reason, Reason.Timed_Out)
		testing.expect_value(t, r.info.launched, i < 2)
		testing.expect(t, time.tick_since(start) < 5 * time.Second)
		testing.expect(t, sync.atomic_load(&budget.spent_ms) >= (50 if i == 0 else 1000))
		if i == 2 {
			testing.expect_value(t, detail_message(&r.detail), "the time for this document is used up")
		}
		m.result_destroy(&r.res)
		m.destroy(&doc)
	}
}

@(test)
a_cancelled_run_is_not_remembered :: proc(t: ^testing.T) {
	cfg, ok := guard_config(t)
	if !ok do return
	history: Stops
	flag: i32
	// lifetime: history and flag belong to this test and outlive its renders.
	cfg.stops, cfg.cancel = &history, &flag
	doc, parsed := parse_text(t, "x", .Typst)
	if !parsed do return
	defer m.destroy(&doc)
	cancel_run :: proc(data: rawptr, child: ^Child) { sync.atomic_store((^i32)(data), 1) }
	// lifetime: flag is borrowed by after_launch while direct runs.
	first := direct(&cfg, &doc, 0, Hooks{data = &flag, after_launch = cancel_run})
	testing.expect_value(t, first.info.disposition, Disposition.Cancelled)
	m.result_destroy(&first.res)
	stop_record(&cfg, Stop{allowed = FOREVER, reason = .Memory})
	testing.expect_value(t, history.count, 0)
	sync.atomic_store(&flag, 0)
	second := direct(&cfg, &doc, 0)
	testing.expect(t, second.info.launched && !second.detail.remembered)
	m.result_destroy(&second.res)
}

@(test)
memory_and_output_stops_are_final :: proc(t: ^testing.T) {
	real, ok := real_config(t)
	if !ok do return
	doc, parsed := parse_text(t, "x", .Typst)
	if !parsed do return
	defer m.destroy(&doc)
	for reason in ([?]Reason{.Memory, .Output}) {
		cfg := real
		history: Stops
		// lifetime: history belongs to this iteration and outlives both renders.
		cfg.stops = &history
		hooks: Hooks
		if reason == .Memory {
			cfg.compiler, ok = stall_compiler(t, cfg)
			if !ok do return
			hooks.memory_limit = 1
		} else {
			hooks.file_blocks = 1
		}
		before := stats_snapshot()
		r := direct(&cfg, &doc, 0, hooks)
		testing.expectf(t, r.detail.reason == reason, "first %v stop: %v (%s)", reason, r.detail.reason, detail_message(&r.detail))
		testing.expectf(t, history.count == 1, "first %v stop recorded %d entries, lost %d", reason, history.count, r.info.flight.lost)
		m.result_destroy(&r.res)
		if reason == .Output do testing.expect_value(t, stats_snapshot().killed, before.killed)
		r = direct(&cfg, &doc, 0)
		testing.expect_value(t, r.detail.reason, reason)
		testing.expect(t, r.detail.remembered && !r.info.launched)
		m.result_destroy(&r.res)
	}
}

@(test)
the_compiler_is_checked :: proc(t: ^testing.T) {
	real, ok := real_config(t)
	if !ok do return
	doc, parsed := parse_text(t, "x", .Typst)
	if !parsed do return
	defer m.destroy(&doc)
	path := strings.concatenate({real.scratch_root, "/checked-compiler"})
	defer delete(path)
	stall, has_stall := stall_compiler(t, real)
	if !has_stall do return
	bytes, err := os.read_entire_file_from_path(stall, context.allocator)
	if !testing.expect_value(t, err, os.Error(nil)) do return
	defer delete(bytes)
	if !testing.expect(t, len(bytes) > 0) do return
	hash: [32]u8
	h: sha2.Context_256
	sha2.init_256(&h)
	sha2.update(&h, bytes)
	sha2.final(&h, hash[:])
	digest, digest_err := hex.encode(hash[:])
	if !testing.expect(t, digest_err == nil) do return
	defer delete(digest)
	bytes[len(bytes)-1] ~= 1
	put_file(path, bytes)
	defer os.remove(path)
	if !testing.expect_value(t, os.chmod(path, os.Permissions{.Read_User, .Write_User}), os.Error(nil)) do return
	for i in 0..<6 {
		cfg := real
		switch i {
		case 0: cfg.compiler = real.scratch_root
		case 1: cfg.compiler = path
		case 2: cfg.pin = Compiler_Pin{string(digest), 1}
		case 3:
			if !testing.expect_value(t, os.chmod(path, os.Permissions{.Read_User, .Write_User, .Execute_User}), os.Error(nil)) do return
			cfg.compiler, cfg.pin = path, Compiler_Pin{string(digest), i64(len(bytes))}
		case 4: cfg.pin = Compiler_Pin{"xyz", 1}
		case 5: cfg.pin = Compiler_Pin{size = 1}
		}
		r := direct(&cfg, &doc, 0)
		testing.expectf(t, r.detail.reason == .No_Compiler && !r.info.scratch_made && !r.info.launched, "case %d", i)
		m.result_destroy(&r.res)
	}
	real.pin = COMPILER_PIN
	r := direct(&real, &doc, 0)
	defer m.result_destroy(&r.res)
	testing.expectf(t, r.detail.reason == .None, "pinned render: %v (%s)", r.detail.reason, detail_message(&r.detail))
	expect_pages(t, &r, 1)
}

@(test)
stops_are_bounded :: proc(t: ^testing.T) {
	history: Stops
	// lifetime: the test owns history until the workers have joined.
	cfg := Config{stops = &history}
	key: Stop_Key
	for i in 1..=65 {
		key[0] = u8(i)
		stop_record(&cfg, Stop{key, 50, .Timed_Out})
	}
	for i in 1..=65 {
		key[0] = u8(i)
		ok, _ := stop_admit(&history, key, 50, false)
		testing.expect_value(t, ok, i == 1)
	}

	Work :: struct { history: ^Stops, first: u8 }
	fill :: proc(work: Work) {
		cfg := Config{stops = work.history}
		for i in 0..<64 {
			key: Stop_Key
			key[0] = work.first + u8(i)
			stop_record(&cfg, Stop{key, 50, .Timed_Out})
			_, _ = stop_admit(cfg.stops, key, 50, false)
		}
	}
	workers: [4]^thread.Thread
	for &handle, i in workers {
		// lifetime: the test owns history and joins all started threads below.
		handle = thread.create_and_start_with_poly_data(Work{&history, u8(i*64)}, fill)
		if !testing.expect(t, handle != nil) do break
	}
	for handle in workers {
		if handle != nil do thread.destroy(handle)
	}
	testing.expect_value(t, history.count, 64)
}
