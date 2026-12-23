// watcher.odin: transactional polling of an ordered set of shape library files.
//
// The publication unit is the whole ordered set of configured sources. A poll is
//
//   observe  Pass 1: read every path, reuse records by exact bytes, parse only new bytes,
//            merge builtin + all sources into one private candidate (or fail with the first
//            diagnostic in phase order),
//   (the host validates and stages the candidate against the live editor),
//   verify   Pass 2: read every path again and require identical bytes and identities,
//   accept   transfer the candidate to the active slot and retire the previous set
//   reject   discard the candidate; a semantic conflict is cached by (bytes, generation).
//
// The watcher never touches a window, a session or a descriptor between polls. Reads go through
// the injected Reader. All watcher-owned storage is charged to one Quota. Only the main thread
// calls into a Watcher and only one proposal can be outstanding.
package emaki_diagram_watch

import catalog "../diagram_catalog"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

Phase :: enum u8 {
	None,
	Read,
	Parse,
	Merge,
	Compatibility,
	Preflight,
	Staging,
	Verify,
	Bind,
}

phase_text :: proc "contextless" (p: Phase) -> string {
	switch p {
	case .None:
		return "none"
	case .Read:
		return "read"
	case .Parse:
		return "parse"
	case .Merge:
		return "merge"
	case .Compatibility:
		return "compatibility"
	case .Preflight:
		return "preflight"
	case .Staging:
		return "staging"
	case .Verify:
		return "verify"
	case .Bind:
		return "bind"
	}
	return "unknown"
}

// ---- diagnostics --------------------------------------------------------------------------

Diag :: struct {
	text:    [MAX_DIAG_BYTES]u8,
	len:     int,
	phase:   Phase,
	seq:     u64, // advances whenever the stored text changes
	repeats: u64, // equal reports suppressed
}

diag_string :: proc(d: ^Diag) -> string {
	return string(d.text[:d.len])
}

@(private = "file")
diag_set :: proc(d: ^Diag, phase: Phase, text: string) {
	if d.len == len(text) && d.phase == phase && string(d.text[:d.len]) == text {
		d.repeats += 1
		return
	}
	n := min(len(text), len(d.text))
	copy(d.text[:n], text[:n])
	d.len = n
	d.phase = phase
	d.seq += 1
}

@(private = "file")
diag_clear :: proc(d: ^Diag) {
	if d.len == 0 {return}
	d.len = 0
	d.phase = .None
	d.seq += 1
}

// A bounded text builder. The text is cut at MAX_DIAG_BYTES and then on a UTF-8 boundary.
Text :: struct {
	buf: [MAX_DIAG_BYTES]u8,
	n:   int,
}

text_put :: proc(t: ^Text, s: string) {
	for i in 0 ..< len(s) {
		if t.n >= len(t.buf) {return}
		t.buf[t.n] = s[i]
		t.n += 1
	}
}

// Control bytes, DEL and backslash become \xNN so a path can never forge a line.
text_put_escaped :: proc(t: ^Text, s: string) {
	hex := "0123456789abcdef"
	for i in 0 ..< len(s) {
		b := s[i]
		if b < 0x20 || b == 0x7f || b == '\\' {
			text_put(t, "\\x")
			text_put(t, hex[b >> 4:(b >> 4) + 1])
			text_put(t, hex[b & 15:(b & 15) + 1])
		} else {
			text_put(t, s[i:i + 1])
		}
	}
}

text_put_int :: proc(t: ^Text, v: int) {
	digits: [24]u8
	n := 0
	x := v
	if x < 0 {
		text_put(t, "-")
		x = -x
	}
	if x == 0 {
		text_put(t, "0")
		return
	}
	for x > 0 && n < len(digits) {
		digits[n] = u8('0' + x % 10)
		x /= 10
		n += 1
	}
	for n > 0 {
		n -= 1
		text_put(t, string(digits[n:n + 1]))
	}
}

text_finish :: proc(t: ^Text) -> string {
	for t.n > 0 && !utf8.valid_string(string(t.buf[:t.n])) {
		t.n -= 1
	}
	return string(t.buf[:t.n])
}

// ---- records ------------------------------------------------------------------------------

