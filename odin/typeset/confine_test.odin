#+test
#+build darwin
package typeset

// Hostile documents and limits against the real pinned compiler: every denial of
// the sandbox profile and of the limits, each with its allowed control where one
// exists. No control allows anything but localhost, and no import ever runs
// without a profile.

import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import m "../markup"

// Renders a standalone Typst document and requires that nothing is left behind.
typst_render :: proc(t: ^testing.T, cfg: ^Config, source: string, hooks := Hooks{}, loc := #caller_location) -> (r: Render, ok: bool) {
	doc := parse_text(t, source, .Typst) or_return
	defer m.destroy(&doc)
	before := stats_snapshot()
	r = direct(cfg, &doc, 0, hooks)
	expect_clean(t, cfg, before, loc)
	return r, true
}

// The source is refused with the reason and draws nothing.
hostile_refused :: proc(t: ^testing.T, cfg: ^Config, source: string, reason: Reason, hooks := Hooks{}, loc := #caller_location) {
	r, ok := typst_render(t, cfg, source, hooks, loc)
	if !ok {
		return
	}
	defer m.result_destroy(&r.res)
	testing.expectf(t, len(m.view(&r.res).pages) == 0, "%q drew pages", source, loc = loc)
	testing.expectf(t, r.detail.reason == reason, "%q: %v %s, expected %v", source, r.detail.reason,
		detail_message(&r.detail), reason, loc = loc)
}

hostile_pages :: proc(t: ^testing.T, cfg: ^Config, source: string, pages: int, hooks := Hooks{}, loc := #caller_location) {
	r, ok := typst_render(t, cfg, source, hooks, loc)
	if !ok {
		return
	}
	defer m.result_destroy(&r.res)
	testing.expectf(t, len(m.view(&r.res).pages) == pages, "%d pages, expected %d: %v %s", len(m.view(&r.res).pages),
		pages, r.detail.reason, detail_message(&r.detail), loc = loc)
}

// The fixed profile plus one rule, for a control that must be allowed.
widened_profile :: proc(rule: ..string) -> string {
	parts := make([dynamic]string, context.temp_allocator)
	append(&parts, PROFILE)
	for r in rule {
		append(&parts, r)
	}
	return strings.concatenate(parts[:], context.temp_allocator)
}

// A file beside the scratch root, which must stay empty.
outside_file :: proc(t: ^testing.T, cfg: Config, name, text: string) -> (path: string, ok: bool) {
	wanted := strings.concatenate({cfg.scratch_root, "-", name}, context.temp_allocator)
	if err := os.write_entire_file(wanted, text); err != nil {
		testing.expectf(t, false, "cannot write %q: %v", wanted, err)
		return "", false
	}
	buf: [PATH_CAP]u8
	real := fs_real(wanted, &buf) or_return
	return strings.clone(real, context.temp_allocator), true
}

@(test)
hostile_reads_are_refused_and_reach_nothing :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	for source in ([]string {
			"#read(\"/etc/hosts\")",
			"#image(\"/etc/hosts.png\")",
			"#include \"/etc/hosts\"",
			"#plugin(\"a.wasm\")",
			"#read(\"missing.txt\")",
		}) {
		hostile_refused(t, &cfg, source, .File_Access)
	}
	// The compiler's own root check refuses to leave the root.
	for source in ([]string{"#read(\"../err.txt\")", "#read(\"../../outside\")"}) {
		r, rok := typst_render(t, &cfg, source)
		if !rok {
			continue
		}
		testing.expectf(t, len(m.view(&r.res).pages) == 0, "%q drew pages", source)
		testing.expectf(t, r.detail.reason == .File_Access || r.detail.reason == .Compile_Error, "%q: %v", source, r.detail.reason)
		m.result_destroy(&r.res)
	}
}

@(test)
the_root_holds_only_the_document :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	// The job directory holds the diagnostics file and the font links. A root
	// above the document would put them in reach.
	hostile_refused(t, &cfg, "#read(\"/err.txt\")", .File_Access)
	hostile_refused(t, &cfg, "#read(\"/fonts/0.ttc\", encoding: none).len()", .File_Access)
	// The document itself is the only file there.
	hostile_pages(t, &cfg, "#read(\"/main.typ\").len()", 1)
}

@(private = "file")
Link_Target :: struct {
	target: string,
}

@(private = "file")
plant_link :: proc(data: rawptr, dir: string) {
	link := strings.concatenate({dir, "/doc/link.txt"}, context.temp_allocator)
	assert(fs_link((^Link_Target)(data).target, link), "cannot plant the link")
}

