#+test
package emaki_diagram_watch

// Watcher decisions against a scripted reader: the Rust LibraryWatcher sequence, content
// identity, several sources, duplicate IDs, read faults, the second pass, retry rules and
// allocation fault sweeps. Every test ends with leak checks through a tracking allocator.

import catalog "../diagram_catalog"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

// ---- scripted reader -------------------------------------------------------------------------

Fake_File :: struct {
	present: bool,
	bytes:   string,
	stamp:   i64, // modification time stand-in
	fail:    Read_Status, // when not Ok the read fails with this status
}

Fake :: struct {
	paths:         [MAX_PATHS]string,
	files:         [MAX_PATHS]Fake_File,
	n:             int,
	reads:         int,
	// After the Nth read call, replace the bytes of file `flip_idx` with `flip_bytes`.
	flip_at:       int,
	flip_idx:      int,
	flip_bytes:    string,
	flip_stamp_up: bool,
	stats:         int,
}

fake_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: Ident, st: Read_Status) {
	f := (^Fake)(data)
	f.reads += 1
	idx := -1
	for i in 0 ..< f.n {
		if f.paths[i] == path {idx = i}
	}
	defer if f.flip_at != 0 && f.reads == f.flip_at {
		f.files[f.flip_idx].bytes = f.flip_bytes
		if f.flip_stamp_up {f.files[f.flip_idx].stamp += 1}
	}
	if idx < 0 {return nil, {}, .Missing}
	file := &f.files[idx]
	if file.fail != .Ok {return nil, {}, file.fail}
	if !file.present {return nil, {}, .Missing}
	if u64(len(file.bytes)) > limit {return nil, {}, .Too_Large}
	ident := Ident {
		dev     = 1,
		ino     = u64(idx + 1),
		size    = i64(len(file.bytes)),
		mtime_s = file.stamp,
	}
	if len(file.bytes) == 0 {return nil, ident, .Ok}
	out, err := make([]byte, len(file.bytes), a)
	if err != nil {return nil, {}, .Allocation}
	copy(out, file.bytes)
	return out, ident, .Ok
}

fake_stat :: proc(data: rawptr, path: string) -> (id: Ident, st: Read_Status) {
	f := (^Fake)(data)
	f.stats += 1
	for i in 0 ..< f.n {
		if f.paths[i] == path {
			file := &f.files[i]
			if file.fail != .Ok {return {}, file.fail}
			if !file.present {return {}, .Missing}
			return Ident{dev = 1, ino = u64(i + 1), size = i64(len(file.bytes)), mtime_s = file.stamp}, .Ok
		}
	}
	return {}, .Missing
}

// ---- environment -----------------------------------------------------------------------------

Env :: struct {
	track: mem.Tracking_Allocator,
	alloc: mem.Allocator,
	base:  catalog.Load_Result,
	fake:  Fake,
	w:     Watcher,
	up:    bool,
}

env_make :: proc(env: ^Env, paths: []string, fail_at := 0) -> Init_Status {
	mem.tracking_allocator_init(&env.track, context.allocator)
	env.alloc = mem.tracking_allocator(&env.track)
	if !catalog.load_builtin(&env.base, env.alloc) {return .Allocation}
	for p, i in paths {
		if i >= MAX_PATHS {break}
		env.fake.paths[i] = p
		env.fake.files[i] = Fake_File {
			present = true,
			bytes   = "",
			stamp   = 1,
		}
	}
	env.fake.n = min(len(paths), MAX_PATHS)
	reader := Reader {
		data = &env.fake,
		read = fake_read,
		stat = fake_stat,
	}
	st := watcher_init(&env.w, env.alloc, reader, paths, &env.base.catalog, QUOTA_BYTES, fail_at)
	env.up = st == .Ok
	return st
}

// Destroys everything and checks that no byte or quota charge is left.
env_end :: proc(env: ^Env, t: ^testing.T) {
	watcher_destroy(&env.w)
	watcher_destroy(&env.w) // repeated destroy is a no-op
	testing.expect_value(t, env.w.q.live, 0)
	testing.expect_value(t, env.w.q.used, u64(0))
	testing.expect_value(t, env.w.q.underflow, 0)
	catalog.load_result_destroy(&env.base)
	testing.expect_value(t, len(env.track.allocation_map), 0)
	testing.expect_value(t, len(env.track.bad_free_array), 0)
	mem.tracking_allocator_destroy(&env.track)
}

