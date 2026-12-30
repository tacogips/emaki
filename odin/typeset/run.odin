#+private
package typeset

// One request, end to end: validate placement, build the compiler input, choose
// the fonts, run the pinned compiler once inside its confinement in a private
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
	fonts_set:       bool, // fonts replaces the listed system fonts
	fonts:           [FONT_COUNT]string,
	profile:         string, // replaces the sandbox profile, for the controls
	memory_limit:    u64, // replaces MEMORY_LIMIT when not zero
	output_limit:    u64, // replaces MAX_PNG_TOTAL for the running output when not zero
	before_launch:   proc(data: rawptr, dir: string), // the job is laid out
	proxy:           string, // replaces the proxy address, to observe a download attempt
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
	detail:  Detail, // why this request gave no pages
	called:  bool, // the provider ran in this call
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

// Translates LaTeX for a launch. No length is estimated: the pages that the
// compiler draws decide. A refusal is recorded with its place in the body.
translate_latex :: proc(f: ^Frame, syntax: m.Syntax, trimmed, body: string) -> (t: Translated, fail: Fail) {
	e: Emitter
	emitter_init(&e, f.a)
	defer emitter_destroy(&e)
	ok := parse_body(&e, syntax, trimmed)
	if !ok || e.fail != .None || len(e.est) == 0 {
		if e.fail == .Oom {
			return {}, .Oom
		}
		offset := int(uintptr(raw_data(e.refused))) - int(uintptr(raw_data(body)))
		if e.refused != "" && offset >= 0 && offset < len(body) {
			line, column := body_place(body, offset)
			detail_refuse(&f.detail, .Unsupported, line, column, e.refused)
		}
		return {}, .Reject
	}
	layout := Layout {
		width_fixed  = !auto_width_policy(&e, syntax),
		height_fixed = use_fixed_height(u64(len(e.buf)), u64(e.lines)),
		width_pt     = FIXED_WIDTH_PT,
		height_pt    = FIXED_HEIGHT_PT,
	}
	h: Emitter
	emitter_init(&h, f.a)
	defer emitter_destroy(&h)
	if !emit_header(&h, layout) {
		return {}, .Oom if h.fail == .Oom else .Reject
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
	f.detail = {}
	f.called = true
	d := run_inner(f, req, body)
	f.info.disposition = d
	f.info.pages = len(f.pages)
	return d
}

// The Typst syntaxes hand their source to the compiler. LaTeX is translated by
// the closed grammar first.
@(private = "file")
is_typst :: proc "contextless" (s: m.Syntax) -> bool {
	#partial switch s {
	case .Typst, .Typst_Fragment, .Typst_Math:
		return true
	}
	return false
}

// What run_flight needs beyond the source.
Job :: struct {
	source:  []u8,
	layout:  Layout,
	typst:   bool,
	math:    bool,
	trim:    Trim,
	fonts:   [FONT_COUNT]string, // empty when not linked
}

@(private = "file")
run_inner :: proc(f: ^Frame, req: m.Request, body: string) -> Disposition {
	if !placement_ok(req.syntax, req.placement) {
		detail_refuse(&f.detail, .Unsupported, message = "this syntax cannot be placed here")
		return .Rejected
	}
	trimmed := trim_ws(body)
	if len(trimmed) == 0 {
		detail_refuse(&f.detail, .Empty)
		return .Rejected
	}
	if len(body) > m.MAX_RENDER_BODY_BYTES {
		detail_refuse(&f.detail, .Too_Long)
		return .Rejected
	}
	job := Job{typst = is_typst(req.syntax)}
	source: []u8
	if job.typst {
		in_, fail := typst_input(req.syntax, body, f.a, &f.detail)
		if fail != .None {
			return fail_reason(f, fail)
		}
		source, job.layout, job.math, job.trim = in_.source, in_.layout, in_.math, in_.trim
	} else {
		tr, fail := translate_latex(f, req.syntax, trimmed, body)
		if fail != .None {
			return fail_reason(f, fail)
		}
		source, job.layout = tr.source, tr.layout
	}
	defer delete(source, f.a)
	job.source = source
	if f.hooks.source_override != "" {
		bump(&g_stats.injected)
		job.source = transmute([]u8)f.hooks.source_override
	}

	paths := DEFAULT_FONTS
	if f.hooks.fonts_set {
		paths = f.hooks.fonts
	}
	choice, fail := choose_fonts(body, job.typst, paths, f.a, &f.detail)
	if fail != .None {
		return fail_reason(f, fail)
	}
	for i in 0 ..< FONT_COUNT {
		if choice.link[i] {
			job.fonts[i] = paths[i]
		}
	}
	return run_flight(f, job)
}

