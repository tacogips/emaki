#+build darwin
#+test
package main

// The narrowing fields of a state record (hop_docs/narrowing.md): all extended fields, or
// exactly the legacy ones with n at most 3.

import "core:testing"
import q "../../../vendor/raven/quint-odin"

// A legacy state record with the given `n`, followed by the extra fields.
@(private = "file")
state_record :: proc(n: q.Big_Int, extra: []q.Record_Field) -> q.Value {
	fields := make([dynamic]q.Record_Field, context.temp_allocator)
	for name in S_FIELDS {
		value: q.Value
		switch name {
		case "foc", "mark", "vimok", "ro", "fresh", "pr", "dirty", "geo":
			value = false
		case "rk", "fr":
			value = q.List(nil)
		case "own":
			value = string("") // Big_Int is a distinct string, so name the variant
		case "n":
			value = n
		case:
			value = q.Big_Int("0")
		}
		append(&fields, q.Record_Field{name, value})
	}
	append(&fields, ..extra)
	return q.Record(fields[:])
}

@(private = "file")
accepts :: proc(n: q.Big_Int, extra: []q.Record_Field) -> bool {
	_, err := decode_state(state_record(n, extra), context.temp_allocator)
	return err == nil
}

@(test)
test_decode_state_legacy_and_extended_fields :: proc(t: ^testing.T) {
	used := q.Record_Field{"used", q.Big_Int("0")}
	suffix := q.Record_Field{"suffix", q.List(nil)}
	other := q.Record_Field{"other", false}

	testing.expect(t, accepts("3", {}), "legacy small record")
	testing.expect(t, !accepts("4", {}), "legacy record above the small fixtures")
	testing.expect(t, !accepts("28", {}), "legacy large record")
	testing.expect(t, accepts("28", {used, suffix}), "extended large record")
	testing.expect(t, !accepts("3", {used}), "used without suffix")
	testing.expect(t, !accepts("3", {suffix}), "suffix without used")
	testing.expect(t, !accepts("28", {used, suffix, other}), "extra field on an extended record")
	testing.expect(t, !accepts("3", {other}), "extra field on a legacy record")
}