// The second line of the real builtin asset, renamed.
shape_line :: proc(id: string) -> string {
	asset := catalog.BUILTIN_FLOWCHART_JSONL
	first := strings.index_byte(asset, '\n')
	rest := asset[first + 1:]
	second := strings.index_byte(rest, '\n')
	line := rest[:second + 1]
	out, _ := strings.replace(line, "flowchart/rect", id, 1, context.temp_allocator)
	return out
}

// Observe, verify and accept one complete poll. Returns the observation result.
commit :: proc(env: ^Env, gen: u64) -> Poll {
	w := &env.w
	res := observe(w, gen)
	if res == .Proposal {
		if verify(w) && accept(w) {
			retire(w)
		} else {
			reject(w, .Transient, .None, 0, 0, "", gen)
		}
	}
	return res
}

rep :: proc(s: string, n: int) -> string {
	out, _ := strings.repeat(s, n, context.temp_allocator)
	return out
}

cat2 :: proc(a, b: string) -> string {
	out, _ := strings.concatenate({a, b}, context.temp_allocator)
	return out
}

has_id :: proc(c: ^catalog.Catalog, id: string) -> bool {
	return catalog.get(c, id) != nil
}

// ---- A: the Rust watcher sequence --------------------------------------------------------------

@(test)
rust_sequence_initial_update_invalid_restore :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"lib.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	original := shape_line("custom/rect")
	env.fake.files[0].bytes = original

	testing.expect_value(t, active_catalog(w) == nil, true) // nothing before the first accept
	testing.expect_value(t, observe(w, 0), Poll.Proposal)
	testing.expect_value(t, catalog.catalog_len(proposal_catalog(w)), 12)
	testing.expect_value(t, catalog.catalog_len(&env.base.catalog), 11)
	testing.expect(t, verify(w))
	testing.expect(t, accept(w))
	retire(w)
	testing.expect_value(t, catalog.catalog_len(active_catalog(w)), 12)
	testing.expect(t, has_id(active_catalog(w), "custom/rect"))
	testing.expect_value(t, w.stats.parses, 1)

	// No change: one pass, no parse, no merge, no proposal.
	reads := w.stats.reads
	testing.expect_value(t, observe(w, 1), Poll.Unchanged)
	testing.expect_value(t, w.stats.reads - reads, 1)
	testing.expect_value(t, w.stats.parses, 1)
	testing.expect_value(t, w.stats.merges, 1)

	// Update: the prior custom ID is gone.
	env.fake.files[0].bytes = shape_line("custom/updated")
	testing.expect_value(t, commit(&env, 1), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(w), "custom/updated"))
	testing.expect(t, !has_id(active_catalog(w), "custom/rect"))
	testing.expect_value(t, catalog.catalog_len(active_catalog(w)), 12)

	// Invalid: the updated catalog stays active and the diagnostic is stable.
	env.fake.files[0].bytes = "invalid"
	testing.expect_value(t, commit(&env, 1), Poll.Failed)
	testing.expect(t, has_id(active_catalog(w), "custom/updated"))
	testing.expect(t, strings.has_prefix(diag_string(&w.diag), "parse: source 1 (lib.jsonl) line 1:"))
	seq := w.diag.seq
	testing.expect_value(t, commit(&env, 1), Poll.Failed)
	testing.expect_value(t, w.diag.seq, seq) // an equal report is suppressed
	testing.expect_value(t, w.diag.repeats, u64(1))

	// Restoration commits once.
	env.fake.files[0].bytes = original
	testing.expect_value(t, commit(&env, 1), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(w), "custom/rect"))
	testing.expect_value(t, diag_string(&w.diag), "")
	testing.expect_value(t, w.stats.accepts, 3)
	testing.expect_value(t, commit(&env, 1), Poll.Unchanged)
	testing.expect_value(t, w.stats.accepts, 3)
}

// ---- B: content identity --------------------------------------------------------------------