// One observed version of one source. Immutable after its parse. Shared by reference counting.
Record :: struct {
	refs:     int,
	bytes:    []byte, // exact file bytes, owned (nil for an empty file)
	ident:    Ident,
	parsed:   bool, // a deterministic parse outcome is recorded
	ok:       bool,
	malformed: bool, // the recorded failure is a content error, not a limit
	result:   catalog.Load_Result, // valid only when ok
	err_line: int,
	err_text: [MAX_DIAG_BYTES]u8,
	err_len:  int,
}

Stats :: struct {
	polls:         int,
	unchanged:     int,
	reads:         int, // Pass 1 read calls
	reads_pass2:   int,
	read_errors:   int,
	parses:        int,
	merges:        int,
	proposals:     int,
	accepts:       int,
	rejects:       int,
	dup_hits:      int,
	compat_hits:   int,
	records_made:  int,
	records_freed: int,
}

// A stored diagnostic for a cached conflict, re-reported without work.
Cached_Report :: struct {
	text:  [MAX_DIAG_BYTES]u8,
	len:   int,
	phase: Phase,
}

Watcher :: struct {
	q:          Quota,
	qa:         mem.Allocator,
	reader:     Reader,
	n:          int,
	paths:      [MAX_PATHS]string, // owned
	builtin:    ^catalog.Catalog, // borrowed from the host
	// published set
	has_active: bool,
	active:     [MAX_PATHS]^Record,
	merged:     ^catalog.Load_Result, // active merged catalog
	retired:    ^catalog.Load_Result, // displaced after accept, until retire
	// latest observation, kept separate from active even after a failure
	obs:        [MAX_PATHS]^Record,
	// candidate of the poll in progress
	cand:       [MAX_PATHS]^Record,
	p1:         [MAX_PATHS]Ident,
	proposal:   ^catalog.Load_Result,
	proposing:  bool,
	// conflict caches (keys hold references)
	dup_key:    [MAX_PATHS]^Record,
	dup_valid:  bool,
	dup_msg:    Cached_Report,
	cmp_key:    [MAX_PATHS]^Record,
	cmp_valid:  bool,
	cmp_gen:    u64,
	cmp_msg:    Cached_Report,
	// time
	last_ns:    u64,
	have_last:  bool,
	enabled:    bool,
	stopped:    bool,
	diag:       Diag,
	stats:      Stats,
	// Typed cause of the latest observation's first failure, recorded where it happens.
	cause:        Cause,
	cause_source: int, // one based source ordinal, zero without a repairable cause
}

Path_Error :: enum u8 {
	None,
	Empty,
	Too_Long,
	Nul,
	Invalid_UTF8,
}

validate_path :: proc(p: string) -> Path_Error {
	if len(p) == 0 {return .Empty}
	if len(p) > MAX_PATH_BYTES {return .Too_Long}
	for i in 0 ..< len(p) {
		if p[i] == 0 {return .Nul}
	}
	if !utf8.valid_string(p) {return .Invalid_UTF8}
	return .None
}

Init_Status :: enum u8 {
	Ok,
	Bad_Count,
	Bad_Path,
	Duplicate_Path,
	Allocation,
}

// `w` must stay at one address until watcher_destroy. `builtin` and `reader.data` are borrowed
// and must outlive the watcher. `paths` are copied. `fail_at` arms fault injection (tests).
watcher_init :: proc(
	w: ^Watcher,
	backing: mem.Allocator,
	reader: Reader,
	paths: []string,
	builtin: ^catalog.Catalog,
	limit := QUOTA_BYTES,
	fail_at := 0,
) -> Init_Status {
	w^ = Watcher{}
	if len(paths) < 1 || len(paths) > MAX_PATHS || builtin == nil || reader.read == nil {return .Bad_Count}
	for i in 0 ..< len(paths) {
		if validate_path(paths[i]) != .None {return .Bad_Path}
		for j in 0 ..< i {
			if paths[j] == paths[i] {return .Duplicate_Path}
		}
	}
	quota_init(&w.q, backing, limit)
	w.q.fail_at = fail_at
	w.qa = quota_allocator(&w.q)
	w.reader = reader
	w.builtin = builtin
	for i in 0 ..< len(paths) {
		copied, err := strings.clone(paths[i], w.qa)
		if err != nil {
			watcher_destroy(w)
			return .Allocation
		}
		w.paths[i] = copied
		w.n = i + 1
	}
	w.enabled = true
	return .Ok
}

