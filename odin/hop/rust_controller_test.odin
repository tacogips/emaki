#+build darwin
#+test
package hop

// The Rust label policy through the real editor Controller and the offscreen Metal
// overlay, at 1x and 2x. Targets come from the production scan. Labels, narrowing
// and jump bytes are asserted against the pinned expansion port (ref_expand), and
// overlay ink and restored pixels against frames read back from the GPU.

import "core:strings"
import "core:testing"
import "../document"
import "../editor"
import mv "../metalview"

// n + 1 words, three to a line and wide enough apart that badges do not overlap, so
// the head word at byte 0 leaves n targets.
grid_text :: proc(words: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< words {
		strings.write_string(&b, "xxxxxxxx")
		strings.write_string(&b, "\n" if i % 3 == 2 || i + 1 == words else " ")
	}
	return strings.to_string(b)
}

// Rank r of the live session, with its byte, for the current label set.
rank_byte :: proc(h: ^Harness, rank: uint) -> uint {
	tg, _ := session_target(&h.ctl.s, rank)
	return tg.byte
}

@(test)
test_rust_controller_policy_is_forwarded_and_validated :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, grid_text(28), DEFAULT_KEYS, {}, {}, .Rust) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, h.ctl.s.policy, Label_Policy.Rust)
	other: Controller
	testing.expect_value(t, controller_init(&other, &h.eng, &h.view, "abc", {}, context.allocator, .Rust), Error.None)
	testing.expect(t, other.ready)
	testing.expect_value(t, other.s.policy, Label_Policy.Rust)
	controller_destroy(&other)
	for keys in ([]string{"a", "", "aa", "\xffa"}) {
		testing.expect_value(t, controller_init(&other, &h.eng, &h.view, keys, {}, context.allocator, .Rust), Error.Bad_Config)
		testing.expect(t, !other.ready)
	}
	// the explicit bounded policy and the default stay selectable with the same alphabet
	testing.expect_value(t, controller_init(&other, &h.eng, &h.view, DEFAULT_KEYS, {}, context.allocator, .Bounded), Error.None)
	testing.expect_value(t, other.s.policy, Label_Policy.Bounded)
	controller_destroy(&other)
	testing.expect_value(t, controller_init(&other, &h.eng, &h.view), Error.None)
	testing.expect_value(t, other.s.policy, Label_Policy.Bounded)
	controller_destroy(&other)
}