@(test)
identity_is_bytes_not_time_or_size :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"lib.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].bytes = shape_line("custom/rect")
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
	parses := w.stats.parses

	// Touch: only the time stamp moves.
	env.fake.files[0].stamp += 5
	testing.expect_value(t, commit(&env, 0), Poll.Unchanged)
	testing.expect_value(t, w.stats.parses, parses)
	testing.expect_value(t, w.stats.accepts, 1)

	// Equal length, different bytes, same time stamp: a real change.
	env.fake.files[0].bytes = shape_line("custom/rest")
	testing.expect_value(t, len(env.fake.files[0].bytes), len(shape_line("custom/rect")))
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(w), "custom/rest"))
	testing.expect_value(t, w.stats.accepts, 2)

	// Deletion keeps the previous catalog; restoring the same bytes publishes nothing new.
	env.fake.files[0].present = false
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	testing.expect(t, strings.has_prefix(diag_string(&w.diag), "read: source 1 (lib.jsonl): file not found"))
	testing.expect(t, has_id(active_catalog(w), "custom/rest"))
	env.fake.files[0].present = true
	testing.expect_value(t, commit(&env, 0), Poll.Unchanged) // recovery to the active bytes
	testing.expect_value(t, diag_string(&w.diag), "")
	testing.expect_value(t, w.stats.accepts, 2)

	// An empty file is zero definitions, which differs from a missing file.
	env.fake.files[0].bytes = ""
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
	testing.expect_value(t, catalog.catalog_len(active_catalog(w)), 11)
	env.fake.files[0].present = false
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	testing.expect_value(t, catalog.catalog_len(active_catalog(w)), 11)
	env.fake.files[0].present = true
	testing.expect_value(t, commit(&env, 0), Poll.Unchanged)
}

// ---- C: several sources ------------------------------------------------------------------------

@(test)
sources_publish_together_and_failures_are_stable :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl", "b.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	b_good := shape_line("custom/b")
	env.fake.files[0].bytes = shape_line("custom/a1")
	env.fake.files[1].bytes = b_good
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
	testing.expect_value(t, catalog.catalog_len(active_catalog(w)), 13)

	// B becomes malformed while A changes: no mixed catalog, the first diagnostic names B.
	env.fake.files[1].bytes = "{not json"
	env.fake.files[0].bytes = shape_line("custom/a2")
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	testing.expect(t, has_id(active_catalog(w), "custom/a1"))
	testing.expect(t, !has_id(active_catalog(w), "custom/a2"))
	testing.expect(t, strings.has_prefix(diag_string(&w.diag), "parse: source 2 (b.jsonl)"))

	// 100 repeated ticks: no new parse or merge, one stable report.
	parses, merges, seq := w.stats.parses, w.stats.merges, w.diag.seq
	for _ in 0 ..< 100 {
		testing.expect_value(t, commit(&env, 0), Poll.Failed)
	}
	testing.expect_value(t, w.stats.parses, parses)
	testing.expect_value(t, w.stats.merges, merges)
	testing.expect_value(t, w.diag.seq, seq)

	// A changes again while B stays bad, then B is repaired to its original bytes: the latest A
	// and the repaired B publish together, without reparsing B's original bytes' sibling.
	env.fake.files[0].bytes = shape_line("custom/a3")
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	env.fake.files[1].bytes = b_good
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(w), "custom/a3"))
	testing.expect(t, has_id(active_catalog(w), "custom/b"))
	testing.expect_value(t, catalog.catalog_len(active_catalog(w)), 13)

	// A fails to read while B changes: nothing publishes, then both do.
	env.fake.files[0].fail = .Read
	env.fake.files[1].bytes = shape_line("custom/b2")
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	testing.expect(t, has_id(active_catalog(w), "custom/b"))
	env.fake.files[0].fail = .Ok
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(w), "custom/b2"))
	testing.expect(t, has_id(active_catalog(w), "custom/a3"))

	// Repairing a sibling to the active bytes clears the error without any parse.
	env.fake.files[1].bytes = "oops"
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	env.fake.files[1].bytes = shape_line("custom/b2")
	parses = w.stats.parses
	testing.expect_value(t, commit(&env, 0), Poll.Unchanged)
	testing.expect_value(t, w.stats.parses, parses)
	testing.expect_value(t, diag_string(&w.diag), "")
}

