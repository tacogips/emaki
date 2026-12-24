#+build darwin
#+test
package emaki_diagram_window

// Integration tests across the production packages and the file layer, with no window and
// no GPU: run_app's failure statuses, edit -> save -> reopen with a second writer, the
// presenter following the one stable session, the smoke verdict machine against an
// independent oracle, and title feedback.
//
// None of these tests may reach window.run: every run_app call below fails before the
// window would open.

import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import edit "../diagram_edit"
import input "../diagram_input"
import presenter "../diagram_presenter"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import window "../../vendor/gekko/window"

// ---- run_app ---------------------------------------------------------------------------------

@(test)
invalid_command_lines_exit_2_before_any_work :: proc(t: ^testing.T) {
	sync.rw_mutex_shared_lock(&stderr_gate)
	defer sync.rw_mutex_shared_unlock(&stderr_gate)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	// Every one of these is invalid. A valid form would open a window.
	forms := [][]string {
		{"dw"},
		{"dw", "--bogus", "p"},
		{"dw", "-"},
		{"dw", "--smoke", "p"},
		{"dw", "--smoke", "--read-only"},
		{"dw", "--smoke", "--smoke"},
		{"dw", "--smoke", "--"},
		{"dw", "--read-only"},
		{"dw", "--read-only", "--read-only", "p"},
		{"dw", "a", "b"},
		{"dw", ""},
		{"dw", "--", "a", "b"},
		{"dw", "--", ""},
	}
	for form in forms {
		cli := parse_cli(form)
		testing.expectf(t, !cli.ok && len(cli.msg) > 0, "%v must be refused", form)
		if cli.ok {
			continue // never run a form that parses
		}
		testing.expect_value(t, run_app(form), 2)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
unopenable_documents_exit_1_without_a_window_or_leaks :: proc(t: ^testing.T) {
	sync.rw_mutex_shared_lock(&stderr_gate)
	defer sync.rw_mutex_shared_unlock(&stderr_gate)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	fx := fixture_make("runapp")
	defer fixture_destroy(fx)
	good := fixture_path(fx, "good.jsonl")
	testing.expect(t, write_file(good, JSONL_WITH_EXTRA))
	malformed := fixture_path(fx, "malformed.jsonl")
	testing.expect(t, write_file(malformed, `{"k":"doc","v":1,"id":"d","title":"t","libraries":["flowchart"]}` + "\n" + `{"k":"el",` + "\n"))
	bad_utf8 := fixture_path(fx, "utf8.jsonl")
	testing.expect(t, write_file(bad_utf8, "\xff\xfe\n"))
	link := fixture_path(fx, "link.jsonl")
	testing.expect_value(t, sys_symlink("good.jsonl", cpath(link)), 0) // relative to the link's directory
	missing := fixture_path(fx, "absent.jsonl")
	entries := entry_count(fx)
	// A final "--" turns a flag-looking name into a path; the file does not exist.
	cases := [][]string {
		{"dw", missing},
		{"dw", "--read-only", missing},
		{"dw", "--", "--no-such-file-for-the-test"},
		{"dw", fx.dir},
		{"dw", malformed},
		{"dw", "--read-only", malformed},
		{"dw", bad_utf8},
		{"dw", link},
	}
	for args in cases {
		cli := parse_cli(args)
		if !testing.expectf(t, cli.ok && cli.mode == .Edit, "%v parses as an edit run", args) {
			continue
		}
		testing.expectf(t, run_app(args) == 1, "%v", args)
		testing.expectf(t, len(track.allocation_map) == 0, "%v: %d live allocations after the failed run", args, len(track.allocation_map))
	}
	// Nothing was written, replaced or left behind.
	got, ok := read_file(good)
	testing.expect(t, ok)
	testing.expect_value(t, got, JSONL_WITH_EXTRA)
	testing.expect_value(t, entry_count(fx), entries)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---- edit -> save -> reopen, with a second writer -------------------------------------------------

@(test)
saved_documents_reopen_identically_and_a_second_writer_conflicts :: proc(t: ^testing.T) {
	fx := fixture_make("pipeline")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	first := host_over_file(t, path)
	if first == nil {return}
	defer host_free(first)
	drag_box(first, 90, 210)
	testing.expect(t, press(first, window.KEY_S, {.Command}))
	testing.expect_value(t, first.lc.baseline, u64(2))
	// A fresh process view of the same file: same document, fresh identities, no history.
	second := host_over_file(t, path)
	if second == nil {return}
	defer host_free(second)
	testing.expect_value(t, x_of(second, "box"), 160.0)
	testing.expect(t, second.lc.clean && second.lc.baseline == 1)
	testing.expect_value(t, second.canon, first.canon)
	testing.expect_value(t, second.disk, first.disk)
	testing.expect(t, strings.contains(second.disk, "検索"), "unknown supported fields survive")
	testing.expect(t, second.binding.session_epoch != first.binding.session_epoch)
	testing.expect(t, second.binding.catalog_epoch != first.binding.catalog_epoch)
	hi := edit.history_info(&second.sess, false)
	testing.expect(t, !hi.can_undo && !hi.can_redo, "history is per session, not per file")
	expect_lc(t, first, "first")
	expect_lc(t, second, "second")
	// The second writer saves a different document over the first writer's baseline.
	drag_box(second, 210, 90)
	testing.expect_value(t, x_of(second, "box"), 40.0)
	testing.expect(t, press(second, window.KEY_S, {.Command}))
	testing.expect_value(t, second.lc.baseline, u64(2))
	winner, _ := read_file(path)
	winner_copy, _ := strings.clone(winner, context.temp_allocator)
	// The first writer edits again and saves: the observed conflict keeps its edits and baseline.
	drag_box(first, 210, 300)
	testing.expect_value(t, x_of(first, "box"), 250.0)
	testing.expect(t, press(first, window.KEY_S, {.Command}))
	now, _ := read_file(path)
	testing.expect_value(t, now, winner_copy)
	testing.expect_value(t, first.lc.baseline, u64(2))
	testing.expect(t, !first.lc.clean && !first.lc.save_off)
	testing.expect_value(t, x_of(first, "box"), 250.0)
	testing.expect_value(t, entry_count(fx), 1)
	// Undoing the first writer's edit restores its saved content; the conflict persists until reopen.
	testing.expect(t, press(first, window.KEY_Z, {.Command}))
	testing.expect(t, press(first, window.KEY_S, {.Command}))
	now, _ = read_file(path)
	testing.expect_value(t, now, winner_copy)
	// A third open sees the winner.
	third := host_over_file(t, path)
	if third == nil {return}
	defer host_free(third)
	testing.expect_value(t, x_of(third, "box"), 40.0)
	testing.expect_value(t, third.canon, second.canon)
	testing.expect_value(t, entry_count(fx), 1)
}

// ---- presenter and session coherence ----------------------------------------------------------------

Assembled :: struct {
	frame_ok: bool,
	st:       presenter.Status,
	key_ok:   bool, // the frame key equals the live (epoch, generation, catalog epoch)
	gen:      u64, // generation of the presenter snapshot
	revision: u64,
	reused:   bool,
}

// One synchronized sample as compose_prepare takes it, without the GPU view.
assemble_probe :: proc(h: ^Host) -> (out: Assembled) {
	m := h.metrics
	fr: input.Frame
	if input.frame_build(&h.ctrl, &fr, h.allocator) != .Ok {
		return
	}
	defer input.frame_destroy(&fr)
	out.frame_ok = true
	snap := edit.snapshot(&h.sess)
	out.key_ok = fr.key == input.Key{session_epoch = h.binding.session_epoch, generation = snap.generation, catalog_epoch = h.binding.catalog_epoch}
	params := presenter.Frame_Params {
		camera           = fr.camera,
		size             = {m.width, m.height},
		clip             = gm.Rect{0, 0, m.width, m.height},
		target           = paths.Target{logical = {m.width, m.height}, pixels = {m.pixel_w, m.pixel_h}},
		overlay          = &fr.overlay,
		overlay_revision = fr.revision,
	}
	bundle: presenter.Bundle
	out.st = presenter.presenter_assemble(active_presenter(h), h.source, params, &bundle)
	out.gen = bundle.snapshot.generation
	out.revision = bundle.revision
	out.reused = bundle.reused
	return
}

@(test)
presenter_follows_the_single_session_through_edits :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	a0 := assemble_probe(h)
	testing.expectf(t, a0.frame_ok && a0.st == .Ok && a0.key_ok, "%v", a0)
	testing.expect_value(t, a0.gen, gen_of(h))
	testing.expect(t, !a0.reused, "the first assembly builds the metadata")
	a1 := assemble_probe(h)
	testing.expect(t, a1.st == .Ok && a1.reused && a1.revision == a0.revision, "an unchanged session is reused")
	// A camera change keeps the key: the metadata is reused while the descriptor moves.
	host_scroll(nil, h, window.Scroll{x = 100, y = 100, dx = -20, dy = -30, precise = true})
	a2 := assemble_probe(h)
	testing.expect(t, a2.st == .Ok && a2.key_ok && a2.gen == a0.gen && a2.reused, "a pan does not touch the document key")
	// An edit moves the key and the revision.
	drag_box(h, 90, 210)
	a3 := assemble_probe(h)
	testing.expectf(t, a3.st == .Ok && a3.key_ok && !a3.reused, "%v", a3)
	testing.expect(t, a3.gen > a0.gen && a3.gen == gen_of(h) && a3.revision != a0.revision)
	// Undo and redo are edits to the presenter as well.
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	a4 := assemble_probe(h)
	testing.expect(t, a4.st == .Ok && a4.key_ok && !a4.reused && a4.gen > a3.gen)
	testing.expect(t, press(h, window.KEY_Z, {.Command, .Shift}))
	a5 := assemble_probe(h)
	testing.expect(t, a5.st == .Ok && a5.key_ok && !a5.reused && a5.gen > a4.gen)
	testing.expect(t, host_single_authority(h))
	expect_lc(t, h, "presenter")
	// Neither the frame key nor the presenter ever saw a second copy: the epochs never changed.
	testing.expect_value(t, h.lc.epoch, h.binding.session_epoch)
}

@(test)
refused_edits_never_move_the_presenter_key :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE, true)
	if h == nil {return}
	defer host_free(h)
	a0 := assemble_probe(h)
	drag_box(h, 90, 210)
	_ = press(h, window.KEY_DELETE)
	_ = press(h, window.KEY_Z, {.Command})
	_ = press(h, window.KEY_H)
	a1 := assemble_probe(h)
	testing.expect(t, a1.st == .Ok && a1.key_ok && a1.reused)
	testing.expect_value(t, a1.gen, a0.gen)
	testing.expect_value(t, a1.revision, a0.revision)
	testing.expect_value(t, h.lc.gen, a0.gen)
}

