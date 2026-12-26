#+build darwin
#+test
package emaki_diagram_window

// External shape libraries in the window: command line, startup, the guarded reload
// transaction, rollback on every failure edge, the idle service gates under a fake clock and
// the library smoke protocol. No window, no GPU, no live GUI: a scripted reader supplies the
// bytes and the production hooks run on a headless Host.

import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import dg "../diagram"
import catalog "../diagram_catalog"
import edit "../diagram_edit"
import input "../diagram_input"
import presenter "../diagram_presenter"
import watch "../diagram_watch"

LIB_DOC :: `{"k":"doc","v":1,"id":"d","title":"T","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"a","shape":"custom/rect","x":40,"y":40,"w":100,"h":100,"z":"a"}` + "\n" + `{"k":"el","id":"b","shape":"flowchart/rect","x":300,"y":40,"w":100,"h":100,"z":"b"}` + "\n" + `{"k":"conn","id":"c","from":{"el":"a","port":"e"},"to":{"el":"b","port":"w"},"z":"c"}` + "\n"

INTERVAL :: u64(250_000_000)

// ---- scripted library files ---------------------------------------------------------------------

Lib_Fake :: struct {
	paths:   [2]string,
	bytes:   [2]string,
	present: [2]bool,
	stamp:   [2]i64,
	n:       int,
	reads:   int,
	read_bytes: int,
	// After the Nth read call replace file 0's bytes (a writer racing the two passes).
	flip_at: int,
	flip_to: string,
	// Runs inside the Nth read call, i.e. inside the reload guard (events that arrive mid-reload).
	on_read_at: int,
	on_read:    proc(data: rawptr),
	on_data:    rawptr,
}

lib_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: watch.Ident, st: watch.Read_Status) {
	f := (^Lib_Fake)(data)
	f.reads += 1
	if f.on_read != nil && f.reads == f.on_read_at {f.on_read(f.on_data)}
	defer if f.flip_at != 0 && f.reads == f.flip_at {
		f.bytes[0] = f.flip_to
		f.stamp[0] += 1
	}
	for i in 0 ..< f.n {
		if f.paths[i] != path {continue}
		if !f.present[i] {return nil, {}, .Missing}
		if u64(len(f.bytes[i])) > limit {return nil, {}, .Too_Large}
		ident := watch.Ident {
			dev     = 1,
			ino     = u64(i + 1),
			size    = i64(len(f.bytes[i])),
			mtime_s = f.stamp[i],
		}
		if len(f.bytes[i]) == 0 {return nil, ident, .Ok}
		out, err := make([]byte, len(f.bytes[i]), a)
		if err != nil {return nil, {}, .Allocation}
		copy(out, f.bytes[i])
		f.read_bytes += len(out)
		return out, ident, .Ok
	}
	return nil, {}, .Missing
}

lib_stat :: proc(data: rawptr, path: string) -> (id: watch.Ident, st: watch.Read_Status) {
	f := (^Lib_Fake)(data)
	for i in 0 ..< f.n {
		if f.paths[i] == path {
			if !f.present[i] {return {}, .Missing}
			return watch.Ident{dev = 1, ino = u64(i + 1), size = i64(len(f.bytes[i])), mtime_s = f.stamp[i]}, .Ok
		}
	}
	return {}, .Missing
}

lib_line :: proc(id: string) -> string {
	asset := catalog.BUILTIN_FLOWCHART_JSONL
	first := strings.index_byte(asset, '\n')
	rest := asset[first + 1:]
	second := strings.index_byte(rest, '\n')
	out, _ := strings.replace(rest[:second + 1], "flowchart/rect", id, 1, context.temp_allocator)
	return out
}

lib_edit :: proc(line, old, replacement: string) -> string {
	out, _ := strings.replace(line, old, replacement, 1, context.temp_allocator)
	return out
}

fake_one :: proc(f: ^Lib_Fake, content: string) {
	f^ = Lib_Fake {
		n = 1,
	}
	f.paths[0] = "lib.jsonl"
	f.bytes[0] = content
	f.present[0] = true
	f.stamp[0] = 1
}

lib_host :: proc(f: ^Lib_Fake, doc: string, read_only := false) -> (h: ^Host, ok: bool) {
	made, h_err := host_make(read_only)
	assert(h_err == nil)
	h = made
	h.reader = watch.Reader {
		data = f,
		read = lib_read,
		stat = lib_stat,
	}
	h.fake_clock = true
	if !host_open_document(h, doc, "test", f.paths[:f.n]) {
		host_free(h)
		return nil, false
	}
	host_resize(nil, h, HEADLESS_METRICS)
	return h, true
}

// ---- observable state ----------------------------------------------------------------------------

State :: struct {
	gen:           u64,
	canon:         string,
	undo_depth:    int,
	redo_depth:    int,
	selected:      string,
	camera:        dg.Diagram_Camera,
	clean:         bool,
	baseline:      u64,
	editable:      bool,
	session_epoch: u64,
	catalog_epoch: u64,
	cat:           ^catalog.Catalog,
	slot:          u8,
	prs_ptr:       ^presenter.Presenter,
	tool:          input.Tool_Kind,
	sess_catalog:  ^dg.Shape_Catalog,
	revision:      u64,
}