@(test)
duplicates_across_sources_and_builtin_are_rejected_and_cached :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl", "b.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].bytes = shape_line("custom/x")
	env.fake.files[1].bytes = shape_line("custom/y")
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)

	env.fake.files[1].bytes = shape_line("custom/x")
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	testing.expect_value(t, diag_string(&w.diag), `merge: duplicate shape id "custom/x" in source 1 and source 2`)
	testing.expect(t, has_id(active_catalog(w), "custom/y"))
	merges := w.stats.merges
	for _ in 0 ..< 100 {
		testing.expect_value(t, commit(&env, 0), Poll.Failed)
	}
	testing.expect_value(t, w.stats.merges, merges) // the duplicate vector is memoized
	testing.expect_value(t, w.stats.dup_hits, 100)

	// Reversing the source order is a different vector with the same conflict class.
	env.fake.files[0].bytes = shape_line("custom/x")
	env.fake.files[1].bytes = shape_line("custom/y")
	testing.expect_value(t, commit(&env, 0), Poll.Unchanged)

	// A source repeating a builtin ID is also refused (no silent override).
	env.fake.files[1].bytes = shape_line("flowchart/rect")
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	testing.expect_value(t, diag_string(&w.diag), `merge: duplicate shape id "flowchart/rect" in builtin and source 2`)
}

// ---- D: faults and the second pass -------------------------------------------------------------

@(test)
read_failures_never_publish_and_recover_without_a_new_write :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl", "b.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].bytes = shape_line("custom/a")
	env.fake.files[1].bytes = shape_line("custom/b")
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)

	statuses := []Read_Status{.Not_Regular, .Symlink, .Too_Large, .Open, .Stat, .Read, .Short, .Grew, .Changed, .Close, .Budget, .Allocation}
	env.fake.files[1].bytes = shape_line("custom/b-new")
	for st in statuses {
		env.fake.files[1].fail = st
		testing.expect_value(t, commit(&env, 0), Poll.Failed)
		testing.expect(t, strings.contains(diag_string(&w.diag), read_status_text(st)))
		testing.expect(t, has_id(active_catalog(w), "custom/b")) // the previous set stays
		testing.expect(t, !has_id(active_catalog(w), "custom/b-new"))
	}
	// The same bytes succeed as soon as the fault is gone: nothing was cached about the failure.
	env.fake.files[1].fail = .Ok
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(w), "custom/b-new"))
}

@(test)
a_writer_changing_a_file_between_the_passes_is_rejected_and_retried :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl", "b.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].bytes = shape_line("custom/a")
	env.fake.files[1].bytes = shape_line("custom/b")
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)

	// Pass 1 reads a (read 1) and b (read 2). A writer then rewrites a before Pass 2 reads it.
	env.fake.files[0].bytes = shape_line("custom/a-one")
	env.fake.reads = 0
	env.fake.flip_at = 2
	env.fake.flip_idx = 0
	env.fake.flip_bytes = shape_line("custom/a-two")
	env.fake.flip_stamp_up = true
	testing.expect_value(t, observe(w, 0), Poll.Proposal)
	testing.expect(t, !verify(w))
	testing.expect(t, strings.has_prefix(diag_string(&w.diag), "verify: source 1 (a.jsonl): file changed between reads"))
	reject(w, .Transient, .None, 0, 0, "", 0)
	testing.expect(t, has_id(active_catalog(w), "custom/a")) // nothing partial published
	testing.expect_value(t, w.stats.accepts, 1)

	// The next attempt sees the stable new bytes and succeeds (retry from path one).
	env.fake.flip_at = 0
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(w), "custom/a-two"))
	testing.expect_value(t, w.stats.accepts, 2)

	// A path-level identity change after both reads (the stat sweep) is rejected too.
	env.fake.files[1].bytes = shape_line("custom/b-two")
	testing.expect_value(t, observe(w, 0), Poll.Proposal)
	env.fake.files[1].stamp += 1 // same bytes, different identity: a rename or rewrite race
	testing.expect(t, !verify(w))
	reject(w, .Transient, .None, 0, 0, "", 0)
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)
}

