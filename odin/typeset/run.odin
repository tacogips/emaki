#+private
package typeset

// One request, end to end: validate placement, translate to the closed typed
// grammar, guard the layout, run the pinned compiler once in a private
// scratch tree, validate every page and publish only through flight_step.

import "base:runtime"
import "core:sync"
import "core:time"
import m "../markup"

// One step of reading a page from the scratch tree.
Io_Step :: enum u8 {
	None,
	Open,
	Stat,
	Read,
	Probe, // the end of file probe
	Open_Missing, // the listed page is gone when opened
	Read_Eof, // the file ends before its recorded size
	Probe_Byte, // the end of file probe reads one more byte
}

// Controlled scratch IO faults. The zero value changes nothing.
Io_Faults :: struct {
	step:       Io_Step, // that step of a page read fails
	links_set:  bool,
	links:      u16, // observed link count of an open page
	list_after: string, // the listing returns only this name and then fails with EIO
	lstat:      bool, // the inspection of the scratch tree during cleanup fails with EIO
}

// A test double of waitpid. It returns the call's result and its errno.
Wait_Proc :: proc(data: rawptr, pid: i32, status: ^i32, options: i32) -> (rc: i32, errno: i32)

// Controlled test faults and observation points. The public entry points pass
// the zero value, so production behaviour is never altered.
Hooks :: struct {
	data:            rawptr,
	fail_prepare:    bool, // injected scratch directory failure
	fail_launch:     bool, // injected launch failure
	fail_wait:       bool, // injected wait failure after a real launch
	fail_cleanup:    bool, // injected cleanup failure (the tree is still removed)
	source_override: string, // replaces the generated input, for real compiler exits
	io:              Io_Faults,
	wait:            Wait_Proc, // replaces waitpid for the launched child, with data
	after_launch:    proc(data: rawptr, child: ^Child),
	before_collect:  proc(data: rawptr, dir: string),
}

Disposition :: enum {
	Pages,
	Rejected, // grammar or deterministic policy
	Worker_Failed,
	Temporary,
	Invalid,
	Cancelled,
}

// What one request did, for tests and diagnostics.
Run_Info :: struct {
	disposition: Disposition,
	launched:    bool,
	pages:       int,
	scratch_made: bool, // a private directory was created for this request
	flight:      Flight,
	peak:        int, // largest live provider allocation of the call
	live_after:  int, // live provider allocation after release, zero when nothing leaks
}

Frame :: struct {
	cfg:     ^Config,
	budget:  Budget,
	a:       runtime.Allocator,
	hooks:   Hooks,
	pages:   [dynamic]m.Page,
	info:    Run_Info,
}

frame_init :: proc(f: ^Frame, cfg: ^Config, scratch: runtime.Allocator, hooks: Hooks) {
	f^ = {}
	f.cfg = cfg
	f.hooks = hooks
	budget_init(&f.budget, scratch)
	f.a = budget_allocator(&f.budget)
	f.pages = make([dynamic]m.Page, 0, 0, f.a)
}

frame_release :: proc(f: ^Frame) {
	for pg in f.pages {
		delete(pg.png, f.a)
	}
	delete(f.pages)
	f.pages = nil
}

placement_ok :: proc(s: m.Syntax, p: m.Placement) -> bool {
	switch s {
	case .Typst:
		return p == .Standalone
	case .Typst_Fragment, .Typst_Math:
		return p == .Block
	case .Latex:
		return p == .Standalone || p == .Block
	case .Latex_Math:
		return p == .Inline || p == .Display || p == .Block
	}
	return false
}

// Whitespace trimmed exactly as markup defines it: space, HT, CR, LF.
trim_ws :: proc "contextless" (s: string) -> string {
	a, b := 0, len(s)
	for a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n') {
		a += 1
	}
	for b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\r' || s[b - 1] == '\n') {
		b -= 1
	}
	return s[a:b]
}