// ---- smoke verdict machine ------------------------------------------------------------------------------

smoke_meta :: proc(h: ^Host, seq: u32) -> Frame_Meta {
	hi := edit.history_info(&h.sess, false)
	return Frame_Meta{seq = seq, gen = gen_of(h), x = x_of(h, "box"), has_box = true, can_undo = hi.can_undo, can_redo = hi.can_redo, items = count_of(h), drawn = true}
}

smoke_host :: proc(t: ^testing.T) -> ^Host {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {
		return nil
	}
	smoke_begin(h)
	return h
}

@(test)
smoke_sequence_matches_the_documented_positions_and_history :: proc(t: ^testing.T) {
	sync.rw_mutex_shared_lock(&stderr_gate)
	defer sync.rw_mutex_shared_unlock(&stderr_gate)
	h := smoke_host(t)
	if h == nil {return}
	defer host_free(h)
	// Initial frame: x = 40, nothing to undo.
	m0 := smoke_meta(h, 1)
	testing.expect(t, m0.x == 40 && !m0.can_undo && !m0.can_redo)
	smoke_on_complete(h, m0)
	testing.expect_value(t, h.smoke.verified, 1)
	testing.expect(t, !h.smoke.armed)
	// The pointer move through (90,90) to (210,90): the same hooks the native events reach.
	drag_box(h, 90, 210)
	h.smoke.phase = .Moving
	testing.expect(t, smoke_expect(h, 160, true, false, "move"))
	m1 := smoke_meta(h, 2)
	testing.expect(t, m1.x == 160 && m1.can_undo && !m1.can_redo)
	smoke_on_complete(h, m1)
	testing.expect_value(t, h.smoke.verified, 2)
	// Undo and redo are injected by smoke_advance itself (outside any draw).
	smoke_advance(h)
	testing.expect_value(t, h.smoke.phase, Smoke_Phase.Undoing)
	m2 := smoke_meta(h, 3)
	testing.expect(t, m2.x == 40 && !m2.can_undo && m2.can_redo)
	smoke_on_complete(h, m2)
	testing.expect_value(t, h.smoke.verified, 3)
	smoke_advance(h)
	testing.expect_value(t, h.smoke.phase, Smoke_Phase.Redoing)
	m3 := smoke_meta(h, 4)
	testing.expect(t, m3.x == 160 && m3.can_undo && !m3.can_redo)
	smoke_on_complete(h, m3)
	testing.expect_value(t, h.smoke.verified, 4)
	// Only after the final completion is the close requested.
	requests := h.close_requests
	smoke_advance(h)
	testing.expect_value(t, h.smoke.phase, Smoke_Phase.Done)
	testing.expect_value(t, h.close_requests, requests + 1)
	testing.expect(t, smoke_finished(h) && !h.failed)
	testing.expect_value(t, h.io_calls, 0)
	// With the native pointer events counted, the verdict passes; without them it does not.
	h.smoke.pointer_events = 3
	testing.expect(t, smoke_verdict(h, window.Result{reason = .Requested}))
	h.smoke.pointer_events = 2
	testing.expect(t, !smoke_verdict(h, window.Result{reason = .Requested}))
	h.smoke.pointer_events = 3
	testing.expect(t, !smoke_verdict(h, window.Result{reason = .Native_Closed}), "an early or foreign close is not a pass")
	h.io_calls = 1
	testing.expect(t, !smoke_verdict(h, window.Result{reason = .Requested}), "any file operation fails the smoke")
}