@(test)
semantic_conflicts_are_cached_by_bytes_and_generation_but_transient_ones_retry :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].bytes = shape_line("custom/a")
	testing.expect_value(t, commit(&env, 5), Poll.Proposal)
	env.fake.files[0].bytes = shape_line("custom/a2")

	// A semantic conflict at generation 5 is remembered.
	testing.expect_value(t, observe(w, 5), Poll.Proposal)
	reject(w, .Semantic, .Compatibility, 0, 0, "element e1 needs a missing port", 5)
	merges := w.stats.merges
	for _ in 0 ..< 100 {
		testing.expect_value(t, observe(w, 5), Poll.Cached)
	}
	testing.expect_value(t, w.stats.merges, merges) // no merge, validation or second pass
	testing.expect_value(t, w.stats.compat_hits, 100)
	testing.expect_value(t, diag_string(&w.diag), "compatibility: element e1 needs a missing port")

	// A new session generation (edit, undo or redo) invalidates the key: one fresh attempt.
	testing.expect_value(t, observe(w, 6), Poll.Proposal)
	// A transient failure is never cached, even at identical bytes.
	reject(w, .Transient, .Staging, 0, 0, "presenter staging failed", 6)
	testing.expect_value(t, observe(w, 6), Poll.Proposal)
	reject(w, .Transient, .Bind, 0, 0, "bind failed", 6)
	testing.expect_value(t, observe(w, 6), Poll.Proposal)
	testing.expect(t, verify(w))
	testing.expect(t, accept(w))
	retire(w)
	testing.expect(t, has_id(active_catalog(w), "custom/a2"))

	// Repairing a sibling changes the vector and drops the key.
	testing.expect_value(t, w.cmp_valid, false)
}

@(test)
only_one_proposal_can_be_outstanding_and_stop_closes_admission :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].bytes = shape_line("custom/a")
	testing.expect_value(t, observe(w, 0), Poll.Proposal)
	testing.expect_value(t, observe(w, 0), Poll.Busy)
	reject(w, .Transient, .Bind, 0, 0, "bind failed", 0)
	testing.expect(t, !accept(w)) // nothing outstanding
	testing.expect(t, !verify(w))
	testing.expect_value(t, observe(w, 0), Poll.Proposal)
	watcher_stop(w)
	testing.expect_value(t, observe(w, 0), Poll.Busy)
	testing.expect(t, !due(w, max(u64)))
}

@(test)
polling_is_rate_limited_and_monotonic :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	testing.expect(t, due(w, 0)) // before the first attempt
	note_attempt(w, 1_000)
	testing.expect(t, !due(w, 1_000))
	testing.expect(t, !due(w, 1_000 + POLL_INTERVAL_NS - 1))
	testing.expect(t, due(w, 1_000 + POLL_INTERVAL_NS))
	testing.expect(t, !due(w, 999)) // the clock went backwards
	note_attempt(w, 1_000 + 10 * POLL_INTERVAL_NS) // a long jump: no catch-up burst
	testing.expect(t, !due(w, 1_000 + 10 * POLL_INTERVAL_NS + 1))
	testing.expect(t, due(w, 1_000 + 11 * POLL_INTERVAL_NS))
}

// ---- bounds ------------------------------------------------------------------------------------

@(test)
admission_limits_on_paths_and_aggregate_bytes :: proc(t: ^testing.T) {
	testing.expect_value(t, validate_path(""), Path_Error.Empty)
	testing.expect_value(t, validate_path("a\x00b"), Path_Error.Nul)
	testing.expect_value(t, validate_path("\xff"), Path_Error.Invalid_UTF8)
	long := rep("a", MAX_PATH_BYTES)
	testing.expect_value(t, validate_path(long), Path_Error.None)
	testing.expect_value(t, validate_path(cat2(long, "a")), Path_Error.Too_Long)

	// Seventeen paths are refused, sixteen accepted.
	names: [MAX_PATHS + 1]string
	for i in 0 ..< len(names) {
		names[i] = fmt.tprintf("p%d.jsonl", i)
	}
	env: Env
	testing.expect_value(t, env_make(&env, names[:MAX_PATHS + 1]), Init_Status.Bad_Count)
	env_end(&env, t)
	env2: Env
	testing.expect_value(t, env_make(&env2, names[:MAX_PATHS]), Init_Status.Ok)
	env_end(&env2, t)
	env3: Env
	testing.expect_value(t, env_make(&env3, {"a", "a"}), Init_Status.Duplicate_Path)
	env_end(&env3, t)
}

