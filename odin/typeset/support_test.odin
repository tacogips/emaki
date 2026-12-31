#+test
package typeset

// Shared helpers for the tests that run the real pinned compiler. The path of
// the compiler and a private scratch root are read from a file that check.py
// writes inside its isolated run directory. Nothing is searched for on PATH.

import "base:runtime"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import m "../markup"
import mc "../markup_cache"

TYPESET_CONFIG :: #config(TYPESET_CONFIG, "")
TYPESET_FIXTURES :: #config(TYPESET_FIXTURES, "tests/typeset/fixtures")

@(private = "file")
g_comp_buf, g_root_buf: [PATH_CAP]u8
@(private = "file")
g_comp, g_root: string
@(private = "file")
g_stall_buf: [PATH_CAP]u8
@(private = "file")
g_stall: string

// Loads the compiler and scratch root. A missing configuration fails the test,
// it is never skipped.
real_config :: proc(t: ^testing.T) -> (cfg: Config, ok: bool) {
	if g_comp == "" {
		data, err := os.read_entire_file_from_path(TYPESET_CONFIG, context.allocator)
		if err != nil {
			testing.expectf(t, false, "cannot read the compiler configuration %q", TYPESET_CONFIG)
			return {}, false
		}
		defer delete(data)
		lines := strings.split_lines(string(data))
		defer delete(lines)
		if len(lines) < 3 || len(lines[0]) >= PATH_CAP || len(lines[1]) >= PATH_CAP || len(lines[2]) >= PATH_CAP {
			testing.expect(t, false, "malformed compiler configuration")
			return {}, false
		}
		copy(g_comp_buf[:], lines[0])
		copy(g_root_buf[:], lines[1])
		copy(g_stall_buf[:], lines[2])
		g_stall = string(g_stall_buf[:len(lines[2])])
		g_comp = string(g_comp_buf[:len(lines[0])])
		g_root = string(g_root_buf[:len(lines[1])])
	}
	return Config{compiler = g_comp, scratch_root = g_root, identity = 7, generation = 1}, true
}

read_fixture :: proc(name: string) -> string {
	path := strings.concatenate({TYPESET_FIXTURES, "/", name})
	defer delete(path)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		return ""
	}
	return string(data)
}

parse_fixture :: proc(t: ^testing.T, name: string, format := m.Format.Djot) -> (doc: m.Document, text: string, ok: bool) {
	text = read_fixture(name)
	if text == "" {
		testing.expectf(t, false, "missing fixture %s", name)
		return {}, "", false
	}
	d, err := m.parse(text, context.allocator, format)
	if err != .None {
		testing.expectf(t, false, "fixture %s: %v", name, err)
		delete(text)
		return {}, "", false
	}
	return d, text, true
}

parse_text :: proc(t: ^testing.T, text: string, format := m.Format.Djot) -> (doc: m.Document, ok: bool) {
	d, err := m.parse(text, context.allocator, format)
	if err != .None {
		testing.expectf(t, false, "%v", err)
		return {}, false
	}
	return d, true
}

Render :: struct {
	res:    m.Result,
	err:    m.Error,
	info:   Run_Info,
	detail: Detail,
}

// Invariant P2: whoever refused, a result without pages has a reason.
expect_reason :: proc(res: ^m.Result, detail: ^Detail, loc := #caller_location) {
	assert(len(m.view(res).pages) > 0 || detail.reason != .None, "a result without pages has no reason", loc)
}

direct :: proc(cfg: ^Config, doc: ^m.Document, idx: int, hooks := Hooks{}) -> Render {
	r: Render
	r.res, r.err = render_with(cfg, hooks, doc, idx, context.allocator, context.allocator, &r.info, &r.detail)
	expect_reason(&r.res, &r.detail)
	return r
}

// A rendering must leave no scratch directory, no child and no descriptor.
expect_clean :: proc(t: ^testing.T, cfg: ^Config, before: Stats, loc := #caller_location) {
	l: Dir_List
	fs_list(cfg.scratch_root, &l)
	testing.expectf(t, !l.failed && l.count == 0 && !l.overflow, "scratch residue: %d entries", l.count, loc = loc)
	now := stats_snapshot()
	testing.expect(t, stats_balanced(now), "child, descriptor or directory leaked", loc = loc)
	_ = before
}

// Pixel helpers for the drawing oracle.
Box :: struct {
	x0, y0, x1, y1: int,
	found:          bool,
}

near :: proc(img: Image, x, y, r, g, b, tol: int) -> bool {
	i := (y * img.width + x) * 4
	return abs(int(img.rgba[i]) - r) <= tol && abs(int(img.rgba[i + 1]) - g) <= tol && abs(int(img.rgba[i + 2]) - b) <= tol
}