@(test)
smoke_rejects_wrong_evidence :: proc(t: ^testing.T) {
	sync.rw_mutex_shared_lock(&stderr_gate)
	defer sync.rw_mutex_shared_unlock(&stderr_gate)
	wrong := [?]struct {
		name:   string,
		mutate: proc(m: ^Frame_Meta),
	} {
		{"wrong x", proc(m: ^Frame_Meta) {m.x = 41}},
		{"phantom undo", proc(m: ^Frame_Meta) {m.can_undo = true}},
		{"phantom redo", proc(m: ^Frame_Meta) {m.can_redo = true}},
		{"nothing drawn", proc(m: ^Frame_Meta) {m.drawn = false}},
		{"empty scene", proc(m: ^Frame_Meta) {m.items = 0}},
		{"box missing", proc(m: ^Frame_Meta) {m.has_box = false}},
		{"later generation", proc(m: ^Frame_Meta) {m.gen += 1}},
	}
	for w in wrong {
		h := smoke_host(t)
		if h == nil {return}
		m := smoke_meta(h, 1)
		w.mutate(&m)
		smoke_on_complete(h, m)
		testing.expectf(t, h.smoke.phase == .Failed && h.failed && h.smoke.verified == 0, "%s: phase %v verified %d", w.name, h.smoke.phase, h.smoke.verified)
		testing.expectf(t, h.lc.failed && h.close_requests > 0, "%s: a failed smoke closes the window", w.name)
		testing.expect(t, !smoke_verdict(h, window.Result{reason = .Requested}))
		host_free(h)
	}
	// A frame older than the awaited generation (an overlay frame of a gesture) is ignored.
	h := smoke_host(t)
	if h == nil {return}
	defer host_free(h)
	h.smoke.target_gen = 5
	old := smoke_meta(h, 1)
	old.gen = 4
	smoke_on_complete(h, old)
	testing.expect(t, h.smoke.armed && h.smoke.phase == .Initial && h.smoke.verified == 0 && !h.failed)
}