state_of :: proc(h: ^Host) -> State {
	canon, ok := canonical_text(h)
	text := ""
	if ok {
		text, _ = strings.clone(canon, context.temp_allocator)
		delete(canon, h.allocator)
	}
	info := edit.history_info(&h.sess, false)
	sel, _ := strings.join(h.ctrl.selected[:], ",", context.temp_allocator)
	return State {
		gen = gen_of(h),
		canon = text,
		undo_depth = info.undo_depth,
		redo_depth = info.redo_depth,
		selected = sel,
		camera = input.controller_camera(&h.ctrl),
		clean = h.lc.clean,
		baseline = h.lc.baseline,
		editable = h.lc.editable,
		session_epoch = h.binding.session_epoch,
		catalog_epoch = h.binding.catalog_epoch,
		cat = h.active_cat,
		slot = h.active_slot,
		prs_ptr = active_presenter(h),
		tool = h.ctrl.tool,
		sess_catalog = edit.snapshot(&h.sess).catalog,
		revision = active_presenter(h).revision,
	}
}

// Everything a reload must not touch.
document_state_equal :: proc(a, b: State) -> bool {
	return a.canon == b.canon && a.undo_depth == b.undo_depth && a.redo_depth == b.redo_depth && a.selected == b.selected && a.camera == b.camera && a.clean == b.clean && a.baseline == b.baseline && a.editable == b.editable && a.session_epoch == b.session_epoch
}

// A rejected reload changes nothing at all.
state_equal :: proc(a, b: State) -> bool {
	return document_state_equal(a, b) && a.gen == b.gen && a.catalog_epoch == b.catalog_epoch && a.cat == b.cat && a.slot == b.slot && a.prs_ptr == b.prs_ptr && a.tool == b.tool && a.sess_catalog == b.sess_catalog && a.revision == b.revision
}

tick :: proc(h: ^Host, ns: u64) -> Reload_Outcome {
	h.clock_value = ns
	return host_watch_tick(h, ns)
}

// ---- command line --------------------------------------------------------------------------------

@(test)
cli_accepts_repeatable_libraries_in_order :: proc(t: ^testing.T) {
	cli := parse_cli({"dw", "--library", "a.jsonl", "--read-only", "--library", "./-b", "doc.jsonl"})
	testing.expect(t, cli.ok, cli.msg)
	testing.expect_value(t, cli.nlibs, 2)
	testing.expect_value(t, cli.libs[0], "a.jsonl")
	testing.expect_value(t, cli.libs[1], "./-b")
	testing.expect_value(t, cli.path, "doc.jsonl")
	testing.expect(t, cli.read_only)

	cli = parse_cli({"dw", "--library", "a", "--", "--library"}) // after -- only the document is positional
	testing.expect(t, cli.ok, cli.msg)
	testing.expect_value(t, cli.nlibs, 1)
	testing.expect_value(t, cli.path, "--library")

	cli = parse_cli({"dw", "doc.jsonl"}) // no flags: the builtin-only default
	testing.expect(t, cli.ok)
	testing.expect_value(t, cli.nlibs, 0)

	cli = parse_cli({"dw", "--library", "a", "--smoke", "--library", "b"})
	testing.expect(t, cli.ok, cli.msg)
	testing.expect_value(t, cli.mode, Mode.Smoke)
	testing.expect_value(t, cli.nlibs, 2)
}

@(test)
cli_rejects_bad_library_operands_before_any_io :: proc(t: ^testing.T) {
	sync.rw_mutex_shared_lock(&stderr_gate)
	defer sync.rw_mutex_shared_unlock(&stderr_gate)
	long := make([]u8, watch.MAX_PATH_BYTES + 1, context.temp_allocator)
	for i in 0 ..< len(long) {
		long[i] = 'a'
	}
	many: [dynamic]string
	many.allocator = context.temp_allocator
	append(&many, "dw")
	for i in 0 ..< watch.MAX_PATHS + 1 {
		append(&many, "--library")
		name := []string{"a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o", "p", "q"}
		append(&many, name[i])
	}
	append(&many, "doc")
	forms := [][]string {
		{"dw", "--library"},
		{"dw", "--library", "", "doc"},
		{"dw", "--library", "-x", "doc"},
		{"dw", "--library", "--read-only", "doc"},
		{"dw", "--library", "a", "--library", "a", "doc"},
		{"dw", "--library", "a\x00b", "doc"},
		{"dw", "--library", "\xff", "doc"},
		{"dw", "--library", string(long), "doc"},
		{"dw", "--smoke", "doc"},
		{"dw", "--smoke", "--read-only", "--library", "a"},
		{"dw", "--smoke", "--smoke", "--library", "a"},
		{"dw", "--smoke", "--library", "a", "--"},
		{"dw", "--library", "a"}, // a document is required
		many[:],
	}
	for form in forms {
		cli := parse_cli(form)
		testing.expectf(t, !cli.ok && len(cli.msg) > 0, "%v must be refused", form)
		if !cli.ok {
			testing.expect_value(t, run_app(form), 2) // rejected before any I/O
		}
	}
}

// ---- startup ---------------------------------------------------------------------------------------