// Translate a trimmed body to the full compiler input. The result is owned by
// the frame allocator.
Translated :: struct {
	source:  []u8,
	layout:  Layout,
}

parse_body :: proc(e: ^Emitter, syntax: m.Syntax, body: string) -> bool {
	switch syntax {
	case .Typst:
		return parse_typst(e, body, .Document)
	case .Typst_Fragment:
		return parse_typst(e, body, .Fragment)
	case .Typst_Math:
		return parse_typst(e, body, .Math)
	case .Latex:
		return parse_latex(e, body)
	case .Latex_Math:
		return emit_display(e, latex_math, body) && put_byte(e, '\n')
	}
	return false
}

translate :: proc(f: ^Frame, syntax: m.Syntax, body: string) -> (t: Translated, fail: Fail) {
	e: Emitter
	emitter_init(&e, f.a)
	defer emitter_destroy(&e)
	ok := parse_body(&e, syntax, body)
	if !ok || e.fail != .None {
		if e.fail != .None {
			return {}, e.fail
		}
		return {}, .Reject
	}
	layout, lok := plan_layout(&e, syntax)
	if !lok {
		return {}, .Reject
	}
	h: Emitter
	emitter_init(&h, f.a)
	defer emitter_destroy(&h)
	if !emit_header(&h, layout) {
		if h.fail != .None {
			return {}, h.fail
		}
		return {}, .Reject
	}
	// The wrapper counts against the same generated size bound.
	if !fits(u64(len(h.buf)), MAX_EMIT, u64(len(e.buf))) {
		return {}, .Reject
	}
	src, merr := make([]u8, len(h.buf) + len(e.buf), f.a)
	if merr != nil {
		return {}, .Oom
	}
	copy(src, h.buf[:])
	copy(src[len(h.buf):], e.buf[:])
	return Translated{source = src, layout = layout}, .None
}

@(private = "file")
g_seq: u64

Carve :: struct {
	buf: []u8,
	n:   int,
}

carve :: proc(c: ^Carve, parts: ..string) -> (s: string, ok: bool) {
	start := c.n
	for p in parts {
		if len(p) > len(c.buf) - c.n {
			return "", false
		}
		copy(c.buf[c.n:], p)
		c.n += len(p)
	}
	return string(c.buf[start:c.n]), true
}

carve_u64 :: proc(c: ^Carve, v: u64) -> (string, bool) {
	tmp: [20]u8
	k := len(tmp)
	x := v
	for {
		k -= 1
		tmp[k] = u8('0' + x % 10)
		x /= 10
		if x == 0 {
			break
		}
	}
	return carve(c, string(tmp[k:]))
}

@(private = "file")
path_ok :: proc "contextless" (p: string) -> bool {
	if len(p) < 2 || len(p) >= 700 || p[0] != '/' {
		return false
	}
	for i in 0 ..< len(p) {
		c := p[i]
		if c == 0 || c == '{' || c == '}' || c < 0x20 {
			return false
		}
	}
	return true
}

step :: proc(fl: ^Flight, a: Action) -> bool {
	n, ok := flight_step(fl^, a)
	if ok {
		fl^ = n
	}
	return ok
}

verdict_disposition :: proc(v: Verdict) -> Disposition {
	switch v {
	case .Pages:
		return .Pages
	case .Worker_Failed:
		return .Worker_Failed
	case .Invalid:
		return .Invalid
	case .Cancelled:
		return .Cancelled
	case .Temporary, .None:
		return .Temporary
	}
	return .Temporary
}

fail_disposition :: proc(f: Fail) -> Disposition {
	if f == .Oom {
		return .Temporary
	}
	return .Rejected
}

// Runs one request. The returned disposition is final. Pages, when published,
// are in f.pages and owned by the frame until frame_release.
run_request :: proc(f: ^Frame, req: m.Request, body: string) -> Disposition {
	f.info = {}
	d := run_inner(f, req, body)
	f.info.disposition = d
	f.info.pages = len(f.pages)
	return d
}