@(test)
file_and_aggregate_limits_are_exact :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl", "b.jsonl", "c.jsonl", "d.jsonl", "e.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	// Whitespace-only files are valid and empty: the byte limits alone decide.
	big := rep(" ", int(MAX_FILE_BYTES))
	for i in 0 ..< 4 {
		env.fake.files[i].bytes = big
	}
	env.fake.files[4].bytes = ""
	// 4 x 1 MiB is exactly the aggregate budget.
	testing.expect_value(t, observe(w, 0), Poll.Proposal)
	reject(w, .Transient, .Bind, 0, 0, "test", 0)
	// One more byte in the last file exceeds the aggregate.
	env.fake.files[4].bytes = " "
	testing.expect_value(t, observe(w, 0), Poll.Failed)
	testing.expect(t, strings.contains(diag_string(&w.diag), "file too large"))
	testing.expect(t, strings.has_prefix(diag_string(&w.diag), "read: source 5"))
	// One byte over the per-file limit.
	env.fake.files[4].bytes = ""
	env.fake.files[0].bytes = cat2(big, " ")
	testing.expect_value(t, observe(w, 0), Poll.Failed)
	testing.expect(t, strings.has_prefix(diag_string(&w.diag), "read: source 1"))
	testing.expect(t, w.q.peak <= QUOTA_BYTES)
}

@(test)
diagnostics_escape_paths_and_cut_on_utf8_boundaries :: proc(t: ^testing.T) {
	// A path with a newline and a multibyte tail near the cut.
	weird := "bad\nname\\\x1b.jsonl"
	env: Env
	testing.expect_value(t, env_make(&env, {weird}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].present = false
	testing.expect_value(t, observe(w, 0), Poll.Failed)
	testing.expect_value(t, diag_string(&w.diag), `read: source 1 (bad\x0aname\x5c\x1b.jsonl): file not found`)

	tx: Text
	text_put(&tx, rep("a", MAX_DIAG_BYTES - 1))
	text_put(&tx, "é€𝄞") // the two byte letter would be cut in the middle
	out := text_finish(&tx)
	testing.expect_value(t, len(out), MAX_DIAG_BYTES - 1)

	long_utf8 := rep("€", 400) // 1200 bytes
	tx2: Text
	text_put(&tx2, long_utf8)
	out2 := text_finish(&tx2)
	testing.expect(t, len(out2) <= MAX_DIAG_BYTES)
	testing.expect_value(t, len(out2) % 3, 0)
}

// ---- H: allocation fault sweep and lifetime -----------------------------------------------------

@(test)
allocation_failure_at_every_point_leaves_no_leak_and_no_partial_set :: proc(t: ^testing.T) {
	completed := false
	for k in 1 ..= 3000 {
		env: Env
		st := env_make(&env, {"a.jsonl", "b.jsonl"}, k)
		if st == .Ok {
			env.fake.files[0].bytes = shape_line("custom/a")
			env.fake.files[1].bytes = shape_line("custom/b")
			w := &env.w
			res := observe(w, 0)
			if res == .Proposal {
				if verify(w) {
					testing.expect(t, accept(w))
					retire(w)
					testing.expect_value(t, catalog.catalog_len(active_catalog(w)), 13)
					// A later poll with a failing allocation keeps the published set.
					env.fake.files[0].bytes = shape_line("custom/a2")
					res2 := observe(w, 0)
					if res2 == .Proposal {
						reject(w, .Transient, .Bind, 0, 0, "x", 0)
					}
					testing.expect(t, has_id(active_catalog(w), "custom/a"))
					testing.expect(t, !has_id(active_catalog(w), "custom/a2"))
				} else {
					reject(w, .Transient, .None, 0, 0, "", 0)
				}
			} else {
				testing.expect(t, active_catalog(w) == nil) // never a partial first set
			}
			completed = env.w.q.attempts < k
		}
		env_end(&env, t)
		if completed {break}
	}
	testing.expect(t, completed, "the sweep reached a run without an injected failure")
}

@(test)
repeated_good_and_bad_cycles_release_every_owner :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl", "b.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	for i in 0 ..< 40 {
		env.fake.files[0].bytes = shape_line(fmt.tprintf("custom/a%d", i))
		env.fake.files[1].bytes = i % 3 == 2 ? "garbage" : shape_line(fmt.tprintf("custom/b%d", i))
		commit(&env, u64(i))
	}
	// Only the active vector, its merged owner and the latest observation remain.
	testing.expect(t, w.stats.records_made - w.stats.records_freed <= 2 * MAX_PATHS)
	testing.expect(t, w.q.used < 8 * 1024 * 1024)
}