@(private = "file")
fail_reason :: proc(f: ^Frame, fail: Fail) -> Disposition {
	if fail == .Oom {
		f.detail = {}
		f.detail.reason = .Out_Of_Memory
	} else {
		detail_refuse(&f.detail, .Unsupported)
	}
	return fail_disposition(fail)
}

@(private = "file")
run_flight :: proc(f: ^Frame, job: Job) -> Disposition {
	cfg := f.cfg
	fl: Flight
	if !path_ok(cfg.compiler) {
		detail_refuse(&f.detail, .No_Compiler)
		return .Temporary
	}
	if !path_ok(cfg.scratch_root) {
		detail_refuse(&f.detail, .Scratch)
		return .Temporary
	}
	deadline_ms := cfg.deadline_ms
	if deadline_ms <= 0 || deadline_ms > DEFAULT_DEADLINE_MS {
		deadline_ms = DEFAULT_DEADLINE_MS
	}

	// Prepare: an exclusive private directory with the input, the linked fonts
	// and empty package directories only.
	strs, serr := make([]u8, 1 << 15, f.a)
	if serr != nil {
		detail_refuse(&f.detail, .Out_Of_Memory)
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
			_, ok := carve(&c, cfg.scratch_root, "/ts-")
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
		detail_refuse(&f.detail, .Scratch)
		return verdict_disposition(fl.verdict)
	}
	bump(&g_stats.dirs_made)
	f.info.scratch_made = true
	step(&fl, Action{op = .Prepare, ok = true})

	launched := false
	child: Child
	outdir, errfile: string
	outdir, _ = carve(&c, dir, "/out")
	errfile, _ = carve(&c, dir, "/err.txt")
	launched = start_compiler(f, job, &c, dir, &child)
	if !launched {
		bump(&g_stats.launch_fails)
		step(&fl, Action{op = .Launch, ok = false})
	} else {
		child.wait, child.wait_data = f.hooks.wait, f.hooks.data
		f.info.launched = true
		step(&fl, Action{op = .Launch, ok = true})
		wait_for_child(f, &fl, &child, deadline_ms, outdir, errfile, job)
	}

	if fl.phase == .Exited {
		if f.hooks.before_collect != nil {
			f.hooks.before_collect(f.hooks.data, dir)
		}
		collect_pages(f, &fl, outdir, job)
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
		detail_refuse(&f.detail, .Scratch)
		return .Temporary
	}
	if fl.verdict != .Pages {
		switch {
		case !cleanup_ok || !removed:
			detail_refuse(&f.detail, .Scratch)
		case fl.verdict == .Invalid:
			detail_refuse(&f.detail, .Bad_Output)
		case fl.verdict == .Temporary:
			detail_refuse(&f.detail, .Compiler_Failed)
		}
	}
	return verdict_disposition(fl.verdict)
}