@(private = "file")
run_inner :: proc(f: ^Frame, req: m.Request, body: string) -> Disposition {
	if !placement_ok(req.syntax, req.placement) {
		return .Rejected
	}
	trimmed := trim_ws(body)
	if len(trimmed) == 0 || len(trimmed) > m.MAX_RENDER_BODY_BYTES {
		return .Rejected
	}
	tr, fail := translate(f, req.syntax, trimmed)
	if fail != .None {
		return fail_disposition(fail)
	}
	source := tr.source
	if f.hooks.source_override != "" {
		bump(&g_stats.injected)
		source = transmute([]u8)f.hooks.source_override
	}
	defer delete(tr.source, f.a)
	return run_flight(f, source, tr.layout)
}

@(private = "file")
run_flight :: proc(f: ^Frame, source: []u8, layout: Layout) -> Disposition {
	cfg := f.cfg
	fl: Flight
	if !path_ok(cfg.compiler) || !path_ok(cfg.scratch_root) {
		return .Temporary
	}
	deadline_ms := cfg.deadline_ms
	if deadline_ms <= 0 || deadline_ms > DEFAULT_DEADLINE_MS {
		deadline_ms = DEFAULT_DEADLINE_MS
	}

	// Prepare: an exclusive private directory with the input and empty
	// package directories only.
	strs, serr := make([]u8, 8192, f.a)
	if serr != nil {
		return .Temporary
	}
	defer delete(strs, f.a)
	c := Carve{buf = strs}
	dir: string
	made := false
	if !f.hooks.fail_prepare {
		for attempt in 0 ..< 8 {
			c.n = 0
			seq := sync.atomic_add(&g_seq, 1)
			nanos := u64(time.to_unix_nanoseconds(time.now()))
			ok := true
			name: string
			name, ok = carve(&c, cfg.scratch_root, "/ts-")
			if ok {
				_, ok = carve_u64(&c, u64(pid_for_names()))
			}
			if ok {
				_, ok = carve(&c, "-")
			}
			if ok {
				_, ok = carve_u64(&c, seq + u64(attempt))
			}
			if ok {
				_, ok = carve(&c, "-")
			}
			if ok {
				_, ok = carve_u64(&c, nanos)
			}
			if !ok {
				break
			}
			dir = string(c.buf[:c.n])
			_ = name
			made_ok, exists := fs_mkdir(dir)
			if made_ok {
				made = true
				break
			}
			if !exists {
				break
			}
		}
	} else {
		bump(&g_stats.injected)
	}
	if !made {
		step(&fl, Action{op = .Prepare, ok = false})
		f.info.flight = fl
		return verdict_disposition(fl.verdict)
	}
	bump(&g_stats.dirs_made)
	f.info.scratch_made = true
	step(&fl, Action{op = .Prepare, ok = true})

	pkg, _ := carve(&c, dir, "/pkg")
	cache, _ := carve(&c, dir, "/pkgcache")
	outdir, _ := carve(&c, dir, "/out")
	input, _ := carve(&c, dir, "/main.typ")
	pattern, _ := carve(&c, dir, "/out/page-{p}.png")
	home, _ := carve(&c, "HOME=", dir)
	tmp, _ := carve(&c, "TMPDIR=", dir)
	xdg, _ := carve(&c, "XDG_CACHE_HOME=", cache)
	pkg_env, _ := carve(&c, "TYPST_PACKAGE_PATH=", pkg)
	cache_env, _ := carve(&c, "TYPST_PACKAGE_CACHE_PATH=", cache)
	laid_out := len(pkg) > 0 && len(cache) > 0 && len(outdir) > 0 && len(input) > 0 && len(pattern) > 0 &&
	            len(home) > 0 && len(tmp) > 0 && len(xdg) > 0 && len(pkg_env) > 0 && len(cache_env) > 0

	launched := false
	child: Child
	if laid_out {
		ok1, _ := fs_mkdir(pkg)
		ok2, _ := fs_mkdir(cache)
		ok3, _ := fs_mkdir(outdir)
		if ok1 && ok2 && ok3 && fs_write_new(input, source) {
			if f.hooks.fail_launch {
				bump(&g_stats.injected)
			} else {
				argv := [?]string {
					cfg.compiler, "compile", "--root", dir, "--package-path", pkg, "--package-cache-path", cache,
					"--ignore-system-fonts", "--creation-timestamp", "0", "--format", "png", "--ppi", "144", "-j", "1",
					input, pattern,
				}
				env := [?]string{home, tmp, xdg, pkg_env, cache_env, "LC_ALL=C", "NO_COLOR=1"}
				child, launched = proc_spawn(cfg.compiler, argv[:], env[:], dir, f.a)
			}
		}
	}
	if !launched {
		bump(&g_stats.launch_fails)
		step(&fl, Action{op = .Launch, ok = false})
	} else {
		child.wait, child.wait_data = f.hooks.wait, f.hooks.data
		f.info.launched = true
		step(&fl, Action{op = .Launch, ok = true})
		wait_for_child(f, &fl, &child, deadline_ms)
	}

	if fl.phase == .Exited {
		if f.hooks.before_collect != nil {
			f.hooks.before_collect(f.hooks.data, dir)
		}
		collect_pages(f, &fl, outdir, layout)
	}

	// Discard on every path that is not a validated set, then clean up.
	cleanup_ok := !f.hooks.fail_cleanup
	if f.hooks.fail_cleanup {
		bump(&g_stats.injected)
	}
	removed := fs_remove_tree(dir, 0, f.hooks.io)
	if removed {
		bump(&g_stats.dirs_removed)
	}
	step(&fl, Action{op = .Cleanup, ok = cleanup_ok && removed})
	if fl.verdict != .Pages {
		discard_pages(f)
	}
	if step(&fl, Action{op = .Publish}) {
		bump(&g_stats.published)
	}
	f.info.flight = fl
	if !fl.published && fl.verdict == .Pages {
		discard_pages(f)
		return .Temporary
	}
	return verdict_disposition(fl.verdict)
}