// ---- references ---------------------------------------------------------------------------

@(private = "file")
record_new :: proc(w: ^Watcher, bytes: []byte, id: Ident) -> ^Record {
	rec, err := new(Record, w.qa)
	if err != nil {return nil}
	rec.bytes = bytes
	rec.ident = id
	w.stats.records_made += 1
	return rec
}

@(private = "file")
record_release :: proc(w: ^Watcher, rec: ^Record) {
	rec.refs -= 1
	if rec.refs > 0 {return}
	if rec.ok {catalog.load_result_destroy(&rec.result)}
	if rec.bytes != nil {delete(rec.bytes, w.qa)}
	free(rec, w.qa)
	w.stats.records_freed += 1
}

// Points `slot` at `rec` (taking one reference) and releases what it held.
@(private = "file")
slot_set :: proc(w: ^Watcher, slot: ^^Record, rec: ^Record) {
	if slot^ == rec {return}
	if rec != nil {rec.refs += 1}
	old := slot^
	slot^ = rec
	if old != nil {record_release(w, old)}
}

@(private = "file")
vec_clear :: proc(w: ^Watcher, v: ^[MAX_PATHS]^Record) {
	for i in 0 ..< MAX_PATHS {
		slot_set(w, &v[i], nil)
	}
}

@(private = "file")
vec_equal :: proc(a, b: ^[MAX_PATHS]^Record, n: int) -> bool {
	for i in 0 ..< n {
		if a[i] == nil || b[i] == nil {return false}
		if a[i] != b[i] && string(a[i].bytes) != string(b[i].bytes) {return false}
	}
	return true
}

@(private = "file")
destroy_result :: proc(w: ^Watcher, r: ^catalog.Load_Result) {
	catalog.load_result_destroy(r)
	free(r, w.qa)
}

// ---- reporting ----------------------------------------------------------------------------

@(private = "file")
report :: proc(w: ^Watcher, phase: Phase, ordinal, line: int, message: string) {
	t: Text
	text_put(&t, phase_text(phase))
	if ordinal > 0 && ordinal <= w.n {
		text_put(&t, ": source ")
		text_put_int(&t, ordinal)
		text_put(&t, " (")
		text_put_escaped(&t, w.paths[ordinal - 1])
		text_put(&t, ")")
	}
	if line > 0 {
		text_put(&t, " line ")
		text_put_int(&t, line)
	}
	text_put(&t, ": ")
	text_put(&t, message)
	diag_set(&w.diag, phase, text_finish(&t))
}

@(private = "file")
cache_store :: proc(c: ^Cached_Report, d: ^Diag) {
	c.len = d.len
	c.phase = d.phase
	copy(c.text[:d.len], d.text[:d.len])
}

@(private = "file")
cache_replay :: proc(w: ^Watcher, c: ^Cached_Report) {
	diag_set(&w.diag, c.phase, string(c.text[:c.len]))
}

// ---- observation ---------------------------------------------------------------------------

Poll :: enum u8 {
	Unchanged, // the complete vector equals the active set: nothing to do
	Failed, // no proposal; `w.diag` holds the first failure
	Cached, // a known semantic conflict for these exact bytes and generation
	Proposal, // a complete candidate is outstanding
	Busy, // a proposal is already outstanding, or the watcher is stopped
}