// Lays out the job directory and starts the confined compiler. The reason of a
// refusal is recorded. Only the launched child is returned as true.
@(private = "file")
start_compiler :: proc(f: ^Frame, job: Job, c: ^Carve, dir: string, child: ^Child) -> bool {
	exe_buf: [PATH_CAP]u8
	exe, exe_ok := fs_real(f.cfg.compiler, &exe_buf)
	if !exe_ok || !path_ok(exe) {
		detail_refuse(&f.detail, .No_Compiler)
		return false
	}
	sandbox_buf: [PATH_CAP]u8
	if _, ok := fs_real(SANDBOX_EXEC, &sandbox_buf); !ok {
		detail_refuse(&f.detail, .No_Confinement)
		return false
	}
	job_buf: [PATH_CAP]u8
	jobdir, job_ok := fs_real(dir, &job_buf)
	if !job_ok || !path_ok(jobdir) {
		detail_refuse(&f.detail, .Scratch)
		return false
	}

	doc, _ := carve(c, jobdir, "/doc")
	input, _ := carve(c, jobdir, "/doc/main.typ")
	out, _ := carve(c, jobdir, "/out")
	fontdir, _ := carve(c, jobdir, "/fonts")
	pkg, _ := carve(c, jobdir, "/pkg")
	cache, _ := carve(c, jobdir, "/pkgcache")
	errfile, _ := carve(c, jobdir, "/err.txt")
	pattern, _ := carve(c, jobdir, "/out/page-{p}.png")
	for path in ([?]string{doc, out, fontdir, pkg, cache}) {
		if len(path) == 0 {
			detail_refuse(&f.detail, .Scratch)
			return false
		}
		if ok, _ := fs_mkdir(path); !ok {
			detail_refuse(&f.detail, .Scratch)
			return false
		}
	}
	if len(input) == 0 || len(errfile) == 0 || len(pattern) == 0 || !fs_write_new(input, job.source) {
		detail_refuse(&f.detail, .Scratch)
		return false
	}

	// The fonts of this job: a link each in the font directory, and its real path
	// for the profile.
	font_bufs: [FONT_COUNT][PATH_CAP]u8
	font_args: [FONT_COUNT]string
	linked := false
	for i in 0 ..< FONT_COUNT {
		value := "/dev/null"
		if job.fonts[i] != "" {
			real, ok := fs_real(job.fonts[i], &font_bufs[i])
			if ok && path_ok(real) {
				name := [?]u8{'/', u8('0' + i), '.', 't', 't', 'c'}
				link, _ := carve(c, fontdir, string(name[:]))
				if len(link) == 0 || !fs_link(real, link) {
					detail_refuse(&f.detail, .Scratch)
					return false
				}
				value, linked = real, true
			}
		}
		key := [?]u8{'F', 'O', 'N', 'T', u8('0' + i), '='}
		arg, _ := carve(c, string(key[:]), value)
		font_args[i] = arg
	}

	exe_param, _ := carve(c, "EXE=", exe)
	job_param, _ := carve(c, "JOB=", jobdir)
	out_param, _ := carve(c, "OUT=", out)
	home, _ := carve(c, "HOME=", jobdir)
	tmp, _ := carve(c, "TMPDIR=", jobdir)
	xdg, _ := carve(c, "XDG_CACHE_HOME=", cache)
	pkg_env, _ := carve(c, "TYPST_PACKAGE_PATH=", pkg)
	cache_env, _ := carve(c, "TYPST_PACKAGE_CACHE_PATH=", cache)
	proxy := PROXY if f.hooks.proxy == "" else f.hooks.proxy
	http_env, _ := carve(c, "HTTPS_PROXY=", proxy)
	http_lower, _ := carve(c, "https_proxy=", proxy)
	all_env, _ := carve(c, "ALL_PROXY=", proxy)
	laid_out := len(exe_param) > 0 && len(job_param) > 0 && len(out_param) > 0 && len(home) > 0 && len(tmp) > 0 &&
	            len(xdg) > 0 && len(pkg_env) > 0 && len(cache_env) > 0 && len(http_env) > 0 && len(http_lower) > 0 &&
	            len(all_env) > 0 && len(font_args[0]) > 0 && len(font_args[1]) > 0 && len(font_args[2]) > 0
	if !laid_out {
		detail_refuse(&f.detail, .Scratch)
		return false
	}
	if f.hooks.fail_launch {
		bump(&g_stats.injected)
		detail_refuse(&f.detail, .Compiler_Failed)
		return false
	}

	if f.hooks.before_launch != nil {
		f.hooks.before_launch(f.hooks.data, jobdir)
	}
	profile := PROFILE if f.hooks.profile == "" else f.hooks.profile
	argv: [48]string
	n := 0
	push :: proc(argv: ^[48]string, n: ^int, parts: ..string) {
		for p in parts {
			argv[n^] = p
			n^ += 1
		}
	}
	push(&argv, &n, SANDBOX_EXEC, "-D", exe_param, "-D", job_param, "-D", out_param)
	push(&argv, &n, "-D", font_args[0], "-D", font_args[1], "-D", font_args[2], "-p", profile)
	push(&argv, &n, exe, "compile", "--root", doc, "--package-path", pkg, "--package-cache-path", cache)
	push(&argv, &n, "--ignore-system-fonts")
	if linked {
		push(&argv, &n, "--font-path", fontdir)
	}
	push(&argv, &n, "--creation-timestamp", "0", "--diagnostic-format", "short", "--format", "png", "--ppi", "144")
	push(&argv, &n, "--pages", PAGE_RANGE, "-j", "1", "main.typ", pattern)
	env := [?]string{home, tmp, xdg, pkg_env, cache_env, "LC_ALL=C", "NO_COLOR=1", http_env, http_lower, all_env}

	launched: bool
	child^, launched = proc_spawn(SANDBOX_EXEC, argv[:n], env[:], doc, f.a, errfile)
	if !launched {
		detail_refuse(&f.detail, .Compiler_Failed)
	}
	return launched
}