@(test)
a_symlink_out_of_the_job_is_denied_by_the_profile :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	path, pok := outside_file(t, cfg, "secret.txt", "secret")
	if !pok {
		return
	}
	defer os.remove(path)
	target := Link_Target{path}
	hooks := Hooks{data = &target, before_launch = plant_link}
	hostile_refused(t, &cfg, "#read(\"link.txt\")", .File_Access, hooks)
	// Control: with that one file readable the same document draws.
	hooks.profile = widened_profile("(allow file-read* (literal \"", path, "\"))\n")
	hostile_pages(t, &cfg, "#read(\"link.txt\")", 1, hooks)
}

// Whether a connection is waiting at the listener, and what it asked for.
@(private = "file")
connection_request :: proc(listener: net.TCP_Socket, buf: []u8) -> (text: string, connected: bool) {
	for _ in 0 ..< 50 {
		client, _, err := net.accept_tcp(listener)
		if err == nil {
			defer net.close(client)
			_ = net.set_blocking(client, true)
			n, _ := net.recv_tcp(client, buf)
			return string(buf[:max(n, 0)]), true
		}
		time.sleep(10 * time.Millisecond)
	}
	return "", false
}

@(test)
a_package_import_reaches_no_network :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cfg.deadline_ms = 3000
	listener, err := net.listen_tcp({net.IP4_Loopback, 0})
	if !testing.expectf(t, err == nil, "cannot listen on loopback: %v", err) {
		return
	}
	defer net.close(listener)
	_ = net.set_blocking(listener, false)
	bound, berr := net.bound_endpoint(listener)
	if !testing.expectf(t, berr == nil, "no endpoint: %v", berr) {
		return
	}
	port: [8]u8
	proxy := strings.concatenate({"http://127.0.0.1:", itoa(port[:], bound.port)}, context.temp_allocator)

	source := "#import \"@preview/example:0.1.0\""
	buf: [512]u8
	hostile_refused(t, &cfg, source, .File_Access, Hooks{proxy = proxy})
	_, reached := connection_request(listener, buf[:])
	testing.expect(t, !reached, "a confined compiler reached the loopback proxy")

	// Control: with loopback allowed, the download attempt arrives at the proxy.
	control := Hooks{proxy = proxy, profile = widened_profile("(allow network-outbound (remote ip \"localhost:*\"))\n")}
	r, rok := typst_render(t, &cfg, source, control)
	if rok {
		m.result_destroy(&r.res)
	}
	text, arrived := connection_request(listener, buf[:])
	testing.expectf(t, arrived && strings.has_prefix(text, "CONNECT packages.typst.org:443"), "control: %v %q", arrived, text)
}

@(private = "file")
itoa :: proc(buf: []u8, value: int) -> string {
	k := len(buf)
	x := value
	for {
		k -= 1
		buf[k] = u8('0' + x % 10)
		x /= 10
		if x == 0 || k == 0 {
			break
		}
	}
	return string(buf[k:])
}

// Runs /bin/bash under the fixed profile in a job laid out like a real one.
@(private = "file")
confined_bash :: proc(t: ^testing.T, job, script: string) -> (code: int, ran: bool) {
	join :: proc(parts: ..string) -> string {
		return strings.concatenate(parts, context.temp_allocator)
	}
	argv := []string {
		SANDBOX_EXEC, "-D", "EXE=/bin/bash", "-D", join("JOB=", job), "-D", join("OUT=", job, "/out"), "-D",
		"FONT0=/dev/null", "-D", "FONT1=/dev/null", "-D", "FONT2=/dev/null", "-p", PROFILE, "/bin/bash", "-c", script,
	}
	child, launched := proc_spawn(SANDBOX_EXEC, argv, {"LC_ALL=C"}, job, context.allocator)
	if !testing.expect(t, launched, "bash did not start") {
		return 0, false
	}
	start := time.tick_now()
	for {
		state, status := proc_poll(&child)
		if state == .Exited {
			return status, true
		}
		if state != .Running || time.duration_seconds(time.tick_since(start)) > 20 {
			proc_kill_reap(&child)
			testing.expectf(t, false, "bash did not finish: %v", state)
			return 0, false
		}
		time.sleep(5 * time.Millisecond)
	}
}

