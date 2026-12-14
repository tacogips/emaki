// ids.odin: identity resolution and display prefixes (reducer.rs resolve_id / short_ids).
//
// Persistent identity is the full UTF-8 byte string. A batch ref wins over everything, then an
// exact ID at any length; only a query of MIN_PREFIX or more BYTES matches by prefix, over both
// kinds, sorted and deduplicated by bytes.
package emaki_diagram_edit

import "core:mem"

Ref_Binding :: struct {
	name, id: string,
}

Resolve_Status :: enum u8 {
	Found,
	Not_Found,
	Ambiguous,
	Out_Of_Memory,
}

// `id` and every candidate are borrowed from the document or bindings; the candidate slice is
// allocated from the allocator given to resolve_core.
Resolution :: struct {
	status:     Resolve_Status,
	id:         string,
	candidates: []string,
}

has_prefix_bytes :: proc(s, prefix: string) -> bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

// Insertion sort ascending by bytes, then drop equal neighbours. Returns the new length.
sort_dedup :: proc(a: []string) -> int {
	for i in 1 ..< len(a) {
		v := a[i]
		j := i
		for j > 0 && v < a[j - 1] {
			a[j] = a[j - 1]
			j -= 1
		}
		a[j] = v
	}
	n := 0
	for i in 0 ..< len(a) {
		if n == 0 || a[n - 1] != a[i] {
			a[n] = a[i]
			n += 1
		}
	}
	return n
}

@(private = "file")
consider :: proc(id, query: string, prefix_ok: bool, cands: ^[dynamic]string) -> (exact: bool, oom: bool) {
	if id == query {return true, false}
	if prefix_ok && has_prefix_bytes(id, query) {
		_, err := append(cands, id)
		if err != nil {return false, true}
	}
	return false, false
}

resolve_core :: proc(els: []Element, conns: []Connector, refs: []Ref_Binding, query: string, a: mem.Allocator) -> Resolution {
	for r in refs {
		if r.name == query {return Resolution{status = .Found, id = r.id}}
	}
	prefix_ok := len(query) >= MIN_PREFIX
	cands, merr := make([dynamic]string, 0, 4, a)
	if merr != nil {return Resolution{status = .Out_Of_Memory}}
	for i in 0 ..< len(els) {
		exact, oom := consider(els[i].id, query, prefix_ok, &cands)
		if oom {return Resolution{status = .Out_Of_Memory}}
		if exact {return Resolution{status = .Found, id = els[i].id}}
	}
	for i in 0 ..< len(conns) {
		exact, oom := consider(conns[i].id, query, prefix_ok, &cands)
		if oom {return Resolution{status = .Out_Of_Memory}}
		if exact {return Resolution{status = .Found, id = conns[i].id}}
	}
	n := sort_dedup(cands[:])
	if n == 1 {return Resolution{status = .Found, id = cands[0]}}
	if n == 0 {return Resolution{status = .Not_Found}}
	return Resolution{status = .Ambiguous, candidates = cands[:n]}
}

Short_Id :: struct {
	id:     string, // owned copy
	prefix: string, // a prefix of `id` (shares its bytes)
}

@(private = "file")
is_boundary :: proc(s: string, i: int) -> bool {
	return i == len(s) || (i < len(s) && (s[i] & 0xC0) != 0x80)
}

// Shortest unambiguous prefix per distinct ID, at least MIN_PREFIX bytes, on a UTF-8 boundary,
// falling back to the full ID. The output is sorted by ID bytes; strings are copies in `a`.
short_ids_core :: proc(ids: []string, a: mem.Allocator) -> ([]Short_Id, bool) {
	work, merr := make([]string, len(ids), a)
	if merr != nil {return nil, false}
	copy(work, ids)
	n := sort_dedup(work)
	if n == 0 {return nil, true}
	out, oerr := make([]Short_Id, n, a)
	if oerr != nil {return nil, false}
	for k in 0 ..< n {
		id := work[k]
		end := len(id)
		for i := MIN_PREFIX; i <= len(id); i += 1 {
			if !is_boundary(id, i) {continue}
			unique := true
			for j in 0 ..< n {
				if j != k && has_prefix_bytes(work[j], id[:i]) {
					unique = false
					break
				}
			}
			if unique {
				end = i
				break
			}
		}
		copy_id, ok := cl_str(a, id)
		if !ok {return nil, false}
		out[k] = Short_Id{copy_id, copy_id[:end]}
	}
	return out, true
}
