// recovery.odin: whether a failed first observation may be replaced by the builtin baseline.
//
// Only a missing or deterministically malformed source is repairable. The first failure stops
// Pass 1, so every configured source is read again here under the same limits: a repairable
// source must not mask an unsafe later one. Anything that cannot be established refuses.
package emaki_diagram_watch

import catalog "../diagram_catalog"

Cause :: enum u8 {
	None, // no failure, or one that never admits recovery
	Missing,
	Malformed,
}

// Content errors. Capacity, allocation and argument failures are limits or faults, not content.
load_status_malformed :: proc "contextless" (s: catalog.Load_Status) -> bool {
	switch s {
	case .Syntax, .Record, .Schema, .Validation, .Depth:
		return true
	case .Ok, .Capacity, .Allocation, .Invalid_Argument:
		return false
	}
	return false
}

// Call after `observe` returned .Failed and before anything was published. Publishes nothing and
// leaves the watcher's records, diagnostic and statistics unchanged.
recovery_safe :: proc(w: ^Watcher) -> bool {
	if w.has_active || w.proposing || w.stopped || w.n == 0 {return false}
	if w.cause == .None {return false}
	loaded: [MAX_PATHS]catalog.Load_Result
	defer for i in 0 ..< MAX_PATHS {
		catalog.load_result_destroy(&loaded[i])
	}
	parts: [MAX_PATHS + 1]^catalog.Catalog
	parts[0] = w.builtin
	count := 1
	first := 0
	first_cause := Cause.None
	used := u64(0)
	for i in 0 ..< w.n {
		limit := min(MAX_FILE_BYTES, MAX_TOTAL_BYTES - used)
		bytes, _, st := w.reader.read(w.reader.data, w.paths[i], limit, w.qa)
		cause := Cause.None
		if st == .Missing {
			cause = .Missing
		} else if st != .Ok {
			return false
		} else {
			size := u64(len(bytes))
			fits := within(used, MAX_TOTAL_BYTES, size) && size <= MAX_FILE_BYTES
			good := fits && catalog.load_jsonl(nil, string(bytes), &loaded[i], w.qa)
			if bytes != nil {delete(bytes, w.qa)}
			if !fits {return false}
			used += size
			if good {
				parts[count] = &loaded[i].catalog
				count += 1
			} else if load_status_malformed(loaded[i].status) {
				cause = .Malformed
			} else {
				return false
			}
		}
		if cause != .None && first == 0 {
			first = i + 1
			first_cause = cause
		}
	}
	// A different first failure means the files changed between the two looks.
	if first != w.cause_source || first_cause != w.cause {return false}
	merged: catalog.Load_Result
	defer catalog.load_result_destroy(&merged)
	merge_err: catalog.Merge_Error
	return catalog.merge_catalogs(parts[:count], &merged, w.qa, &merge_err)
}