@(test)
the_profile_allows_writes_only_to_the_page_directory :: proc(t: ^testing.T) {
	job, ok := bash_job(t, "write")
	if !ok {
		return
	}
	defer fs_remove_tree(job)
	// Allowed control first, so that a broken start cannot pass as a denial.
	code, ran := confined_bash(t, job, "echo ok > out/allowed")
	testing.expectf(t, ran && code == 0, "writing a page was denied: %d", code)
	for script in ([]string {
			"echo no > doc/denied",
			"echo no > denied",
			"echo no > /tmp/emaki-typeset-denied",
			"read line < /etc/hosts",
			"/bin/ls /",
			"exec 3<>/dev/tcp/127.0.0.1/9",
		}) {
		status, done := confined_bash(t, job, script)
		testing.expectf(t, done && status != 0, "%q was allowed", script)
	}
	for name in ([]string{"/doc/denied", "/denied"}) {
		testing.expectf(t, !os.exists(strings.concatenate({job, name}, context.temp_allocator)), "%s was written", name)
	}
}

@(test)
the_profile_denies_a_second_process :: proc(t: ^testing.T) {
	job, ok := bash_job(t, "fork")
	if !ok {
		return
	}
	defer fs_remove_tree(job)
	code, ran := confined_bash(t, job, "echo ok > out/first")
	testing.expectf(t, ran && code == 0, "the control did not run: %d", code)
	// A subshell is a fork without another program.
	_, _ = confined_bash(t, job, "( echo no > out/forked )")
	testing.expect(t, !os.exists(strings.concatenate({job, "/out/forked"}, context.temp_allocator)), "a fork ran")
}

// A job directory with doc and out, by its real path.
@(private = "file")
bash_job :: proc(t: ^testing.T, name: string) -> (job: string, ok: bool) {
	cfg := real_config(t) or_return
	wanted := strings.concatenate({cfg.scratch_root, "-bash-", name}, context.temp_allocator)
	fs_remove_tree(wanted)
	for part in ([]string{"", "/doc", "/out"}) {
		made, _ := fs_mkdir(strings.concatenate({wanted, part}, context.temp_allocator))
		if !testing.expectf(t, made, "cannot make %s%s", wanted, part) {
			return "", false
		}
	}
	buf: [PATH_CAP]u8
	real := fs_real(wanted, &buf) or_return
	return strings.clone(real, context.temp_allocator), true
}

@(test)
a_doubling_array_is_stopped_by_the_memory_limit :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	hostile_refused(t, &cfg, "#let a = range(1000)\n#for i in range(9999) { a += a }", .Memory)
	hostile_refused(t, &cfg, "#set page(width: 100000pt, height: 100000pt)\nx", .Memory)
}

@(test)
endless_work_is_stopped_by_the_deadline :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	cfg.deadline_ms = 1000
	start := time.tick_now()
	r, rok := typst_render(t, &cfg, "#(\"a\" * 9999999999).len()")
	if !rok {
		return
	}
	defer m.result_destroy(&r.res)
	testing.expectf(t, r.detail.reason == .Timed_Out || r.detail.reason == .Memory, "%v", r.detail.reason)
	testing.expect(t, time.duration_seconds(time.tick_since(start)) < 20, "the deadline did not end the run")
}

@(private = "file")
pages_of :: proc(breaks: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< breaks {
		if i > 0 {
			// one line, so that the pages keep their automatic height
			strings.write_string(&b, "#pagebreak()")
		}
		strings.write_string(&b, "x")
	}
	return strings.to_string(b)
}

@(test)
page_and_pixel_limits_decide_long_documents :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	hostile_pages(t, &cfg, pages_of(32), 32)
	hostile_refused(t, &cfg, pages_of(33), .Too_Many_Pages)
	// Full pages of 480 by 720 pt: eleven fit in the pixel limit, twelve do not.
	full :: proc(n: int) -> string {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "#set page(height: 720pt)\n")
		strings.write_string(&b, pages_of(n))
		return strings.to_string(b)
	}
	hostile_pages(t, &cfg, full(11), 11)
	hostile_refused(t, &cfg, full(12), .Too_Large)
	// A page side above the pixel limit of a page is refused.
	hostile_refused(t, &cfg, "#set page(width: 5000pt, height: 10pt)\nx", .Too_Large)
}

@(test)
output_beyond_its_limit_stops_the_job :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	hostile_refused(t, &cfg, "x", .Output, Hooks{output_limit = 16})
}

@(test)
a_run_without_confinement_draws_nothing :: proc(t: ^testing.T) {
	cfg, ok := real_config(t)
	if !ok {
		return
	}
	hostile_refused(t, &cfg, "x", .No_Confinement, Hooks{profile = "(version 1"})
	hostile_refused(t, &cfg, "x", .No_Confinement, Hooks{profile = "(version 1)(deny default)"})
	missing := cfg
	missing.compiler = "/nonexistent/compiler"
	hostile_refused(t, &missing, "x", .No_Compiler)
	empty := cfg
	empty.compiler = ""
	hostile_refused(t, &empty, "x", .No_Compiler)
}