@(test)
smoke_draw_budget_and_progress_are_bounded :: proc(t: ^testing.T) {
	sync.rw_mutex_shared_lock(&stderr_gate)
	defer sync.rw_mutex_shared_unlock(&stderr_gate)
	h := smoke_host(t)
	if h == nil {return}
	defer host_free(h)
	for _ in 0 ..< SMOKE_MAX_DRAWS {
		smoke_note_draw(h)
	}
	testing.expect(t, h.smoke.phase == .Initial && !h.failed, "exactly the budget is allowed")
	smoke_note_draw(h)
	testing.expect(t, h.smoke.phase == .Failed && h.failed, "one more draw attempt fails the run")
	// A stalled run (an action never verified) cannot finish: the verdict names it.
	h2 := smoke_host(t)
	if h2 == nil {return}
	defer host_free(h2)
	h2.smoke.start_ns -= SMOKE_WATCHDOG_NS + 1 // the watchdog armed before the first display has expired
	smoke_tick(h2)
	testing.expect(t, h2.smoke.phase == .Failed && h2.failed)
	h3 := smoke_host(t)
	if h3 == nil {return}
	defer host_free(h3)
	testing.expect(t, !smoke_verdict(h3, window.Result{reason = .Requested}), "nothing verified is not a pass")
}