// ---- conflict-cache lifetime (design I3) --------------------------------------------------------

@(test)
duplicate_key_is_released_when_the_vector_changes_or_returns_to_active :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl", "b.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].bytes = shape_line("custom/x")
	env.fake.files[1].bytes = shape_line("custom/y")
	testing.expect_value(t, commit(&env, 0), Poll.Proposal)

	// A duplicate pins its record vector in the key.
	env.fake.files[1].bytes = shape_line("custom/x")
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	testing.expect(t, w.dup_valid && w.dup_key[1] != nil)

	// A different vector (sibling repaired) drops the key and its reference at once.
	env.fake.files[1].bytes = shape_line("custom/z")
	testing.expect_value(t, observe(w, 0), Poll.Proposal)
	testing.expect_value(t, w.dup_valid, false)
	testing.expect(t, w.dup_key[0] == nil && w.dup_key[1] == nil)
	testing.expect(t, verify(w) && accept(w))
	retire(w)
	testing.expect(t, has_id(active_catalog(w), "custom/z"))

	// A new duplicate, then the vector returns to the active one: Unchanged drops the key.
	env.fake.files[1].bytes = shape_line("custom/x")
	testing.expect_value(t, commit(&env, 0), Poll.Failed)
	testing.expect(t, w.dup_valid)
	env.fake.files[1].bytes = shape_line("custom/z")
	testing.expect_value(t, commit(&env, 0), Poll.Unchanged)
	testing.expect_value(t, w.dup_valid, false)
	testing.expect(t, w.dup_key[0] == nil && w.dup_key[1] == nil)
}

@(test)
compatibility_key_is_released_on_generation_change_vector_change_and_unchanged :: proc(t: ^testing.T) {
	env: Env
	testing.expect_value(t, env_make(&env, {"a.jsonl", "b.jsonl"}), Init_Status.Ok)
	defer env_end(&env, t)
	w := &env.w
	env.fake.files[0].bytes = shape_line("custom/x")
	env.fake.files[1].bytes = shape_line("custom/y")
	testing.expect_value(t, commit(&env, 3), Poll.Proposal)

	// Candidate (x, z) conflicts semantically with the session at generation 3.
	env.fake.files[1].bytes = shape_line("custom/z")
	testing.expect_value(t, observe(w, 3), Poll.Proposal)
	reject(w, .Semantic, .Compatibility, 0, 0, "needs a missing port", 3)
	testing.expect(t, w.cmp_valid && w.cmp_key[1] != nil)
	testing.expect_value(t, observe(w, 3), Poll.Cached)
	testing.expect(t, w.cmp_valid)

	// An edit, undo or redo changes the generation: the key and its records are released.
	testing.expect_value(t, observe(w, 4), Poll.Proposal)
	testing.expect_value(t, w.cmp_valid, false)
	testing.expect(t, w.cmp_key[0] == nil && w.cmp_key[1] == nil)
	reject(w, .Semantic, .Compatibility, 0, 0, "needs a missing port", 4)
	testing.expect(t, w.cmp_valid)

	// A changed vector releases it too.
	env.fake.files[1].bytes = shape_line("custom/w")
	testing.expect_value(t, observe(w, 4), Poll.Proposal)
	testing.expect_value(t, w.cmp_valid, false)
	testing.expect(t, w.cmp_key[1] == nil)
	reject(w, .Semantic, .Compatibility, 0, 0, "needs a missing port", 4)
	testing.expect(t, w.cmp_valid)

	// Returning to the active vector (Unchanged) releases it.
	env.fake.files[1].bytes = shape_line("custom/y")
	testing.expect_value(t, observe(w, 4), Poll.Unchanged)
	testing.expect_value(t, w.cmp_valid, false)
	testing.expect(t, w.cmp_key[0] == nil && w.cmp_key[1] == nil)
}