discard_pages :: proc(f: ^Frame) {
	for pg in f.pages {
		delete(pg.png, f.a)
	}
	clear(&f.pages)
}

// Polls the child with a monotonic deadline until it exits, the deadline
// passes, the host cancels, a limit is exceeded or a wait fails. Every path ends
// with the model recording either Exit or Abort followed by Reap. A Reap that
// the wait did not confirm is recorded as lost and never counted.
@(private = "file")
wait_for_child :: proc(f: ^Frame, fl: ^Flight, child: ^Child, deadline_ms: int, outdir, errfile: string, job: Job) {
	start := time.tick_now()
	checked := start
	if f.hooks.after_launch != nil {
		f.hooks.after_launch(f.hooks.data, child)
	}
	memory_limit := f.hooks.memory_limit if f.hooks.memory_limit != 0 else u64(MEMORY_LIMIT)
	output_limit := f.hooks.output_limit if f.hooks.output_limit != 0 else u64(MAX_PNG_TOTAL)
	unread := 0
	polls := 0
	for {
		state, code := proc_poll(child)
		if f.hooks.fail_wait && state == .Running {
			bump(&g_stats.injected)
			state = .Failed
		}
		switch state {
		case .Exited:
			// a compiler that wrote too much and finished between two looks
			if code == 0 && output_exceeded(outdir, errfile, output_limit) {
				detail_refuse(&f.detail, .Output)
				step(fl, Action{op = .Exit, ok = false, kind = 1})
				return
			}
			exit_reason(f, code, errfile, job)
			cannot := code == EXIT_BAD_PROFILE || code == EXIT_CANNOT_START
			step(fl, Action{op = .Exit, ok = code == 0, kind = 1 if cannot else 0})
			return
		case .Signaled:
			detail_refuse(&f.detail, .Compiler_Failed, message = "the compiler was stopped by a signal")
			step(fl, Action{op = .Exit, ok = false, kind = 1})
			return
		case .Failed:
			detail_refuse(&f.detail, .Compiler_Failed, message = "the compiler could not be waited for")
			abort_child(fl, child, ABORT_WAIT_FAILED)
			return
		case .Running:
		}
		if f.cfg.cancel != nil && sync.atomic_load(f.cfg.cancel) != 0 {
			detail_refuse(&f.detail, .Cancelled)
			abort_child(fl, child, ABORT_CANCEL)
			return
		}
		now := time.tick_now()
		elapsed := int(time.duration_milliseconds(time.tick_diff(start, now)))
		if elapsed >= deadline_ms {
			detail_refuse(&f.detail, .Timed_Out)
			abort_child(fl, child, ABORT_TIMEOUT)
			return
		}
		if bytes, ok := child_footprint(child.pid); ok {
			unread = 0
			if bytes > memory_limit {
				detail_refuse(&f.detail, .Memory)
				abort_child(fl, child, ABORT_TIMEOUT)
				return
			}
		} else {
			unread += 1
			if unread >= FOOTPRINT_FAILURES {
				detail_refuse(&f.detail, .Memory, message = "the memory of the compiler cannot be read")
				abort_child(fl, child, ABORT_TIMEOUT)
				return
			}
		}
		if time.duration_milliseconds(time.tick_diff(checked, now)) >= OUTPUT_POLL_MS {
			checked = now
			if output_exceeded(outdir, errfile, output_limit) {
				detail_refuse(&f.detail, .Output)
				abort_child(fl, child, ABORT_TIMEOUT)
				return
			}
		}
		polls += 1
		time.sleep(time.Millisecond if polls < 20 else 5 * time.Millisecond)
	}
}