@(private = "file")
read_pass :: proc(w: ^Watcher) -> bool {
	used := u64(0)
	for i in 0 ..< w.n {
		limit := min(MAX_FILE_BYTES, MAX_TOTAL_BYTES - used)
		bytes, id, st := w.reader.read(w.reader.data, w.paths[i], limit, w.qa)
		w.stats.reads += 1
		if st != .Ok {
			w.stats.read_errors += 1
			if st == .Missing {
				w.cause = .Missing
				w.cause_source = i + 1
			}
			report(w, .Read, i + 1, 0, read_status_text(st))
			return false
		}
		if !within(used, MAX_TOTAL_BYTES, u64(len(bytes))) || u64(len(bytes)) > MAX_FILE_BYTES {
			if bytes != nil {delete(bytes, w.qa)}
			w.stats.read_errors += 1
			report(w, .Read, i + 1, 0, read_status_text(.Too_Large))
			return false
		}
		used += u64(len(bytes))
		w.p1[i] = id
		shared: ^Record
		if w.has_active && string(w.active[i].bytes) == string(bytes) {
			shared = w.active[i]
		} else if w.obs[i] != nil && string(w.obs[i].bytes) == string(bytes) {
			shared = w.obs[i]
		}
		if shared != nil {
			if bytes != nil {delete(bytes, w.qa)}
			slot_set(w, &w.cand[i], shared)
			continue
		}
		fresh := record_new(w, bytes, id)
		if fresh == nil {
			if bytes != nil {delete(bytes, w.qa)}
			report(w, .Read, i + 1, 0, read_status_text(.Allocation))
			return false
		}
		slot_set(w, &w.cand[i], fresh)
	}
	return true
}

// Parses one record. Returns false only for a transient failure (allocation), which is not
// recorded so a later tick retries. Deterministic errors are recorded in the record.
@(private = "file")
parse_record :: proc(w: ^Watcher, rec: ^Record) -> bool {
	w.stats.parses += 1
	if catalog.load_jsonl(nil, string(rec.bytes), &rec.result, w.qa) {
		rec.parsed = true
		rec.ok = true
		return true
	}
	status := rec.result.status
	rec.err_line = rec.result.error.line
	rec.err_len = min(len(rec.result.error.message), len(rec.err_text))
	copy(rec.err_text[:rec.err_len], rec.result.error.message[:rec.err_len])
	for rec.err_len > 0 && !utf8.valid_string(string(rec.err_text[:rec.err_len])) {
		rec.err_len -= 1
	}
	catalog.load_result_destroy(&rec.result)
	if status == .Allocation {
		rec.err_len = 0
		rec.err_line = 0
		return false
	}
	rec.parsed = true
	rec.ok = false
	rec.malformed = load_status_malformed(status)
	return true
}

@(private = "file")
discard_proposal :: proc(w: ^Watcher) {
	if w.proposal != nil {
		destroy_result(w, w.proposal)
		w.proposal = nil
	}
	w.proposing = false
}