@(test)
default_open_has_no_watcher_and_no_timer_demand :: proc(t: ^testing.T) {
	h, ok := host_make_open(SMOKE_FIXTURE, false)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	testing.expect(t, h.libs == nil)
	testing.expect(t, !host_watch_live(h))
	testing.expect_value(t, len(shape_defs(h)), 11)
	h.lc.req = false
	h.lc.ack = h.lc.demand
	testing.expect(t, !timer_needed(h), "an idle builtin-only window needs no service timer")
	testing.expect_value(t, tick(h, 10 * INTERVAL), Reload_Outcome.Skipped)
	testing.expect(t, host_single_authority(h))
}

@(test)
libraries_load_before_the_session_and_keep_the_timer_alive :: proc(t: ^testing.T) {
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	testing.expect_value(t, len(shape_defs(h)), 12)
	testing.expect_value(t, gen_of(h), u64(1))
	testing.expect_value(t, h.lc.gen, u64(1))
	testing.expect(t, host_single_authority(h))
	testing.expect_value(t, h.libs.stats.reads, 1)
	testing.expect_value(t, h.libs.stats.reads_pass2, 1)
	testing.expect_value(t, h.libs.stats.accepts, 1)
	// Zero damage and zero slots, yet the retained timer is needed.
	h.lc.req = false
	h.lc.ack = h.lc.demand
	testing.expect(t, timer_needed(h))
	host_watch_stop(h)
	testing.expect(t, !timer_needed(h))
}

@(test)
failed_startup_publishes_nothing :: proc(t: ^testing.T) {
	// The document references a shape the libraries do not define.
	f: Lib_Fake
	fake_one(&f, lib_line("custom/other"))
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, !ok)
	// A malformed library fails with the first parse diagnostic.
	fake_one(&f, "not json\n")
	h, ok = lib_host(&f, LIB_DOC)
	testing.expect(t, !ok)
	// A file that vanishes before the second pass fails the same way.
	fake_one(&f, lib_line("custom/rect"))
	f.flip_at = 1 // Pass 1 is read call 1; the writer strikes before Pass 2 reads it again
	f.flip_to = lib_line("custom/rect2")
	h, ok = lib_host(&f, LIB_DOC)
	testing.expect(t, !ok)
	// A missing library path is a startup failure.
	fake_one(&f, "")
	f.present[0] = false
	h, ok = lib_host(&f, LIB_DOC)
	testing.expect(t, !ok)
	_ = h
}

// ---- reload ---------------------------------------------------------------------------------------

@(test)
compatible_reload_preserves_every_editing_fact_and_commits_once :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)

	// Real editing: two drags, one undo, a selection and a camera.
	drag_box(h, 90, 160)
	drag_box(h, 200, 260)
	_ = host_run_plan(h, command_plan(.Undo, true))
	input.controller_set_camera(&h.ctrl, dg.camera_make(30, 20, 15000))
	testing.expect(t, h.lc.gen > 1 && !h.lc.clean)
	// Make the window idle: every damage serial is acknowledged and no request is outstanding.
	h.lc.req = false
	h.lc.ack = h.lc.demand
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)

	before := state_of(h)
	lc_before := h.lc
	displays := h.display_requests
	reads := f.reads

	// Not yet due: 249999999 ns after the load.
	testing.expect_value(t, tick(h, INTERVAL - 1), Reload_Outcome.Skipped)
	testing.expect_value(t, f.reads, reads)

	// Same ID, different bytes (metadata only): a valid changed set.
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Rect Two"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	after := state_of(h)
	testing.expect(t, document_state_equal(before, after), "document, history, selection, camera, dirty state and baseline survive")
	testing.expect_value(t, after.gen, before.gen + 1)
	testing.expect_value(t, h.lc.gen, after.gen)
	testing.expect_value(t, after.session_epoch, before.session_epoch)
	testing.expect(t, after.catalog_epoch > before.catalog_epoch, "a fresh catalog identity")
	testing.expect(t, after.cat != before.cat)
	testing.expect(t, after.slot != before.slot && after.prs_ptr != before.prs_ptr, "the staged presenter became active")
	testing.expect(t, after.revision > before.revision)
	testing.expect_value(t, h.lc.dsc, lc_before.dsc + 1)
	testing.expect_value(t, h.lc.demand, lc_before.demand + 1)
	testing.expect_value(t, h.lc.ack, lc_before.ack)
	testing.expect(t, h.lc.req, "damage is covered by exactly one request")
	testing.expect_value(t, h.display_requests, displays + 1)
	testing.expect_value(t, h.reload.commits, 1)
	testing.expect(t, host_single_authority(h))
	ok_lc, why = lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
	testing.expect(t, !h.lc.violation)
	// The old presenter and catalog are gone; the session and binding agree on the new one.
	testing.expect(t, h.binding.catalog == h.active_cat && h.source.catalog == h.active_cat)
	testing.expect(t, edit.snapshot(&h.sess).catalog == catalog.view(h.active_cat))
	testing.expect_value(t, h.ctrl.binding.catalog_epoch, after.catalog_epoch)
	testing.expect(t, !watch.retire_pending(h.libs))

	// Undo and redo still work against the reloaded catalog.
	info := edit.undo(&h.sess)
	testing.expect(t, info.changed)
	info = edit.redo(&h.sess)
	testing.expect(t, info.changed)

	// The same bytes again, a touch, and a rewrite of identical bytes: nothing happens.
	parses := h.libs.stats.parses
	merges := h.libs.stats.merges
	f.stamp[0] += 3
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Unchanged)
	testing.expect_value(t, h.libs.stats.parses, parses)
	testing.expect_value(t, h.libs.stats.merges, merges)
	testing.expect_value(t, h.reload.commits, 1)
}

