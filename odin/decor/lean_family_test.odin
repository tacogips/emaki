#+test
package decor

// The decor family of crates/emaki-core/tests/lean_oracle/hop_decor.rs. The Rust test draws 240
// random cases over the text below. Here every case of the same space runs once. The expected
// endpoints come from model_map in independent_test.odin (the design.md restatement) and are
// then counted in scalars of the edited text. The opacity grid uses integer arithmetic.

import "core:testing"
import "core:unicode/utf8"
import "../document"

@(test)
test_lean_family_exhaustive_replace_edits_and_min_width :: proc(t: ^testing.T) {
	text := "a漢😀bc￼de"
	starts := make([dynamic]uint, context.temp_allocator)
	for _, i in text {
		append(&starts, uint(i))
	}
	append(&starts, uint(len(text)))
	testing.expect_value(t, len(starts), 9)
	checked := 0
	for fi in 0 ..< len(starts) {
		for ti in fi ..< len(starts) {
			f, to := starts[fi], starts[ti]
			edited := text[:f]
			after := text[to:]
			doc_text := make([]u8, len(edited) + len("漢") + len(after), context.temp_allocator)
			copy(doc_text, edited)
			copy(doc_text[len(edited):], "漢")
			copy(doc_text[len(edited) + len("漢"):], after)
			new_text := string(doc_text)
			testing.expect(t, utf8.valid_string(new_text), "edited text is valid UTF-8")
			for mfi in 0 ..< len(starts) {
				for mti in mfi ..< len(starts) {
					for keep in 0 ..< 2 {
						m := Mark{starts[mfi], starts[mti], {}}
						if keep == 0 {
							m.style.min_width = f32(1)
						}
						out, kept, ok := mark_map_through(m, document.Edit{f, to, "漢"})
						testing.expect(t, ok, "ordered edit within bounds maps")
						a := model_map(f, to, 3, m.from, true)
						b := model_map(f, to, 3, m.to, false)
						want_kept := a < b || keep == 0
						if !testing.expectf(t, kept == want_kept, "kept edit %d..%d mark %d..%d keep %d", f, to, m.from, m.to, keep) {
							return
						}
						if kept {
							testing.expect_value(t, out.from, a)
							testing.expect_value(t, out.to, max(a, b))
							// Endpoints stay on scalar boundaries of the edited text.
							testing.expect(t, int(out.from) == len(new_text) || utf8.rune_start(new_text[out.from]), "start on a boundary")
							testing.expect(t, int(out.to) == len(new_text) || utf8.rune_start(new_text[out.to]), "end on a boundary")
							testing.expect(t, utf8.rune_count_in_string(new_text[:out.from]) <= utf8.rune_count_in_string(new_text[:out.to]), "scalar order")
						}
						checked += 1
					}
				}
			}
		}
	}
	testing.expect_value(t, checked, 45 * 45 * 2)
}

@(test)
test_lean_family_opacity_grid :: proc(t: ^testing.T) {
	for alpha in 0 ..< 5 {
		for beta in 0 ..< 5 {
			a := f32(alpha) * 0.25
			b := f32(beta) * 0.25
			got := combine_opacity(a, b)
			// Quarter steps multiply exactly, so the product is alpha * beta / 16.
			testing.expectf(t, got == f32(alpha * beta) / 16.0, "combine_opacity(%v, %v) = %v", a, b, got)
			// The Rust row records floor(product * 1000), which is alpha * beta * 125 / 2 in integers.
			testing.expect_value(t, int(got * 1000), alpha * beta * 125 / 2)
		}
	}
}