bbox :: proc(img: Image, r, g, b, tol: int) -> Box {
	box: Box
	for y in 0 ..< img.height {
		for x in 0 ..< img.width {
			if near(img, x, y, r, g, b, tol) {
				if !box.found {
					box = Box{x, y, x, y, true}
				}
				box.x0, box.y0 = min(box.x0, x), min(box.y0, y)
				box.x1, box.y1 = max(box.x1, x), max(box.y1, y)
			}
		}
	}
	return box
}

ink_pixels :: proc(img: Image) -> int {
	n := 0
	for i in 0 ..< img.width * img.height {
		if img.rgba[i * 4] < 128 {
			n += 1
		}
	}
	return n
}

// A scratch allocator that overwrites everything it frees, to expose any
// result that still points into scratch.
poison_proc :: proc(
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
	h := runtime.heap_allocator()
	if mode == .Free && old_memory != nil && old_size > 0 {
		mem.set(old_memory, 0xDD, old_size)
	}
	return h.procedure(h.data, mode, size, alignment, old_memory, old_size, loc)
}

poison_allocator :: proc() -> runtime.Allocator {
	return runtime.Allocator{procedure = poison_proc}
}

stats_delta :: proc(before, after: Stats) -> Stats {
	return Stats {
		launches = after.launches - before.launches,
		launch_fails = after.launch_fails - before.launch_fails,
		reaped = after.reaped - before.reaped,
		killed = after.killed - before.killed,
		fds_opened = after.fds_opened - before.fds_opened,
		fds_closed = after.fds_closed - before.fds_closed,
		dirs_made = after.dirs_made - before.dirs_made,
		dirs_removed = after.dirs_removed - before.dirs_removed,
		published = after.published - before.published,
		injected = after.injected - before.injected,
	}
}

// The provider reads the cancel flag, the deadline and a failed wait only while
// its child runs, and a signal reaches only a child that has not exited. A loaded
// machine can poll after the real compiler has finished a small page, so those
// cases run this child, which cannot finish first. check.py builds it once from
// tests/stall and writes its path as the third line of the configuration. The
// path is shared, read only and borrowed.
stall_compiler :: proc(t: ^testing.T, cfg: Config) -> (path: string, ok: bool) {
	if _, loaded := real_config(t); !loaded || !os.exists(g_stall) {
		testing.expectf(t, false, "no stall program at %q", g_stall)
		return "", false
	}
	return g_stall, true
}

page_png :: proc(res: ^m.Result, i: int) -> []u8 {
	v := m.view(res)
	return v.pages[i].png
}

// The wait double really collects the child, then reports what the flight is meant to see.
Wait_Script :: struct {
	fail_poll:  bool, // the nonblocking wait fails with ECHILD
	fail_block: bool, // the wait after a kill fails with ECHILD
	eintr:      int, // waits after a kill interrupted before the real one
	killed:     u64,
	collected:  int, // children the double collected although it reported failure
}

wait_double :: proc(data: rawptr, pid: i32, status: ^i32, options: i32) -> (rc: i32, errno: i32) {
	s := (^Wait_Script)(data)
	if stats_snapshot().killed == s.killed {
		if s.fail_poll {
			c_killpg(pid, 9)
			if c_waitpid(pid, status, 0) == pid {
				s.collected += 1
			}
			return -1, 10 // ECHILD
		}
		return 0, 0 // still running: the deadline aborts
	}
	if s.eintr > 0 {
		s.eintr -= 1
		return -1, 4 // EINTR
	}
	rc = c_waitpid(pid, status, options)
	if s.fail_block && rc == pid {
		if rc == pid {
			s.collected += 1
		}
		return -1, 10
	}
	if rc < 0 {
		errno = c_errno()^
	}
	return
}

// Only a wait that confirmed the child is counted, natively and by the flight.
expect_wait_outcomes_are_recorded :: proc(t: ^testing.T, cfg: Config, stall: string, doc: ^m.Document) {
	cfg := cfg
	stalled := cfg
	stalled.compiler = stall
	stalled.deadline_ms = 1
	for script, i in ([]Wait_Script{{}, {eintr = 2}, {fail_poll = true}, {fail_block = true}}) {
		s := script
		unresolved := s.fail_poll || s.fail_block
		before := stats_snapshot()
		s.killed = before.killed
		r := direct(&stalled, doc, 0, Hooks{data = &s, wait = wait_double})
		testing.expectf(t, r.info.disposition == .Temporary, "case %d", i)
		testing.expectf(t, r.info.flight.reaps == (0 if unresolved else 1), "case %d: reaps %d", i, r.info.flight.reaps)
		testing.expectf(t, r.info.flight.lost == (1 if unresolved else 0), "case %d: lost %d", i, r.info.flight.lost)
		testing.expectf(t, !r.info.flight.owned && !r.info.flight.scratch && !r.info.flight.published, "case %d", i)
		m.result_destroy(&r.res)
		delta := stats_delta(before, stats_snapshot())
		testing.expectf(t, delta.reaped == u64(r.info.flight.reaps), "case %d: native %d", i, delta.reaped)
		testing.expectf(t, s.collected == (1 if unresolved else 0), "case %d: collected %d", i, s.collected)
		// The double collected these children itself, so the process totals balance again.
		for _ in 0 ..< s.collected {
			bump(&g_stats.reaped)
		}
		expect_clean(t, &cfg, before)
	}
}