@(test)
an_idle_reload_wakes_once_and_a_pending_request_is_not_doubled :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)

	// A request is already outstanding from the open: the reload adds damage but no wake.
	displays := h.display_requests
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"A"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, h.display_requests, displays)
	testing.expect(t, h.lc.req)

	// Suspended at zero extent: damage is retained for the resume, no wake.
	h.lc.req = false
	h.lc.ack = h.lc.demand
	h.lc.susp = true
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"B"`)
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, h.display_requests, displays)
	testing.expect(t, !h.lc.req)
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
	h.lc.susp = false

	// Deferred for capacity: the timer wakes it, the reload does not.
	h.lc.req = false
	h.lc.deferred = true
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"C"`)
	testing.expect_value(t, tick(h, 3 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, h.display_requests, displays)
	h.lc.deferred = false

	// Idle: exactly one wake.
	h.lc.req = false
	h.lc.ack = h.lc.demand
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"D"`)
	testing.expect_value(t, tick(h, 4 * INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, h.display_requests, displays + 1)
	testing.expect_value(t, h.reload.wakes, 1)
}

@(test)
read_only_windows_reload_without_a_violation :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC, true)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	testing.expect(t, !h.lc.editable)
	before := state_of(h)
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"R"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	after := state_of(h)
	testing.expect(t, document_state_equal(before, after))
	testing.expect_value(t, after.gen, before.gen + 1)
	testing.expect(t, !h.lc.editable && !h.lc.violation)
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
	// An edit is still refused after the reload.
	drag_box(h, 90, 160)
	testing.expect_value(t, gen_of(h), after.gen)
}

@(test)
incompatible_reload_is_rejected_cached_and_retried_by_generation :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	drag_box(h, 90, 160)
	before := state_of(h)
	lc_before := h.lc

	// The connector uses port "e"; the new definition renames it.
	f.bytes[0] = lib_edit(base, `{"id":"e",`, `{"id":"ee",`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Rejected)
	testing.expect(t, state_equal(before, state_of(h)), "a rejected reload changes nothing")
	testing.expect(t, h.lc == lc_before)
	testing.expect(t, strings.has_prefix(watch.diag_string(&h.libs.diag), "compatibility: missing port"))
	testing.expect(t, h.libs.cmp_valid)

	// 100 more ticks with the same bytes and generation: no merge, validation or second pass.
	merges := h.libs.stats.merges
	pass2 := h.libs.stats.reads_pass2
	for i in 2 ..< 102 {
		testing.expect_value(t, tick(h, u64(i) * INTERVAL), Reload_Outcome.Cached)
	}
	testing.expect_value(t, h.libs.stats.merges, merges)
	testing.expect_value(t, h.libs.stats.reads_pass2, pass2)
	testing.expect(t, state_equal(before, state_of(h)))

	// A history step changes the generation: exactly one new validation, rejected again.
	_ = host_run_plan(h, command_plan(.Undo, true))
	mid := state_of(h)
	testing.expect_value(t, tick(h, 102 * INTERVAL), Reload_Outcome.Rejected)
	testing.expect_value(t, h.libs.stats.merges, merges + 1)
	testing.expect(t, state_equal(mid, state_of(h)))
	testing.expect_value(t, tick(h, 103 * INTERVAL), Reload_Outcome.Cached)

	// Restoring the active bytes clears the error with no parse and no damage.
	parses := h.libs.stats.parses
	displays := h.display_requests
	f.bytes[0] = base
	testing.expect_value(t, tick(h, 104 * INTERVAL), Reload_Outcome.Unchanged)
	testing.expect_value(t, watch.diag_string(&h.libs.diag), "")
	testing.expect_value(t, h.libs.stats.parses, parses)
	testing.expect_value(t, h.display_requests, displays)
}

@(test)
failures_on_every_edge_unwind_and_retry_on_the_next_tick :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	changed := lib_edit(base, `"name":"Rect"`, `"name":"Z"`)
	now := INTERVAL

	// A writer rewrites the file between the passes (read 1 is Pass 1, read 2 would be Pass 2).
	before := state_of(h)
	f.bytes[0] = changed
	f.reads = 0
	f.flip_at = 1
	f.flip_to = lib_edit(base, `"name":"Rect"`, `"name":"Y"`)
	testing.expect_value(t, tick(h, now), Reload_Outcome.Rejected)
	testing.expect(t, state_equal(before, state_of(h)))
	testing.expect(t, strings.has_prefix(watch.diag_string(&h.libs.diag), "verify: source 1"))
	f.flip_at = 0
	now += INTERVAL
	testing.expect_value(t, tick(h, now), Reload_Outcome.Committed) // the stable bytes publish
	testing.expect(t, strings.contains(string(h.libs.active[0].bytes), `"name":"Y"`))

	// Preflight failures: exhausted counters never mutate anything and retry once cleared.
	f.bytes[0] = changed
	before = state_of(h)
	h.ctrl.exhausted = true
	now += INTERVAL
	testing.expect_value(t, tick(h, now), Reload_Outcome.Rejected)
	testing.expect(t, state_equal(before, state_of(h)))
	testing.expect(t, h.ctrl.exhausted)
	h.ctrl.exhausted = false

	saved := h.ctrl.overlay_rev
	h.ctrl.overlay_rev = max(u64) - 1 // one bump left: bind alone fits
	now += INTERVAL
	testing.expect_value(t, tick(h, now), Reload_Outcome.Committed)
	h.ctrl.overlay_rev = saved

	f.bytes[0] = base
	before = state_of(h)
	saved_dsc := h.lc.dsc
	h.lc.dsc = max(u64)
	now += INTERVAL
	testing.expect_value(t, tick(h, now), Reload_Outcome.Rejected)
	h.lc.dsc = saved_dsc
	testing.expect(t, state_equal(before, state_of(h)))

	active := active_presenter(h)
	saved_rev := active.revision
	active.revision = max(u64) - 1
	before = state_of(h)
	now += INTERVAL
	testing.expect_value(t, tick(h, now), Reload_Outcome.Rejected)
	testing.expect(t, state_equal(before, state_of(h)))
	active.revision = saved_rev

	now += INTERVAL
	testing.expect_value(t, tick(h, now), Reload_Outcome.Committed) // every fault cleared: retried
	testing.expect(t, host_single_authority(h))
	ok_lc, why := lc_invariants(&h.lc)
	testing.expect(t, ok_lc, why)
}

@(test)
removed_insert_tool_resets_to_select_and_the_shape_index_follows_the_id :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, SMOKE_FIXTURE)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	idx := -1
	for def, i in shape_defs(h) {
		if def.id == "custom/rect" {idx = i}
	}
	testing.expect(t, idx >= 0)
	h.shape_idx = idx
	host_set_tool(h, .Insert)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Insert)
	testing.expect_value(t, h.ctrl.tool_shape, "custom/rect")

	// The new library defines a different ID: the unused shape disappears.
	f.bytes[0] = lib_line("custom/other")
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	testing.expect_value(t, h.ctrl.tool_shape, "")
	testing.expect(t, h.shape_idx >= 0 && h.shape_idx < len(shape_defs(h)))
	testing.expect_value(t, shape_defs(h)[h.shape_idx].id, BUILTIN_DEFAULT_SHAPE)
	testing.expect(t, host_single_authority(h))
}

@(test)
reload_invalidates_the_gesture_capture_and_the_stale_pointer_up :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 120, 90)
	testing.expect(t, h.capture)
	token := h.token
	gen := gen_of(h)
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"G"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect(t, !h.capture && !h.swallow && h.token == 0)
	testing.expect(t, h.ctrl.drag.kind == .None)
	// The old release cannot mutate the document or satisfy the new generation.
	h.token = token
	ptr(h, .Up, 160, 90)
	testing.expect_value(t, x_of(h, "a"), 40.0)
	testing.expect_value(t, gen_of(h), gen + 1)
}

// ---- idle service ----------------------------------------------------------------------------------

@(test)
the_clock_gates_every_poll_and_never_catches_up :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	reads := f.reads
	testing.expect_value(t, tick(h, 0), Reload_Outcome.Skipped)
	testing.expect_value(t, tick(h, INTERVAL - 1), Reload_Outcome.Skipped)
	testing.expect_value(t, f.reads, reads)
	testing.expect_value(t, h.reload.ticks, 0)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Unchanged)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Skipped) // the same sample again
	testing.expect_value(t, tick(h, 100), Reload_Outcome.Skipped) // the clock went backwards
	testing.expect_value(t, tick(h, 2 * INTERVAL - 1), Reload_Outcome.Skipped)
	testing.expect_value(t, tick(h, 1000 * INTERVAL), Reload_Outcome.Unchanged) // one poll for a long jump
	testing.expect_value(t, h.reload.ticks, 2)
	testing.expect_value(t, tick(h, 1000 * INTERVAL + 1), Reload_Outcome.Skipped)

	// A failed attempt records its time as well: the retry waits a full interval.
	f.present[0] = false
	testing.expect_value(t, tick(h, 1001 * INTERVAL), Reload_Outcome.Failed)
	testing.expect_value(t, tick(h, 1002 * INTERVAL - 1), Reload_Outcome.Skipped)
	f.present[0] = true
	testing.expect_value(t, tick(h, 1002 * INTERVAL), Reload_Outcome.Unchanged)
}

// Drives the service routine only at the deadlines it asks for, from `from` until `until`.
serve_until :: proc(h: ^Host, from, until: u64) -> (wakes: int, last: u64) {
	now := from
	for {
		next := now + service_delay_ns(h, now)
		if next > until {return wakes, now}
		now = next
		h.clock_value = now
		host_service(h)
		wakes += 1
	}
}

@(test)
idle_watching_backs_off_and_still_sees_every_change :: proc(t: ^testing.T) {
	second := u64(1_000_000_000)
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	h.lc.req = false
	h.lc.ack = h.lc.demand
	library := len(base)

	// Eight idle seconds: few wakes, few bytes, and a full comparison at least once a second.
	reads, bytes := f.reads, f.read_bytes
	at := u64(0)
	total := 0
	for k in 1 ..= 8 {
		polls := f.reads
		wakes, last := serve_until(h, at, u64(k) * second)
		at = last
		total += wakes
		testing.expectf(t, f.reads > polls, "no full check in second %d", k)
	}
	testing.expectf(t, total <= 10, "%d wakes in eight idle seconds", total)
	testing.expectf(t, f.read_bytes - bytes <= 10 * library, "%d bytes of a %d byte library", f.read_bytes - bytes, library)
	testing.expect_value(t, f.reads - reads, total) // every wake compares the whole set once

	// The minimum between two polls stays.
	testing.expect_value(t, tick(h, at + INTERVAL - 1), Reload_Outcome.Skipped)

	// An edit of the same length under the same stamp is seen at the next deadline.
	edited := lib_edit(base, `"name":"Rect"`, `"name":"Rec2"`)
	testing.expect_value(t, len(edited), len(base))
	f.bytes[0] = edited
	commits := h.reload.commits
	at += service_delay_ns(h, at)
	h.clock_value = at
	host_service(h)
	testing.expect_value(t, h.reload.commits, commits + 1)
	// A change returns the cadence to the minimum.
	testing.expect_value(t, service_delay_ns(h, at), INTERVAL)
	h.lc.req = false
	h.lc.ack = h.lc.demand

	// A replaced file, and a rejected one that is rolled back and retried.
	_, at = serve_until(h, at, at + 4 * second)
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"Replaced"`)
	f.stamp[0] += 1
	_, at = serve_until(h, at, at + second)
	testing.expect_value(t, h.reload.commits, commits + 2)
	h.lc.req = false
	h.lc.ack = h.lc.demand
	f.bytes[0] = "garbage"
	_, at = serve_until(h, at, at + second)
	testing.expect(t, h.reload.failed >= 1 && h.reload.commits == commits + 2)
	f.bytes[0] = base
	_, at = serve_until(h, at, at + second)
	testing.expect_value(t, h.reload.commits, commits + 3)

	// A set the open document cannot use is rolled back, stays cached, and the repair commits.
	h.lc.req = false
	h.lc.ack = h.lc.demand
	rejected := h.reload.rejected
	published := h.active_cat
	f.bytes[0] = lib_line("custom/other")
	_, at = serve_until(h, at, at + 2 * second)
	testing.expect_value(t, h.reload.rejected, rejected + 1)
	testing.expect(t, h.active_cat == published && h.reload.commits == commits + 3 && host_single_authority(h))
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"After"`)
	_, at = serve_until(h, at, at + second)
	testing.expect_value(t, h.reload.commits, commits + 4)

	// Busy: no file access, and the overdue poll is retried soon.
	h.lc.req = false
	h.lc.ack = h.lc.demand
	polls := f.reads
	h.busy = true
	h.clock_value = at + 2 * second
	testing.expect_value(t, host_watch_tick(h, h.clock_value), Reload_Outcome.Skipped)
	testing.expect_value(t, service_delay_ns(h, h.clock_value), u64(TICK_INTERVAL * 1e9))
	testing.expect_value(t, f.reads, polls)
	h.busy = false

	// Pending frame work keeps the fast cadence whatever the watcher waits for.
	_, at = serve_until(h, h.clock_value, h.clock_value + 4 * second)
	testing.expect(t, service_delay_ns(h, at) > u64(TICK_INTERVAL * 1e9))
	h.lc.deferred = true
	testing.expect_value(t, service_delay_ns(h, at), u64(TICK_INTERVAL * 1e9))
	h.lc.deferred = false

	// A manual reload does not wait and returns the cadence to the minimum.
	h.clock_value = at + 1
	testing.expect_value(t, host_reload_libraries(h), Reload_Outcome.Committed)
	testing.expect_value(t, service_delay_ns(h, h.clock_value), INTERVAL)

	// Close: nothing is read afterwards.
	host_watch_stop(h)
	polls = f.reads
	h.clock_value += 2 * second
	host_service(h)
	testing.expect_value(t, f.reads, polls)
	testing.expect(t, !timer_needed(h))
}

@(test)
busy_nested_stopping_and_failed_hosts_never_touch_files :: proc(t: ^testing.T) {
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	reads := f.reads
	h.busy = true
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Skipped)
	h.busy = false
	h.unwinding_draw = true
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Skipped)
	h.unwinding_draw = false
	h.failed = true
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Skipped)
	h.failed = false
	testing.expect_value(t, f.reads, reads)
	testing.expect(t, !h.busy)

	// A late service tick after the admission closed finds nothing to do, storage still alive.
	host_watch_stop(h)
	testing.expect_value(t, tick(h, 5 * INTERVAL), Reload_Outcome.Skipped)
	testing.expect_value(t, tick(h, 5 * INTERVAL), Reload_Outcome.Skipped)
	testing.expect_value(t, f.reads, reads)
	h.lc.phase = .Stopping
	h.stopping = false
	h.libs.enabled = true
	h.libs.stopped = false
	testing.expect_value(t, tick(h, 9 * INTERVAL), Reload_Outcome.Skipped) // not live
	h.lc.phase = .Live
}

@(test)
destroy_releases_the_watcher_after_the_session_and_is_leak_free :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	for i in 1 ..= 6 {
		// Alternate good, bad and incompatible sets.
		switch i % 3 {
		case 0:
			f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"N"`)
		case 1:
			f.bytes[0] = "garbage"
		case 2:
			f.bytes[0] = lib_edit(base, `{"id":"e",`, `{"id":"ee",`)
		}
		_ = tick(h, u64(i) * INTERVAL)
	}
	host_free(h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---- lifecycle rules ----------------------------------------------------------------------------------

@(test)
lifecycle_admits_exactly_the_next_generation :: proc(t: ^testing.T) {
	open :: proc() -> Lifecycle {
		lc: Lifecycle
		_ = lc_open(&lc, 7, true)
		return lc
	}
	lc := open()
	lc.req = false
	lc.ack = lc.demand
	ok, want := lc_catalog_reloaded(&lc, 2)
	testing.expect(t, ok && want)
	testing.expect_value(t, lc.gen, u64(2))
	testing.expect_value(t, lc.dsc, u64(2))
	testing.expect_value(t, lc.demand, u64(2))
	testing.expect(t, lc.req)
	good, why := lc_invariants(&lc)
	testing.expect(t, good, why)

	// Every refusal leaves the whole lifecycle byte for byte unchanged.
	refusals: [8]Lifecycle
	gens: [8]u64
	n := 0
	{
		c := open()
		refusals[n], gens[n] = c, 1 // not an advance
		n += 1
		c = open()
		refusals[n], gens[n] = c, 3 // a jump
		n += 1
		c = open()
		c.gen = 5
		refusals[n], gens[n] = c, 5 // stale
		n += 1
		c = open()
		c.failed = true
		refusals[n], gens[n] = c, 2
		n += 1
		c = open()
		c.phase = .Stopping
		refusals[n], gens[n] = c, 2
		n += 1
		c = open()
		c.gen = max(u64)
		refusals[n], gens[n] = c, 0
		n += 1
		c = open()
		c.dsc = max(u64)
		refusals[n], gens[n] = c, 2
		n += 1
		c = open()
		c.demand = max(u64)
		refusals[n], gens[n] = c, 2
		n += 1
	}
	for i in 0 ..< n {
		c := refusals[i]
		before := c
		accepted, wanted := lc_catalog_reloaded(&c, gens[i])
		testing.expectf(t, !accepted && !wanted, "case %d is refused", i)
		testing.expectf(t, c == before, "case %d leaves the lifecycle unchanged", i)
	}

	// Suspended and deferred keep their request state; an outstanding request is not re-wanted.
	c1 := open()
	c1.susp = true
	c1.req = false
	ok, want = lc_catalog_reloaded(&c1, 2)
	testing.expect(t, ok && !want && !c1.req)
	c2 := open()
	c2.deferred = true
	c2.req = false
	ok, want = lc_catalog_reloaded(&c2, 2)
	testing.expect(t, ok && !want && !c2.req)
	c3 := open() // open leaves the first request outstanding
	ok, want = lc_catalog_reloaded(&c3, 2)
	testing.expect(t, ok && !want && c3.req)
}

// ---- library smoke protocol ---------------------------------------------------------------------------

smoke_lib_host :: proc(t: ^testing.T, f: ^Lib_Fake) -> ^Host {
	h, h_err := host_make(false)
	assert(h_err == nil)
	h.mode = .Smoke
	h.reader = watch.Reader {
		data = f,
		read = lib_read,
		stat = lib_stat,
	}
	h.fake_clock = true
	if !testing.expect(t, host_open_document(h, SMOKE_FIXTURE, "smoke", f.paths[:f.n])) {
		host_free(h)
		return nil
	}
	host_resize(nil, h, HEADLESS_METRICS)
	// The state the machine is in when it has printed the ready marker.
	h.smoke = Smoke {
		phase              = .Waiting_Reload,
		libs               = true,
		base_gen           = h.sess.generation,
		base_session_epoch = h.binding.session_epoch,
		base_catalog_epoch = h.binding.catalog_epoch,
		verified           = 4,
	}
	return h
}

@(test)
smoke_accepts_only_the_frame_of_the_reloaded_catalog :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h := smoke_lib_host(t, &f)
	if h == nil {return}
	defer host_free(h)

	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"S"`) // a same-ID change qualifies
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	s := &h.smoke
	testing.expect_value(t, s.phase, Smoke_Phase.Reloading)
	testing.expect(t, s.armed)
	testing.expect_value(t, s.target_gen, s.base_gen + 1)
	testing.expect(t, s.target_epoch > s.base_catalog_epoch)

	good := Frame_Meta {
		gen           = s.target_gen,
		catalog_epoch = s.target_epoch,
		x             = 40, // the box does not move in SMOKE_FIXTURE: the redo state of the run is set by want_x
		has_box       = true,
		can_undo      = false,
		can_redo      = false,
		items         = 1,
		drawn         = true,
	}
	s.want_x, s.want_undo, s.want_redo = good.x, good.can_undo, good.can_redo
	// An older completion (previous generation) is ignored.
	older := good
	older.gen -= 1
	smoke_on_complete(h, older)
	testing.expect(t, s.armed && s.phase == .Reloading)
	// A frame of the right generation but the old catalog identity fails the run.
	stale := good
	stale.catalog_epoch = s.base_catalog_epoch
	smoke_on_complete(h, stale)
	testing.expect_value(t, s.phase, Smoke_Phase.Failed)
}

@(test)
smoke_rejects_empty_frames_early_reloads_and_accepts_the_matching_frame :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)

	// An empty (undrawn) frame of the right stamp does not count.
	h := smoke_lib_host(t, &f)
	if h == nil {return}
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"S1"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	s := &h.smoke
	s.want_x, s.want_undo, s.want_redo = 40, false, false
	smoke_on_complete(h, Frame_Meta{gen = s.target_gen, catalog_epoch = s.target_epoch, x = 40, has_box = true, items = 1, drawn = false})
	testing.expect_value(t, s.phase, Smoke_Phase.Failed)
	host_free(h)

	// A matching, nonempty frame verifies the fifth step.
	fake_one(&f, base)
	h = smoke_lib_host(t, &f)
	if h == nil {return}
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"S2"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	s = &h.smoke
	s.want_x, s.want_undo, s.want_redo = 40, false, false
	smoke_on_complete(h, Frame_Meta{gen = s.target_gen, catalog_epoch = s.target_epoch, x = 40, has_box = true, items = 1, drawn = true})
	testing.expect_value(t, s.verified, 5)
	testing.expect(t, !s.armed)
	host_free(h)

	// A reload before the ready marker fails the run.
	fake_one(&f, base)
	h = smoke_lib_host(t, &f)
	if h == nil {return}
	h.smoke.phase = .Redoing
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"S3"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, h.smoke.phase, Smoke_Phase.Failed)
	host_free(h)
}

@(test)
a_failed_second_initial_file_fails_startup_even_when_the_first_is_valid :: proc(t: ^testing.T) {
	f: Lib_Fake
	f.n = 2
	f.paths = {"a.jsonl", "b.jsonl"}
	f.bytes = {lib_line("custom/rect"), "not json\n"}
	f.present = {true, true}
	f.stamp = {1, 1}
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, !ok) // the whole initial snapshot is refused: no partial first catalog
	f.bytes[1] = lib_line("custom/second")
	f.present[1] = false // a vanished second file
	h, ok = lib_host(&f, LIB_DOC)
	testing.expect(t, !ok)
	f.present[1] = true
	h, ok = lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if ok {host_free(h)}
}

@(test)
a_save_failure_stays_visible_across_a_library_reload :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	set_save_failure(h, "disk full")
	testing.expect_value(t, string(h.save_fail[:h.save_fail_len]), "disk full")
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"R"`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Committed)
	testing.expect_value(t, string(h.status[:h.status_len]), "libraries reloaded")
	testing.expect_value(t, string(h.save_fail[:h.save_fail_len]), "disk full") // not overwritten
	// Only a verified save clears it; a later status never does.
	set_status(h, "other")
	testing.expect_value(t, string(h.save_fail[:h.save_fail_len]), "disk full")
	set_save_failure(h, "")
	testing.expect_value(t, h.save_fail_len, 0)
}

