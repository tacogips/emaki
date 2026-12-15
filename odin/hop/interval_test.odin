#+test
package hop

// Native counterparts of the Lean reducer theorems (proofs/Verified.lean):
//   interval_equiv / prefix_interval  the O(1) interval narrowing equals the exact,
//                                     rank-ordered set of codes with the typed prefix
//   suffix_of                         remaining suffixes have length d - u >= 1
//   missing_prefix                    no code with the prefix => Miss
//   jump_sound                        a completed code jumps to the owner of that code
// plus the defensive guards added after review.

import "core:strings"
import "core:testing"
import "../document"

runes_equal :: proc(a, b: []rune) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// Every typed prefix of length 1 .. d-1 over the alphabet (including prefixes that no
// label starts with) is checked against a brute-force filter of the full codes.
@(test)
test_live_set_equals_brute_force_prefix_filter_for_every_prefix :: proc(t: ^testing.T) {
	for keys in ([]string{"abc", "01", "éñü"}) {
		kr := runes_of(keys)
		defer delete(kr)
		k := uint(len(kr))
		for n in ([]uint{2, 3, 4, 5, 8, 9, 10, 17, 27, 28, 30, 82}) {
			b := strings.builder_make()
			defer strings.builder_destroy(&b)
			for _ in 0 ..< n + 1 {
				strings.write_string(&b, "a ")
			}
			f: Fixture
			if !fixture_init(t, &f, strings.to_string(b), keys) {return}
			defer fixture_destroy(&f)

			_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
			if !testing.expect_value(t, err, Error.None) {return}
			if !testing.expect_value(t, session_count(&f.s), n) {return}
			d, _ := session_depth(&f.s)
			all := make([]rune, int(n * d))
			defer delete(all)
			for i in 0 ..< n {
				copy(all[int(i * d):int((i + 1) * d)], session_code(&f.s, i))
			}
			session_cancel(&f.s)

			for u in uint(1) ..< d {
				total := label_pow(k, u)
				for idx in 0 ..< total {
					prefix := make([]rune, int(u))
					defer delete(prefix)
					for j in 0 ..< u {
						prefix[j] = kr[(idx / label_pow(k, u - 1 - j)) % k]
					}
					expected := make([dynamic]uint)
					defer delete(expected)
					for r in 0 ..< n {
						if runes_equal(all[int(r * d):int(r * d + u)], prefix) {
							append(&expected, r)
						}
					}
					_, serr := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
					if !testing.expect_value(t, serr, Error.None) {return}
					res, ferr := type_code(&f.s, &f.doc, prefix, 1)
					testing.expect_value(t, ferr, Error.None)
					if len(expected) == 0 {
						// missing-prefix cancellation
						testing.expect_value(t, res.kind, Result_Kind.Cancel)
						testing.expect_value(t, res.reason, Cancel_Reason.Miss)
						testing.expect_value(t, session_phase(&f.s), Phase.Idle)
						continue
					}
					if !testing.expect_value(t, res.kind, Result_Kind.Pending) {return}
					if !testing.expectf(
						t,
						session_count(&f.s) == uint(len(expected)),
						"keys %q n=%d prefix %v: live %d want %d",
						keys,
						n,
						prefix,
						session_count(&f.s),
						len(expected),
					) {
						return
					}
					for r, i in expected {
						tg, _ := session_target(&f.s, uint(i))
						suffix := session_suffix(&f.s, uint(i))
						// rank order and exact owner
						testing.expect_value(t, tg.byte, 2 * (r + 1))
						// suffix is the code tail, nonempty, of length d - u
						testing.expect(t, len(suffix) == int(d - u) && len(suffix) >= 1, "suffix length d-u >= 1")
						testing.expect(
							t,
							runes_equal(suffix, all[int(r * d + u):int((r + 1) * d)]),
							"suffix equals the code tail",
						)
					}
					session_cancel(&f.s)
				}
			}
		}
	}
}

// A completed code jumps to exactly the owner of that code (converse soundness): every
// jump byte is one of the scanned targets, so it is inside the document.
@(test)
test_completed_code_jumps_to_its_owner_inside_the_document :: proc(t: ^testing.T) {
	text_src := "a b c d e f g h i j k l m n o p"
	f: Fixture
	if !fixture_init(t, &f, text_src, "abc") {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	if !testing.expect_value(t, err, Error.None) {return}
	n := session_count(&f.s)
	d, _ := session_depth(&f.s)
	codes := make([]rune, int(n * d))
	defer delete(codes)
	owners := make([]uint, int(n))
	defer delete(owners)
	for i in 0 ..< n {
		copy(codes[int(i * d):int((i + 1) * d)], session_code(&f.s, i))
		tg, _ := session_target(&f.s, i)
		owners[i] = tg.byte
	}
	session_cancel(&f.s)
	doc_len := document.document_len(&f.doc)
	for r in 0 ..< n {
		_, serr := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
		if !testing.expect_value(t, serr, Error.None) {return}
		res, ferr := type_code(&f.s, &f.doc, codes[int(r * d):int((r + 1) * d)], 1)
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, res.kind, Result_Kind.Jump)
		testing.expect_value(t, res.byte, owners[r])
		testing.expect(t, res.byte <= doc_len, "jump inside the document")
	}
}

@(test)
test_label_encode_with_no_keys_is_inert :: proc(t: ^testing.T) {
	out := [3]rune{'x', 'y', 'z'}
	label_encode(out[:], nil, 7)
	testing.expect_value(t, out, [3]rune{0, 0, 0})
}

@(test)
test_scan_with_nil_output_is_rejected :: proc(t: ^testing.T) {
	doc, ok := doc_make(t, "a b c")
	if !ok {return}
	defer document.document_destroy(&doc)
	testing.expect_value(t, scan_targets(nil, &doc, default_scan(0), .Word, 0), Error.Bad_Input)
}

// A Word start never retains the scan filter pointer once labels are exposed.
@(test)
test_choosing_session_drops_the_borrowed_scan_filter :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "a b c d e") {return}
	defer fixture_destroy(&f)
	marker := 7
	sc := default_scan(0)
	sc.filter.user = &marker
	_, err := session_start(&f.s, &f.doc, .Word, sc, 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_phase(&f.s), Phase.Choosing)
	testing.expect(t, f.s.scan.filter.user == nil, "filter pointer not retained while choosing")
	session_cancel(&f.s)
}