// Pass 1 and the decision to propose. `session_gen` is the live session generation (zero at
// startup) and keys the compatibility cache. `force` is a manual reload: an unchanged set and a
// cached conflict no longer suppress a fresh verified proposal.
observe :: proc(w: ^Watcher, session_gen: u64, force := false) -> Poll {
	if w.proposing || w.stopped || w.n == 0 {return .Busy}
	w.stats.polls += 1
	w.cause = .None
	w.cause_source = 0
	vec_clear(w, &w.cand)
	if !read_pass(w) {
		vec_clear(w, &w.cand)
		return .Failed
	}
	if w.stopped {
		// Admission closed while Pass 1 was reading: nothing observed may be published.
		vec_clear(w, &w.cand)
		return .Busy
	}
	if !force && w.has_active && vec_equal(&w.cand, &w.active, w.n) {
		w.stats.unchanged += 1
		diag_clear(&w.diag)
		invalidate_caches(w)
		vec_clear(w, &w.cand)
		vec_clear(w, &w.obs)
		return .Unchanged
	}
	for i in 0 ..< w.n {
		slot_set(w, &w.obs[i], w.cand[i])
	}
	// A key must not pin records for a vector that is no longer the one observed.
	if w.dup_valid && !vec_equal(&w.cand, &w.dup_key, w.n) {
		vec_clear(w, &w.dup_key)
		w.dup_valid = false
	}
	if w.cmp_valid && (w.cmp_gen != session_gen || !vec_equal(&w.cand, &w.cmp_key, w.n)) {
		vec_clear(w, &w.cmp_key)
		w.cmp_valid = false
	}
	if !force && w.dup_valid && vec_equal(&w.cand, &w.dup_key, w.n) {
		w.stats.dup_hits += 1
		cache_replay(w, &w.dup_msg)
		vec_clear(w, &w.cand)
		return .Failed
	}
	if !force && w.cmp_valid && w.cmp_gen == session_gen && vec_equal(&w.cand, &w.cmp_key, w.n) {
		w.stats.compat_hits += 1
		cache_replay(w, &w.cmp_msg)
		vec_clear(w, &w.cand)
		return .Cached
	}
	for i in 0 ..< w.n {
		rec := w.cand[i]
		if !rec.parsed && !parse_record(w, rec) {
			report(w, .Parse, i + 1, 0, read_status_text(.Allocation))
			vec_clear(w, &w.cand)
			return .Failed
		}
		if !rec.ok {
			if rec.malformed {
				w.cause = .Malformed
				w.cause_source = i + 1
			}
			report(w, .Parse, i + 1, rec.err_line, string(rec.err_text[:rec.err_len]))
			vec_clear(w, &w.cand)
			return .Failed
		}
	}
	parts: [MAX_PATHS + 1]^catalog.Catalog
	parts[0] = w.builtin
	for i in 0 ..< w.n {
		parts[i + 1] = &w.cand[i].result.catalog
	}
	merged, err := new(catalog.Load_Result, w.qa)
	if err != nil {
		report(w, .Merge, 0, 0, "out of memory")
		vec_clear(w, &w.cand)
		return .Failed
	}
	w.stats.merges += 1
	merge_err: catalog.Merge_Error
	if !catalog.merge_catalogs(parts[:w.n + 1], merged, w.qa, &merge_err) {
		if merged.status == .Validation {
			t: Text
			text_put(&t, "duplicate shape id \"")
			text_put_escaped(&t, merge_err.id)
			text_put(&t, "\" in ")
			put_origin(&t, merge_err.first)
			text_put(&t, " and ")
			put_origin(&t, merge_err.second)
			report(w, .Merge, 0, 0, text_finish(&t))
			for i in 0 ..< w.n {
				slot_set(w, &w.dup_key[i], w.cand[i])
			}
			w.dup_valid = true
			cache_store(&w.dup_msg, &w.diag)
		} else {
			report(w, .Merge, 0, 0, merged.error.message)
		}
		destroy_result(w, merged)
		vec_clear(w, &w.cand)
		return .Failed
	}
	w.proposal = merged
	w.proposing = true
	w.stats.proposals += 1
	return .Proposal
}

@(private = "file")
put_origin :: proc(t: ^Text, part: int) {
	if part == 0 {
		text_put(t, "builtin")
		return
	}
	text_put(t, "source ")
	text_put_int(t, part)
}

// The outstanding candidate (nil when none). Borrowed until accept or reject.
proposal_catalog :: proc(w: ^Watcher) -> ^catalog.Catalog {
	if !w.proposing || w.proposal == nil {return nil}
	return &w.proposal.catalog
}

// The published catalog (nil before the first accept).
active_catalog :: proc(w: ^Watcher) -> ^catalog.Catalog {
	if w.merged == nil {return nil}
	return &w.merged.catalog
}

// ---- completion ---------------------------------------------------------------------------

Reject_Kind :: enum u8 {
	Transient, // retried on later ticks even with identical bytes
	Semantic, // a proven conflict; cached for these bytes and this generation
}

// Discards the candidate and keeps the active set. Reports `message` unless `phase` is .None
// (the caller already reported through verify).
reject :: proc(w: ^Watcher, kind: Reject_Kind, phase: Phase, ordinal, line: int, message: string, session_gen: u64) {
	if !w.proposing {return}
	discard_proposal(w)
	if phase != .None {
		report(w, phase, ordinal, line, message)
	}
	if kind == .Semantic {
		for i in 0 ..< w.n {
			slot_set(w, &w.cmp_key[i], w.cand[i])
		}
		w.cmp_valid = true
		w.cmp_gen = session_gen
		cache_store(&w.cmp_msg, &w.diag)
	}
	vec_clear(w, &w.cand)
	w.stats.rejects += 1
}