@(test)
overlay_headroom_needs_two_when_the_insert_tool_is_removed :: proc(t: ^testing.T) {
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h, ok := lib_host(&f, SMOKE_FIXTURE)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	idx := -1
	for def, i in shape_defs(h) {
		if def.id == "custom/rect" {idx = i}
	}
	testing.expect(t, idx >= 0)
	h.shape_idx = idx
	host_set_tool(h, .Insert)
	f.bytes[0] = lib_line("custom/other") // removes the Insert tool's shape
	now := INTERVAL

	h.ctrl.overlay_rev = max(u64) // no headroom at all
	testing.expect_value(t, tick(h, now), Reload_Outcome.Rejected)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Insert)
	h.ctrl.overlay_rev = max(u64) - 1 // enough for bind alone, not for bind plus the tool reset
	now += INTERVAL
	testing.expect_value(t, tick(h, now), Reload_Outcome.Rejected)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Insert)
	testing.expect_value(t, h.ctrl.tool_shape, "custom/rect")
	h.ctrl.overlay_rev = max(u64) - 2
	now += INTERVAL
	testing.expect_value(t, tick(h, now), Reload_Outcome.Committed)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	testing.expect(t, host_single_authority(h))
}

@(test)
library_reads_are_not_document_io :: proc(t: ^testing.T) {
	f: Lib_Fake
	fake_one(&f, lib_line("custom/rect"))
	h := smoke_lib_host(t, &f)
	if h == nil {return}
	defer host_free(h)
	testing.expect_value(t, h.io_calls, 0) // the smoke verdict checks document operations only
	testing.expect(t, h.libs.stats.reads >= 1) // library reads are counted by the watcher
}