// Whether the pages written so far or the diagnostics exceed their limits.
@(private = "file")
output_exceeded :: proc(outdir, errfile: string, limit: u64) -> bool {
	_, _, err_size := fs_kind(errfile)
	if err_size > STDERR_LIMIT {
		return true
	}
	l: Dir_List
	fs_list(outdir, &l)
	total: u64
	for i in 0 ..< l.count {
		path_buf: [PATH_CAP]u8
		path := join_into(&path_buf, outdir, list_name(&l, i))
		_, _, size := fs_kind(path)
		total += min(size, limit + 1)
		if total > limit {
			return true
		}
	}
	return l.overflow
}

// The reason of an exit status. A compiler refusal is read from its standard
// error and mapped back into the request body.
@(private = "file")
exit_reason :: proc(f: ^Frame, code: int, errfile: string, job: Job) {
	switch code {
	case 0:
		return
	case EXIT_BAD_PROFILE, EXIT_CANNOT_START:
		detail_refuse(&f.detail, .No_Confinement)
	case EXIT_COMPILE_ERROR:
		data, err := fs_read_regular(errfile, STDERR_LIMIT, f.a, {})
		defer delete(data, f.a)
		found: Diagnostic
		if err == .None {
			found = parse_diagnostic(string(data))
		}
		if !found.found {
			detail_refuse(&f.detail, .Compile_Error)
			return
		}
		line, column := 0, 0
		if job.typst {
			line, column = map_place(job.math, job.trim, found.line, found.column)
		}
		access, package_load := file_access_message(found.message)
		message := "packages are not available" if package_load else found.message
		detail_refuse(&f.detail, .File_Access if access else .Compile_Error, line, column, message)
	case:
		detail_refuse(&f.detail, .Compiler_Failed)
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
collect_pages :: proc(f: ^Frame, fl: ^Flight, outdir: string, job: Job) {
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
			if n == MAX_PAGES + 1 {
				detail_refuse(&f.detail, .Too_Many_Pages)
			}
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
			case .Oom:
				kind = 1
				detail_refuse(&f.detail, .Out_Of_Memory)
			case .Transient, .Missing, .Short, .Long:
				kind = 1
				detail_refuse(&f.detail, .Scratch)
			case .Oversized:
				if remaining < MAX_PNG_TOTAL {
					detail_refuse(&f.detail, .Output)
				}
			}
			info: Png_Info
			if ok {
				perr: Png_Error
				info, perr = png_validate(data, f.a)
				bump(&g_stats.pages_validated)
				ok = perr == .None
				if perr == .Oom {
					kind = 1
					detail_refuse(&f.detail, .Out_Of_Memory)
				} else if perr == .Limit {
					detail_refuse(&f.detail, .Too_Large)
				}
			}
			if ok && !job.typst {
				// The source was generated, so a fixed axis must match exactly. A
				// document may set its own Typst page, which only the limits check.
				ok = (!job.layout.width_fixed || axis_matches(true, job.layout.width_pt, u64(info.width))) &&
				     (!job.layout.height_fixed || axis_matches(true, job.layout.height_pt, u64(info.height)))
			}
			if ok {
				if _, admitted := admit_page(fl.totals, u64(info.width), u64(info.height), u64(len(data))); !admitted {
					detail_refuse(&f.detail, .Too_Large)
				}
			}
			before := fl.totals.pages
			step(fl, Action{op = .Page, ok = ok, kind = kind, w = u64(info.width), h = u64(info.height), n = u64(len(data))})
			if ok && fl.totals.pages == before + 1 {
				// the set takes ownership of the encoded bytes
				if _, aerr := append(&f.pages, m.Page{png = data, width = info.width, height = info.height}); aerr != nil {
					delete(data, f.a)
					fl.bad = true
					detail_refuse(&f.detail, .Out_Of_Memory)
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