// Pass 2: reads every path again and requires the bytes and identities of Pass 1, then sweeps
// the path identities once more. On failure the diagnostic is stored and false returned.
verify :: proc(w: ^Watcher) -> bool {
	if !w.proposing || w.stopped {return false}
	used := u64(0)
	for i in 0 ..< w.n {
		limit := min(MAX_FILE_BYTES, MAX_TOTAL_BYTES - used)
		bytes, id, st := w.reader.read(w.reader.data, w.paths[i], limit, w.qa)
		w.stats.reads_pass2 += 1
		if st != .Ok {
			report(w, .Verify, i + 1, 0, read_status_text(st))
			return false
		}
		same := string(bytes) == string(w.cand[i].bytes) && id == w.p1[i]
		if bytes != nil {delete(bytes, w.qa)}
		if !same {
			report(w, .Verify, i + 1, 0, "file changed between reads")
			return false
		}
		used += u64(len(w.cand[i].bytes))
	}
	if w.reader.stat != nil {
		for i in 0 ..< w.n {
			id, st := w.reader.stat(w.reader.data, w.paths[i])
			if st != .Ok || id != w.p1[i] {
				report(w, .Verify, i + 1, 0, "file changed after verification")
				return false
			}
		}
	}
	return true
}

// Publishes the candidate: the active vector and merged owner are replaced and the previous
// merged owner waits in `retired` until retire (after its last borrower is gone).
accept :: proc(w: ^Watcher) -> bool {
	if !w.proposing || w.proposal == nil || w.stopped {return false}
	if w.retired != nil {
		destroy_result(w, w.retired)
		w.retired = nil
	}
	w.retired = w.merged
	w.merged = w.proposal
	w.proposal = nil
	w.proposing = false
	for i in 0 ..< w.n {
		slot_set(w, &w.active[i], w.cand[i])
	}
	w.has_active = true
	vec_clear(w, &w.cand)
	vec_clear(w, &w.dup_key)
	vec_clear(w, &w.cmp_key)
	w.dup_valid = false
	w.cmp_valid = false
	diag_clear(&w.diag)
	w.stats.accepts += 1
	return true
}

// Frees the merged catalog displaced by the last accept. Call only after every consumer of it
// (presenter, controller binding, session) has switched to the new one.
retire :: proc(w: ^Watcher) {
	if w.retired != nil {
		destroy_result(w, w.retired)
		w.retired = nil
	}
}

// Whether the retired owner is still waiting.
retire_pending :: proc(w: ^Watcher) -> bool {
	return w.retired != nil
}

// The conflict cache must not outlive a session replacement (edit, undo and redo change the
// generation, which already invalidates it by key).
invalidate_compat :: proc(w: ^Watcher) {
	vec_clear(w, &w.cmp_key)
	w.cmp_valid = false
}

// Drops both conflict caches and the references their keys hold.
invalidate_caches :: proc(w: ^Watcher) {
	vec_clear(w, &w.dup_key)
	w.dup_valid = false
	invalidate_compat(w)
}

// ---- time and lifetime -----------------------------------------------------------------------

// Monotonic admission: at least POLL_INTERVAL_NS since the last attempt.
due :: proc(w: ^Watcher, now_ns: u64) -> bool {
	if !w.enabled || w.stopped || w.n == 0 {return false}
	if !w.have_last {return true}
	return elapsed_due(w.last_ns, now_ns, POLL_INTERVAL_NS)
}

// Records the completion time of an admitted attempt (success or failure).
note_attempt :: proc(w: ^Watcher, now_ns: u64) {
	w.last_ns = now_ns
	w.have_last = true
}

// Closes admission for good. No poll can start afterwards.
watcher_stop :: proc(w: ^Watcher) {
	w.enabled = false
	w.stopped = true
}

// Releases everything exactly once. Safe on a zero watcher and when repeated.
watcher_destroy :: proc(w: ^Watcher) {
	w.enabled = false
	w.stopped = true
	if w.qa.procedure == nil {return}
	discard_proposal(w)
	vec_clear(w, &w.cand)
	vec_clear(w, &w.obs)
	vec_clear(w, &w.active)
	vec_clear(w, &w.dup_key)
	vec_clear(w, &w.cmp_key)
	if w.retired != nil {
		destroy_result(w, w.retired)
		w.retired = nil
	}
	if w.merged != nil {
		destroy_result(w, w.merged)
		w.merged = nil
	}
	for i in 0 ..< w.n {
		if len(w.paths[i]) > 0 {delete(w.paths[i], w.qa)}
		w.paths[i] = ""
	}
	w.n = 0
	w.has_active = false
	w.dup_valid = false
	w.cmp_valid = false
}