// ---- title feedback -----------------------------------------------------------------------------------------

title_of :: proc(h: ^Host) -> string {
	sb := strings.builder_make(context.temp_allocator)
	build_title(h, &sb)
	return strings.to_string(sb)
}

@(test)
title_reports_tool_shape_modified_read_only_and_status :: proc(t: ^testing.T) {
	fx := fixture_make("title")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "name.jsonl")
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	h := host_over_file(t, path)
	if h == nil {return}
	defer host_free(h)
	title := title_of(h)
	testing.expect(t, strings.contains(title, "name.jsonl"), title)
	testing.expect(t, !strings.contains(title, "•") && !strings.contains(title, "read-only"), title)
	testing.expect(t, strings.contains(title, "select"), title)
	drag_box(h, 90, 210)
	testing.expect(t, strings.contains(title_of(h), "•"), "modified is shown")
	testing.expect(t, press(h, window.KEY_2))
	title = title_of(h)
	testing.expect(t, strings.contains(title, "insert") && strings.contains(title, h.ctrl.tool_shape), title)
	testing.expect(t, press(h, window.KEY_4))
	testing.expect(t, strings.contains(title_of(h), "connect-orthogonal"))
	testing.expect(t, press(h, window.KEY_1))
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	title = title_of(h)
	testing.expect(t, !strings.contains(title, "•") && strings.contains(title, "saved"), title)
	// Read-only: the flag and the refusal are visible, and the document stays unmodified.
	ro := host_over_file(t, path, true)
	if ro == nil {return}
	defer host_free(ro)
	testing.expect(t, strings.contains(title_of(ro), "[read-only]"))
	testing.expect(t, press(ro, window.KEY_2))
	title = title_of(ro)
	testing.expect(t, strings.contains(title, "read-only") && strings.contains(title, "select"), title)
	testing.expect(t, !strings.contains(title, "•"))
	// A save refused by a conflict is reported rather than silent.
	drag_box(h, 210, 90)
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	title = title_of(h)
	testing.expect(t, strings.contains(title, "•"), "the edit is still unsaved")
	testing.expect(t, h.status_len > 0 && strings.contains(title, string(h.status[:h.status_len])), title)
}