// A transient scratch failure publishes nothing and is not cached: the same key launches again.
// A real extra link stays a cached refusal.
expect_transient_io_is_retried :: proc(t: ^testing.T, cfg: Config) {
	cfg := cfg
	// automatic pagination, so no explicit break demands a second page
	sb: strings.Builder
	strings.builder_init(&sb)
	defer strings.builder_destroy(&sb)
	for i in 0 ..< 31 {
		strings.write_string(&sb, "\n\nParagraph text" if i > 0 else "Paragraph text")
	}
	doc, dok := parse_text(t, strings.to_string(sb), .Typst)
	if !dok {
		return
	}
	defer m.destroy(&doc)
	transient := []Io_Faults {
		{step = .Open},
		{step = .Stat},
		{step = .Read},
		{step = .Probe},
		{step = .Open_Missing},
		{step = .Read_Eof},
		{step = .Probe_Byte},
		{links_set = true, links = 0},
		{list_after = "page-1-of-"},
	}
	for faults, i in transient {
		cache, cok := new_cache(t)
		if !cok {
			return
		}
		defer mc.destroy(&cache)
		before := stats_snapshot()
		first, _, info := cached(&cfg, &cache, &doc, 0, Hooks{io = faults})
		defer m.result_destroy(&first)
		testing.expectf(t, info.disposition == .Temporary, "fault %d: %v", i, info.disposition)
		testing.expectf(t, m.view(&first).status == .Unsupported && len(m.view(&first).pages) == 0, "fault %d published", i)
		again, _, retried := cached(&cfg, &cache, &doc, 0)
		defer m.result_destroy(&again)
		testing.expectf(t, retried.launched && m.view(&again).status == .Pages && len(m.view(&again).pages) >= 2, "fault %d: no retry", i)
		testing.expectf(t, stats_delta(before, stats_snapshot()).launches == 2, "fault %d launches", i)
	}
	// Two links is a real property of the output, refused and remembered.
	cache, cok := new_cache(t)
	if !cok {
		return
	}
	defer mc.destroy(&cache)
	linked, _, info := cached(&cfg, &cache, &doc, 0, Hooks{io = {links_set = true, links = 2}})
	defer m.result_destroy(&linked)
	testing.expect_value(t, info.disposition, Disposition.Invalid)
	again, _, retried := cached(&cfg, &cache, &doc, 0)
	defer m.result_destroy(&again)
	testing.expect_value(t, retried.launched, false)
	testing.expect_value(t, m.view(&again).status, m.Status.Invalid_Result)
	expect_clean(t, &cfg, stats_snapshot())
}

// A root that cannot be inspected is not removed: nothing is published and no removal is counted.
expect_uninspected_scratch_is_retained :: proc(t: ^testing.T, cfg: Config, doc: ^m.Document) {
	cfg := cfg
	before := stats_snapshot()
	r := direct(&cfg, doc, 0, Hooks{io = {lstat = true}})
	testing.expect_value(t, r.info.disposition, Disposition.Temporary)
	testing.expect_value(t, len(m.view(&r.res).pages), 0)
	testing.expect_value(t, r.info.flight.verdict, Verdict.Temporary)
	testing.expect(t, r.info.flight.scratch && !r.info.flight.published, "scratch ownership retained")
	testing.expect_value(t, r.info.live_after, 0)
	m.result_destroy(&r.res)
	delta := stats_delta(before, stats_snapshot())
	testing.expect_value(t, delta.dirs_made, u64(1))
	testing.expect_value(t, delta.dirs_removed, u64(0))
	testing.expect_value(t, delta.published, u64(0))

	l: Dir_List
	fs_list(cfg.scratch_root, &l)
	testing.expect(t, !l.failed && l.count <= 1, "at most the retained directory")
	if l.count == 1 {
		left := strings.concatenate({cfg.scratch_root, "/", list_name(&l, 0)})
		defer delete(left)
		testing.expect(t, fs_remove_tree(left), "the later cleanup succeeds")
		testing.expect(t, fs_remove_tree(left), "and is idempotent")
		// The test performed this removal, so it accounts for it once.
		bump(&g_stats.dirs_removed)
	} else {
		testing.expect(t, false, "the scratch directory was not retained")
	}
	expect_clean(t, &cfg, before)
	good := direct(&cfg, doc, 0)
	testing.expect_value(t, good.info.disposition, Disposition.Pages)
	m.result_destroy(&good.res)
	after := stats_delta(before, stats_snapshot())
	testing.expect_value(t, after.dirs_made, u64(2))
	testing.expect_value(t, after.dirs_removed, u64(2))
}