@(test)
test_rust_controller_27_targets_short_long_cancel_and_miss_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, grid_text(28), DEFAULT_KEYS, {}, {}, .Rust) {return}
		defer harness_destroy(&h)
		p := params_for(300, 300, scale)
		if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
		base, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&base)
		want := ref_expand(27, DEFAULT_KEYS)

		// start and the full 27 label overlay
		out, err := controller_start(&h.ctl, .Word, p)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, out.handled && out.redraw)
		if !testing.expect_value(t, controller_phase(&h.ctl), Phase.Choosing) {return}
		testing.expect_value(t, session_count(&h.ctl.s), uint(27))
		for i in 0 ..< 27 {
			testing.expect_value(t, rune_string(session_code(&h.ctl.s, uint(i))), want[i])
		}
		long_a := rank_byte(&h, 25)
		img, rok := render(t, &h, p)
		if !rok {return}
		defer image_destroy(&img)
		testing.expectf(t, check_overlay(t, &h, p, base, img, scale) >= 3, "27 labels at %dx", scale)

		// j narrows to ja and js, suffixes a and s with ink
		out, err = controller_feed(&h.ctl, 'j', p)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, out.handled && out.redraw && !out.selection_changed)
		testing.expect_value(t, out.result.kind, Result_Kind.Pending)
		testing.expect_value(t, session_count(&h.ctl.s), uint(2))
		testing.expect_value(t, rune_string(session_suffix(&h.ctl.s, 0)), "a")
		testing.expect_value(t, rune_string(session_suffix(&h.ctl.s, 1)), "s")
		narrowed, nok := render(t, &h, p)
		if !nok {return}
		defer image_destroy(&narrowed)
		testing.expect(t, !images_equal(narrowed, img), "the narrowed overlay differs from the full one")
		testing.expectf(t, check_overlay(t, &h, p, base, narrowed, scale) >= 1, "narrowed labels at %dx", scale)

		// cancel restores the base pixels exactly
		out = controller_cancel(&h.ctl)
		testing.expect(t, out.handled && out.redraw)
		restored, rrok := render(t, &h, p)
		if !rrok {return}
		defer image_destroy(&restored)
		testing.expect(t, images_equal(base, restored), "cancel restored the base frame")

		// ja jumps to rank 25 and collapses the selection without editing
		revision := editor.engine_revision(&h.eng)
		_, _ = controller_start(&h.ctl, .Word, p)
		_, _ = controller_feed(&h.ctl, 'j', p)
		out, err = controller_feed(&h.ctl, 'a', p)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.result.kind, Result_Kind.Jump)
		testing.expect_value(t, out.result.byte, long_a)
		testing.expect(t, out.selection_changed)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.selection_cursor(long_a))
		testing.expect_value(t, editor.engine_revision(&h.eng), revision)
		testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)

		// js jumps to rank 26. The new selection becomes the head, so scan again.
		_, _ = controller_start(&h.ctl, .Word, p)
		_, _ = controller_feed(&h.ctl, 'j', p)
		out, err = controller_feed(&h.ctl, 's', p)
		testing.expect_value(t, out.result.kind, Result_Kind.Jump)
		testing.expect_value(t, session_phase(&h.ctl.s), Phase.Idle)

		// a short label jumps at once. The head moved, so the nearest target is known
		// from the production scan of the new head and a fresh start.
		_, _ = controller_start(&h.ctl, .Word, p)
		nearest := rank_byte(&h, 0)
		out, err = controller_feed(&h.ctl, 'a', p)
		testing.expect_value(t, out.result.kind, Result_Kind.Jump)
		testing.expect_value(t, out.result.byte, nearest)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.selection_cursor(nearest))

		// jd misses and cancels with the base pixels back (selection head is where it was)
		_, _ = controller_start(&h.ctl, .Word, p)
		_, _ = controller_feed(&h.ctl, 'j', p)
		out, err = controller_feed(&h.ctl, 'd', p)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.result.kind, Result_Kind.Cancel)
		testing.expect_value(t, out.result.reason, Cancel_Reason.Miss)
		testing.expect(t, out.redraw)
		testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)
		free_all(context.temp_allocator)
	}
}

@(test)
test_rust_controller_long_label_frame_past_two_keys_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, grid_text(53), DEFAULT_KEYS, {}, {}, .Rust) {return}
		defer harness_destroy(&h)
		p := params_for(300, 420, scale)
		if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
		base, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&base)
		want := ref_expand(52, DEFAULT_KEYS)
		_, err := controller_start(&h.ctl, .Word, p)
		testing.expect_value(t, err, Error.None)
		if !testing.expect_value(t, session_count(&h.ctl.s), uint(52)) {return}
		longest := 0
		for i in 0 ..< 52 {
			testing.expect_value(t, rune_string(session_code(&h.ctl.s, uint(i))), want[i])
			longest = max(longest, len(want[i]))
		}
		testing.expect_value(t, longest, 3)
		// the full frame carries three key labels
		full, fok := render(t, &h, p)
		if !fok {return}
		defer image_destroy(&full)
		testing.expectf(t, check_overlay(t, &h, p, base, full, scale) >= 3, "52 labels at %dx", scale)
		last := rank_byte(&h, 51)

		// jj narrows to jja and jjs, then s jumps to rank 51
		_, _ = controller_feed(&h.ctl, 'j', p)
		out: Outcome
			out, err = controller_feed(&h.ctl, 'j', p)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.result.kind, Result_Kind.Pending)
		testing.expect_value(t, session_count(&h.ctl.s), uint(2))
		testing.expect_value(t, rune_string(session_suffix(&h.ctl.s, 0)), "a")
		testing.expect_value(t, rune_string(session_suffix(&h.ctl.s, 1)), "s")
		deep, dok := render(t, &h, p)
		if !dok {return}
		defer image_destroy(&deep)
		testing.expectf(t, check_overlay(t, &h, p, base, deep, scale) >= 1, "deep narrowed labels at %dx", scale)
		out, err = controller_feed(&h.ctl, 's', p)
		testing.expect_value(t, out.result.kind, Result_Kind.Jump)
		testing.expect_value(t, out.result.byte, last)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.selection_cursor(last))
		free_all(context.temp_allocator)
	}
}