discard_pages :: proc(f: ^Frame) {
	for pg in f.pages {
		delete(pg.png, f.a)
	}
	clear(&f.pages)
}

// Polls the child with a monotonic deadline until it exits, the deadline
// passes, the host cancels or a wait fails. Every path ends with the model
// recording either Exit or Abort followed by Reap. A Reap that the wait did
// not confirm is recorded as lost and never counted.
@(private = "file")
wait_for_child :: proc(f: ^Frame, fl: ^Flight, child: ^Child, deadline_ms: int) {
	start := time.tick_now()
	if f.hooks.after_launch != nil {
		f.hooks.after_launch(f.hooks.data, child)
	}
	polls := 0
	for {
		state, code := proc_poll(child)
		if f.hooks.fail_wait && state == .Running {
			bump(&g_stats.injected)
			state = .Failed
		}
		switch state {
		case .Exited:
			step(fl, Action{op = .Exit, ok = code == 0})
			return
		case .Signaled:
			step(fl, Action{op = .Exit, ok = false, kind = 1})
			return
		case .Failed:
			abort_child(fl, child, ABORT_WAIT_FAILED)
			return
		case .Running:
		}
		if f.cfg.cancel != nil && sync.atomic_load(f.cfg.cancel) != 0 {
			abort_child(fl, child, ABORT_CANCEL)
			return
		}
		elapsed := int(time.duration_milliseconds(time.tick_diff(start, time.tick_now())))
		if elapsed >= deadline_ms {
			abort_child(fl, child, ABORT_TIMEOUT)
			return
		}
		polls += 1
		time.sleep(time.Millisecond if polls < 20 else 5 * time.Millisecond)
	}
}

