#+test
package page_catalog

// Shared test helpers. References are written from design.md, not from the
// production code, except where a test explicitly states it reuses a stride
// origin definition.

import "base:runtime"
import "core:math"
import "core:testing"
import "../page"

NAN := math.nan_f64()
INF := math.INF_F64
NEG_INF := -math.INF_F64

must_layout :: proc(t: ^testing.T, doc: Document, w, h, scroll, card, gap: f64, frame: u64 = 1) -> Layout {
	l, ok := layout(doc, Viewport{w, h, scroll}, card, gap, frame)
	testing.expect(t, ok, "layout must be valid")
	return l
}

// Two 0.75 pages in a 300 x 400 viewport at card 120 and gap 8: two columns,
// page 0 at (0,0)-(120,160) and page 1 at (128,0)-(248,160).
pair_doc :: proc() -> Document {
	return document(1, 2, Page_Range{0, 2})
}

pair_layout :: proc(t: ^testing.T, frame: u64 = 1) -> Layout {
	return must_layout(t, pair_doc(), 300, 400, 0, 120, 8, frame)
}

PAIR_ASPECTS := [2]f64{0.75, 0.75}

// Neighbouring representable values (positive and negative finite numbers).
next_up :: proc(x: f64) -> f64 {
	b := transmute(u64)x
	if x == 0 {
		return transmute(f64)u64(1)
	}
	if x > 0 {
		return transmute(f64)(b + 1)
	}
	return transmute(f64)(b - 1)
}

next_down :: proc(x: f64) -> f64 {
	return -next_up(-x)
}

Counting :: struct {
	calls: int,
}

counting_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	c := (^Counting)(data)
	c.calls += 1
	return nil, .Out_Of_Memory
}

// Reference unit normalization: floor(k * 10000 / 1024) clamped to 0..10000,
// with floor division for negative k.
ref_norm :: proc(k: int) -> u16 {
	z := k * 10000
	q := z / 1024
	if z % 1024 != 0 && z < 0 {
		q -= 1
	}
	return u16(min(max(q, 0), 10000))
}

expect_outcome :: proc(t: ^testing.T, o: Outcome, kind: Outcome_Kind, serial: u64, reason: Reason, loc := #caller_location) {
	testing.expect_value(t, o.kind, kind, loc)
	testing.expect_value(t, o.serial, serial, loc)
	testing.expect_value(t, o.reason, reason, loc)
}

expect_points :: proc(t: ^testing.T, got: []page.Norm_Pt, want: []page.Norm_Pt, loc := #caller_location) {
	testing.expect_value(t, len(got), len(want), loc)
	if len(got) == len(want) {
		for i in 0 ..< len(got) {
			testing.expect_value(t, got[i], want[i], loc)
		}
	}
}
