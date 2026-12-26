#+build darwin
#+test
package emaki_diagram_window

// Recoverable startup against strict startup. Scripted sources cover the refusal classes and
// private synthetic files with the default reader cover the bytes written to stderr.

import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import catalog "../diagram_catalog"
import watch "../diagram_watch"
import window "../../vendor/gekko/window"

foreign import capture_libc "system:System"

@(default_calling_convention = "c")
foreign capture_libc {
	@(link_name = "dup")
	sys_dup :: proc(fd: c.int) -> c.int ---
	@(link_name = "dup2")
	sys_dup2 :: proc(from: c.int, to: c.int) -> c.int ---
}

recover_host :: proc(f: ^Lib_Fake, doc: string) -> (h: ^Host, ok: bool) {
	made, h_err := host_make(false)
	assert(h_err == nil)
	h = made
	h.recover = true
	h.reader = watch.Reader{data = f, read = lib_read, stat = lib_stat}
	h.fake_clock = true
	if !host_open_document(h, doc, "test", f.paths[:f.n]) {
		return h, false
	}
	host_resize(nil, h, HEADLESS_METRICS)
	return h, true
}

@(test)
missing_and_malformed_libraries_open_on_the_builtin_baseline_and_repair_in_place :: proc(t: ^testing.T) {
	for broken in 0 ..< 2 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		context.allocator = mem.tracking_allocator(&track)

		f: Lib_Fake
		base := lib_line("custom/rect")
		fake_one(&f, "not json\n")
		f.present[0] = broken == 1
		want := "read: source 1 (lib.jsonl): file not found" if broken == 0 else "parse: source 1 (lib.jsonl) line 1: "
		h, ok := recover_host(&f, SMOKE_FIXTURE)
		if !testing.expect(t, ok, diag_text(h)) {
			host_free(h)
			return
		}
		testing.expect(t, consumer_install(h, nil))
		testing.expect(t, h.degraded && !h.libs.has_active && watch.active_catalog(h.libs) == nil)
		testing.expect(t, h.active_cat == &h.catalog_res.catalog && host_single_authority(h))
		testing.expect_value(t, len(shape_defs(h)), 11)
		warning := strings.clone(string(h.warning[:h.warning_len]), context.temp_allocator)
		testing.expect(t, strings.has_prefix(warning, want), warning)
		testing.expect(t, strings.contains(title_of(h), warning), title_of(h))
		set_status(h, "saved")
		testing.expect(t, strings.contains(title_of(h), warning) && strings.contains(title_of(h), "saved"))

		// Editing works through the warning and an unchanged failure retries silently.
		drag_box(h, 90, 160)
		reads := f.reads
		testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Failed)
		testing.expect(t, f.reads > reads)
		testing.expect_value(t, h.consumer.errors, 0)
		testing.expect_value(t, string(h.warning[:h.warning_len]), warning)

		f.present[0] = true
		f.bytes[0] = base
		testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
		testing.expect(t, !h.degraded && h.warning_len == 0 && h.libs.has_active)
		testing.expect_value(t, len(shape_defs(h)), 12)
		testing.expect_value(t, h.consumer.reloaded, 1)
		// The drag made before the repair is delivered first, then the one reload.
		testing.expect_value(t, h.consumer.nevents, 2)
		testing.expect_value(t, h.consumer.events[0], Consumer_Event{kind = .Changed})
		testing.expect_value(t, h.consumer.events[1], Consumer_Event{kind = .Libraries_Reloaded, count = 12, epoch = h.binding.catalog_epoch})
		testing.expect(t, !h.lc.clean)
		testing.expect(t, press(h, window.KEY_Z, {.Command}))
		testing.expect(t, h.lc.clean, "history survived the repair")
		testing.expect(t, host_single_authority(h))
		host_free(h)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
}

@(test)
closing_a_degraded_window_never_frees_the_builtins_through_the_watcher :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	f: Lib_Fake
	fake_one(&f, "")
	f.present[0] = false
	h, ok := recover_host(&f, SMOKE_FIXTURE)
	testing.expect(t, ok)
	_ = tick(h, INTERVAL)
	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

Scripted_Sources :: struct {
	status: [3]watch.Read_Status,
	body:   [3]string,
	reads:  int,
	heals:  bool, // the first source appears after its first read
}

scripted_source_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: watch.Ident, st: watch.Read_Status) {
	s := (^Scripted_Sources)(data)
	i := int(path[0] - 'a')
	s.reads += 1
	status := s.status[i]
	if s.heals && s.reads > 1 && i == 0 {status = .Ok}
	if status != .Ok {return nil, {}, status}
	out, err := make([]byte, len(s.body[i]), a)
	if err != nil {return nil, {}, .Allocation}
	copy(out, s.body[i])
	return out, watch.Ident{dev = 1, ino = u64(i + 1), size = i64(len(out))}, .Ok
}

scripted_opens :: proc(s: ^Scripted_Sources, n: int, doc: string) -> (opened: bool, message: string) {
	h, h_err := host_make(false)
	assert(h_err == nil)
	defer host_free(h)
	h.recover = true
	h.reader = watch.Reader{data = s, read = scripted_source_read}
	paths := [3]string{"a", "b", "c"}
	opened = host_open_document(h, doc, "test", paths[:n])
	message, _ = strings.clone(diag_text(h), context.temp_allocator)
	return
}

