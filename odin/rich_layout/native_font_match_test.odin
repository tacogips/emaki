#+build darwin
#+test
package rich_layout

import "base:runtime"
import "core:math"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import t "../typography"

@(test)
font_cache_keeps_exact_clamped_keys :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	start := cf_ledger_snapshot()
	nf: Native_Fonts
	spec := t.Text_Style_Spec{size = 16, weight = 400, line_height = 20}
	if !testing.expect_value(tt, native_fonts_init(&nf, spec, context.allocator, ""), Error.None) {
		return
	}
	for weight in ([?]f32{100, 250, 450.25, 450.75, 650, 900}) {
		for italic in ([?]bool{false, true}) {
			_, err := font_for(&nf, 16, weight, italic)
			testing.expect_value(tt, err, Error.None)
		}
	}
	// Repeats hit, adjacent f32 requests and clamped endpoints keep exact keys.
	count := len(nf.fonts)
	first, _ := font_for(&nf, 16, 650, false)
	again, _ := font_for(&nf, 16, 650, false)
	testing.expect(tt, first == again)
	testing.expect_value(tt, len(nf.fonts), count)
	font_for(&nf, 16, transmute(f32)(transmute(u32)f32(650) + 1), false)
	testing.expect_value(tt, len(nf.fonts), count + 1)
	font_for(&nf, 16, max(f32), false)
	testing.expect_value(tt, len(nf.fonts), count + 1)
	for bad in ([]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		font, err := font_for(&nf, 16, bad, false)
		testing.expect(tt, font == nil)
		testing.expect_value(tt, err, Error.Invalid_Data)
	}
	testing.expect_value(tt, len(nf.fonts), count + 1)

	native_fonts_destroy(&nf)
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect_value(tt, released, acquired)
}

failing_font_allocator :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	}
	return nil, nil
}

@(test)
font_insertion_failure_releases_the_match :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	start := cf_ledger_snapshot()
	nf: Native_Fonts
	spec := t.Text_Style_Spec{size = 16, weight = 400, line_height = 20}
	if !testing.expect_value(tt, native_fonts_init(&nf, spec, runtime.Allocator{failing_font_allocator, nil}, ""), Error.None) {
		return
	}
	font, err := font_for(&nf, 16, 500, false)
	testing.expect(tt, font == nil)
	testing.expect_value(tt, err, Error.Out_Of_Memory)
	native_fonts_destroy(&nf)
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect_value(tt, released, acquired)
}

@(test)
family_adapter_every_allocation_failure_unwinds :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	state: Tally
	allocator := tally_init(&state)
	defer tally_destroy(&state)
	names, err := enumerate_families(allocator)
	if !testing.expect_value(tt, err, Error.None) {return}
	testing.expect(tt, len(names) > 0)
	count := state.calls
	free_names(names, allocator)
	testing.expect_value(tt, state.live_bytes, 0)
	for ordinal in 1 ..= count {
		state.calls, state.fail_at = 0, ordinal
		failed, fail_err := enumerate_families(allocator)
		testing.expect(tt, failed == nil)
		testing.expect_value(tt, fail_err, Error.Out_Of_Memory)
		testing.expect_value(tt, state.calls, ordinal)
		testing.expect_value(tt, state.live_bytes, 0)
		testing.expect_value(tt, len(state.live), 0)
	}
}