@(private = "file")
abort_child :: proc(fl: ^Flight, child: ^Child, kind: u8) {
	step(fl, Action{op = .Abort, kind = kind})
	confirmed := proc_kill_reap(child)
	step(fl, Action{op = .Reap, kind = REAP_CONFIRMED if confirmed else REAP_LOST})
}

// The page name for n: page-<n>.png.
@(private = "file")
page_index :: proc "contextless" (name: string) -> int {
	if len(name) < 10 || name[:5] != "page-" || name[len(name) - 4:] != ".png" {
		return 0
	}
	digits := name[5:len(name) - 4]
	if len(digits) == 0 || len(digits) > 2 || digits[0] == '0' {
		return 0
	}
	v := 0
	for i in 0 ..< len(digits) {
		if digits[i] < '0' || digits[i] > '9' {
			return 0
		}
		v = v * 10 + int(digits[i] - '0')
	}
	return v
}

// Reads and validates the whole set. Any violation refuses the whole set.
@(private = "file")
collect_pages :: proc(f: ^Frame, fl: ^Flight, outdir: string, layout: Layout) {
	l: Dir_List
	fs_list(outdir, &l, f.hooks.io)
	if l.failed {
		// The set is unknown, so the request is retried instead of refused.
		step(fl, Action{op = .Page, kind = 1})
	}
	complete := !l.failed && !l.overflow && l.count >= 1
	highest := 0
	seen: [MAX_PAGES + 1]bool
	if complete {
		for i in 0 ..< l.count {
			n := page_index(list_name(&l, i))
			if n < 1 || n > MAX_PAGES || seen[n] {
				complete = false
				break
			}
			seen[n] = true
			highest = max(highest, n)
		}
	}
	if complete {
		for n in 1 ..= highest {
			if !seen[n] {
				complete = false
			}
		}
	}
	complete = complete && highest >= layout.min_pages

	if complete {
		for n in 1 ..= highest {
			name_buf: [PATH_CAP]u8
			name_tmp: [24]u8
			nc := Carve {
				buf = name_tmp[:],
			}
			carve(&nc, "page-")
			carve_u64(&nc, u64(n))
			file, _ := carve(&nc, ".png")
			_ = file
			path := join_into(&name_buf, outdir, string(name_tmp[:nc.n]))
			remaining := u64(MAX_PNG_TOTAL) - fl.totals.bytes
			data, rerr := fs_read_regular(path, remaining, f.a, f.hooks.io)
			kind: u8
			ok := rerr == .None
			// The listing was complete, so a page that is gone or changes size
			// while it is read is retried, not remembered as invalid.
			#partial switch rerr {
			case .Oom, .Transient, .Missing, .Short, .Long:
				kind = 1
			}
			info: Png_Info
			if ok {
				perr: Png_Error
				info, perr = png_validate(data, f.a)
				ok = perr == .None
				if perr == .Oom {
					kind = 1
				}
			}
			if ok {
				// Fixed axes must match exactly, auto axes must stay in the guarded bound.
				ok = axis_matches(layout.width_fixed, layout.width_pt, u64(info.width)) &&
				     axis_matches(layout.height_fixed, layout.height_pt, u64(info.height))
			}
			before := fl.totals.pages
			step(fl, Action{op = .Page, ok = ok, kind = kind, w = u64(info.width), h = u64(info.height), n = u64(len(data))})
			if ok && fl.totals.pages == before + 1 {
				// the set takes ownership of the encoded bytes
				if _, aerr := append(&f.pages, m.Page{png = data, width = info.width, height = info.height}); aerr != nil {
					delete(data, f.a)
					fl.bad = true
					fl.verdict = .Temporary
					fl.totals = {}
					break
				}
			} else {
				if data != nil {
					delete(data, f.a)
				}
				break
			}
		}
	}
	step(fl, Action{op = .Validate, ok = complete && !fl.bad})
}