@(test)
recovery_refuses_every_unsafe_or_unestablished_case :: proc(t: ^testing.T) {
	good := lib_line("custom/rect")
	// A repairable first source never masks a later unsafe one.
	for status in ([]watch.Read_Status{.Symlink, .Not_Regular, .Too_Large, .Open, .Read, .Changed, .Allocation, .Budget}) {
		s := Scripted_Sources{status = {.Missing, status, .Ok}}
		opened, message := scripted_opens(&s, 2, SMOKE_FIXTURE)
		testing.expectf(t, !opened, "%v after a missing source", status)
		testing.expect_value(t, message, "read: source 1 (a): file not found")
		s = Scripted_Sources{status = {status, .Missing, .Ok}}
		opened, _ = scripted_opens(&s, 2, SMOKE_FIXTURE)
		testing.expectf(t, !opened, "%v first", status)
	}
	// Merge conflicts among the later valid sources.
	s := Scripted_Sources{status = {.Missing, .Ok, .Ok}, body = {"", good, good}}
	opened, _ := scripted_opens(&s, 3, SMOKE_FIXTURE)
	testing.expect(t, !opened, "a later conflict")
	// The files change between the two looks.
	s = Scripted_Sources{status = {.Missing, .Ok, .Ok}, body = {good, "", ""}, heals = true}
	opened, _ = scripted_opens(&s, 1, SMOKE_FIXTURE)
	testing.expect(t, !opened, "a race")
	// A document that needs a library shape is incompatible with the builtins.
	s = Scripted_Sources{status = {.Missing, .Ok, .Ok}}
	message: string
	opened, message = scripted_opens(&s, 1, LIB_DOC)
	testing.expect(t, !opened)
	testing.expect_value(t, message, "read: source 1 (a): file not found")
	// Several repairable sources are accepted together.
	s = Scripted_Sources{status = {.Missing, .Ok, .Ok}, body = {"", "not json\n", good}}
	opened, _ = scripted_opens(&s, 3, SMOKE_FIXTURE)
	testing.expect(t, opened)

	// A change seen by the second pass is a verification race, not a repairable library.
	f: Lib_Fake
	fake_one(&f, good)
	f.flip_at = 1
	f.flip_to = lib_line("custom/rect2")
	h, ok := recover_host(&f, SMOKE_FIXTURE)
	testing.expect(t, !ok && !h.degraded && h.warning_len == 0)
	host_free(h)
	testing.expect(t, watch.load_status_malformed(.Schema) && !watch.load_status_malformed(.Capacity))
	testing.expect(t, !watch.load_status_malformed(catalog.Load_Status.Allocation))
}

// ---- the bytes written to stderr -----------------------------------------------------------------

// Descriptor 2 belongs to the whole test process. A test whose production path prints a
// "diagram-window: " line (run_app, smoke_verdict) holds this shared; a capture holds it alone.
stderr_gate: sync.RW_Mutex

capture_stderr_begin :: proc(path: string) -> c.int {
	fd := sys_open(cpath(path), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, c.int(0o644))
	if fd < 0 {return -1}
	saved := sys_dup(2)
	_ = sys_dup2(fd, 2)
	_ = sys_close(fd)
	return saved
}

capture_stderr_end :: proc(saved: c.int, path: string) -> string {
	_ = sys_dup2(saved, 2)
	_ = sys_close(saved)
	fd := sys_open(cpath(path), O_RDONLY | O_CLOEXEC)
	if fd < 0 {return ""}
	defer sys_close(fd)
	buf := make([]u8, 8192, context.temp_allocator)
	total := 0
	for total < len(buf) {
		remaining := len(buf) - total // int, positive by the loop condition
		n := sys_read(fd, raw_data(buf[total:]), c.size_t(remaining))
		if n <= 0 {break} // end of file or a failed read: never add a negative count
		total += int(n)
	}
	return string(buf[:total])
}

@(test)
strict_and_recoverable_opens_write_their_exact_stderr_line_once :: proc(t: ^testing.T) {
	sync.rw_mutex_lock(&stderr_gate)
	defer sync.rw_mutex_unlock(&stderr_gate)
	fx := fixture_make("warnings")
	defer fixture_destroy(fx)
	doc := fixture_path(fx, "d.jsonl")
	lib := fixture_path(fx, "lib.jsonl")
	log := fixture_path(fx, "stderr.log")
	testing.expect(t, write_file(doc, SMOKE_FIXTURE))

	strict, strict_err := host_make(false)
	assert(strict_err == nil)
	strict.quiet = false
	saved := capture_stderr_begin(log)
	if !testing.expect(t, saved >= 0) {
		host_free(strict)
		return
	}
	opened := host_open_path(strict, doc, {lib})
	written := capture_stderr_end(saved, log)
	testing.expect(t, !opened && strict.win == nil && .Controller not_in strict.up)
	line := fmt.tprintf("diagram-window: read: source 1 (%s): file not found\n", lib)
	testing.expect_value(t, strings.count(written, "diagram-window: "), 1)
	testing.expect(t, strings.contains(written, line), written)
	host_free(strict)

	h, h_err := host_make(false)
	assert(h_err == nil)
	defer host_free(h)
	h.quiet = false
	h.recover = true
	h.fake_clock = true
	saved = capture_stderr_begin(log)
	opened = host_open_path(h, doc, {lib})
	if opened {
		host_resize(nil, h, HEADLESS_METRICS)
		_ = tick(h, INTERVAL) // the same failure again
	}
	written = capture_stderr_end(saved, log)
	testing.expect(t, opened)
	line = fmt.tprintf("diagram-window: libraries: read: source 1 (%s): file not found\n", lib)
	testing.expect_value(t, strings.count(written, "diagram-window: "), 1)
	testing.expect(t, strings.contains(written, line), written)

	// Repair, then a clean strict reopen.
	testing.expect(t, write_file(lib, lib_line("custom/rect")))
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, h.warning_len, 0)
	again, again_err := host_make(false)
	assert(again_err == nil)
	defer host_free(again)
	testing.expect(t, host_open_path(again, doc, {lib}), diag_text(again))
	testing.expect(t, !again.degraded)
}
