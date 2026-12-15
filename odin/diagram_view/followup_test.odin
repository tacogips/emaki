#+build darwin
#+test
package emaki_diagram_view

// Round 3 regressions, one independent test per R2 follow-up (review.md R2): checked
// one-shot allocation handling, NUL-safe label keys, the candidate budget of scenes that
// draw nothing, and nonfinite preview rejection.

import "base:runtime"
import "core:math"
import "core:testing"
import dg "../diagram"
import metal "../../vendor/gekko/metal"

// An allocator that fails exactly one allocation: the `fail_at`-th (zero based) allocating
// call. Frees and everything else pass through to `backing`. `fail_at < 0` never fails.
Oneshot_Alloc :: struct {
	backing: runtime.Allocator,
	calls:   int,
	fail_at: int,
	failed:  bool,
}

@(private = "file")
oneshot_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, align: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	s := (^Oneshot_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		n := s.calls
		s.calls += 1
		if n == s.fail_at {
			s.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return s.backing.procedure(s.backing.data, mode, size, align, old, old_size, loc)
}

@(private = "file")
oneshot :: proc(s: ^Oneshot_Alloc, fail_at: int) -> runtime.Allocator {
	s.backing = context.allocator
	s.calls = 0
	s.fail_at = fail_at
	s.failed = false
	return runtime.Allocator{procedure = oneshot_proc, data = s}
}

// ---------------------------------------------------------------------------------------
// One-shot allocation failure in the sidecar builders: every allocation point either
// succeeds or reports `.Allocation`, and `sidecar_destroy` leaves nothing behind (the test
// runner's tracking allocator reports leaks and bad frees).
// ---------------------------------------------------------------------------------------

@(test)
sidecar_build_reports_every_one_shot_allocation_failure :: proc(t: ^testing.T) {
	els := [2]Style_Entry{{id = "a", fields = Style_Fields{fill = "#112233", dash_array = []f64{1, 2}}}, {id = "b", fields = Style_Fields{stroke = "#445566"}}}
	elabels := [3]Label_Entry{{id = "a", slot = "main", text = "one"}, {id = "a", slot = "sub", text = "two"}, {id = "b", slot = "main", text = "three"}}
	clabels := [1]Label_Entry{{id = "c", text = "link"}}
	in_ := Sidecar_Input {
		elements         = els[:],
		element_labels   = elabels[:],
		connector_labels = clabels[:],
		font_family      = "Helvetica",
	}
	saw_failure := false
	for n in 0 ..< 256 {
		oa: Oneshot_Alloc
		a := oneshot(&oa, n)
		sc: Sidecar
		err := sidecar_build(&sc, &in_, DEFAULT_LIMITS, a)
		if oa.failed {
			saw_failure = true
			testing.expectf(t, err == .Allocation, "fail_at=%d: got %v, want Allocation", n, err)
		} else {
			testing.expectf(t, err == .None, "fail_at=%d (never reached): got %v", n, err)
			v, ok := sidecar_element_label(&sc, "a", "sub")
			testing.expect(t, ok && v == "two")
		}
		sidecar_destroy(&sc)
		if !oa.failed {break} // every allocation point has been exercised
	}
	testing.expect(t, saw_failure)
}

@(test)
resolve_dash_reports_a_failed_pattern_allocation :: proc(t: ^testing.T) {
	oa: Oneshot_Alloc
	a := oneshot(&oa, 0)
	out := make([dynamic]f64, 0, 0, a)
	defer delete(out)
	f := Style_Fields {
		dash_preset = Dash_Preset.Dashed,
	}
	_, ok := resolve_dash(&f, false, 2, &out)
	testing.expect(t, oa.failed)
	testing.expect(t, !ok)
	testing.expect_value(t, len(out), 0) // never a truncated pattern
	// A later call with room succeeds and is complete.
	oa.fail_at = -1
	_, ok = resolve_dash(&f, false, 2, &out)
	testing.expect(t, ok)
	testing.expect_value(t, len(out), 2)
}

// ---------------------------------------------------------------------------------------
// One-shot allocation failure during a whole preparation: atomic, then recoverable.
// ---------------------------------------------------------------------------------------

@(test)
prepare_is_atomic_under_every_one_shot_view_allocation_failure :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "Hi")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 2, 1)
	if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}

	oa: Oneshot_Alloc
	saved := rig.view.allocator
	defer {rig.view.allocator = saved}
	cur := rig.view.current
	scene := rig.view.scene
	cache_len := len(rig.view.cache)
	cache_bytes := rig.view.cache_bytes
	succeeded := false
	for n in 0 ..< 512 {
		rig.view.allocator = oneshot(&oa, n)
		in_.scene_revision = u64(10 + n) // new scene and frame every attempt
		err := view_prepare(&rig.view, &in_)
		oa.fail_at = -1
		rig.view.allocator = saved
		if err == .None {
			succeeded = true
			break
		}
		// Atomic failure: nothing published, nothing cached.
		testing.expectf(t, rig.view.current == cur, "fail_at=%d: published generation changed (%v)", n, err)
		testing.expectf(t, rig.view.scene == scene, "fail_at=%d: published scene changed", n)
		testing.expectf(t, len(rig.view.cache) == cache_len, "fail_at=%d: cache grew", n)
		testing.expectf(t, rig.view.cache_bytes == cache_bytes, "fail_at=%d: cache bytes changed", n)
	}
	testing.expect(t, succeeded)
}

// ---------------------------------------------------------------------------------------
// NUL-safe element label keys: ("a\x00b", "c") and ("a", "b\x00c") are different labels.
// ---------------------------------------------------------------------------------------

@(test)
element_labels_with_nul_bytes_never_collide :: proc(t: ^testing.T) {
	labels := [3]Label_Entry {
		{id = "a\x00b", slot = "c", text = "first"},
		{id = "a", slot = "b\x00c", text = "second"},
		{id = "a\x00b\x00c", slot = "", text = "third"},
	}
	in_ := Sidecar_Input {
		element_labels = labels[:],
	}
	sc: Sidecar
	defer sidecar_destroy(&sc)
	if !testing.expect_value(t, sidecar_build(&sc, &in_, DEFAULT_LIMITS, context.allocator), Error.None) {return}
	v1, ok1 := sidecar_element_label(&sc, "a\x00b", "c")
	v2, ok2 := sidecar_element_label(&sc, "a", "b\x00c")
	v3, ok3 := sidecar_element_label(&sc, "a\x00b\x00c", "")
	testing.expect(t, ok1 && v1 == "first")
	testing.expect(t, ok2 && v2 == "second")
	testing.expect(t, ok3 && v3 == "third")
	_, ok4 := sidecar_element_label(&sc, "a", "b")
	_, ok5 := sidecar_element_label(&sc, "a\x00b", "")
	testing.expect(t, !ok4 && !ok5)

	// A true duplicate (same id and slot) is still rejected.
	dup := [2]Label_Entry{{id = "a\x00b", slot = "c", text = "x"}, {id = "a\x00b", slot = "c", text = "y"}}
	in2 := Sidecar_Input {
		element_labels = dup[:],
	}
	sc2: Sidecar
	testing.expect_value(t, sidecar_build(&sc2, &in2, DEFAULT_LIMITS, context.allocator), Error.Bad_Input)
	sidecar_destroy(&sc2)
}

// ---------------------------------------------------------------------------------------
// The retained budget applies to a candidate that draws nothing.
// ---------------------------------------------------------------------------------------

@(test)
candidate_budget_is_enforced_when_the_clip_draws_nothing :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}
	sb := rig.view.scene.bytes
	if !testing.expect(t, sb > 0) {return}
	cur := rig.view.current
	scene := rig.view.scene
	// Room for the published state but not for a second scene next to it.
	rig.view.limits.retained_bytes = retained_total(&rig.view) + sb - 1

	// A new scene revision with an empty clip: no quad, path or sprite would be recorded.
	in_.scene_revision = 2
	in_.clip = metal.Rect{0, 0, 0, 0}
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Limit)
	testing.expect(t, rig.view.current == cur)
	testing.expect(t, rig.view.scene == scene)

	// With room for both it publishes an empty frame.
	rig.view.limits.retained_bytes = DEFAULT_LIMITS.retained_bytes
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
	testing.expect_value(t, len(rig.view.current.draws), 0)
	testing.expect_value(t, len(rig.view.current.quads), 0)
}

// ---------------------------------------------------------------------------------------
// Nonfinite previews are rejected before evaluation, even for pathless shapes.
// ---------------------------------------------------------------------------------------

@(test)
nonfinite_previews_are_rejected_atomically :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(&rig)
	fx: Pixel_Fixture
	pixel_fixture(&fx, false, "")
	in_ := fixture_input(&fx.doc, &fx.cat, &fx.side, 10000, 1, 1)
	if !testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None) {return}
	cur := rig.view.current
	gens := rig.view.generation

	nan := math.nan_f64()
	inf := math.inf_f64(1)
	bad_els: [5]Preview_Element
	for i in 0 ..< 5 {
		el := dg.Element {
			id    = "p",
			shape = "no-such-shape", // pathless: evaluation alone would never see the field
			x     = 10,
			y     = 10,
			w     = 20,
			h     = 20,
		}
		switch i {
		case 0:
			el.x = nan
		case 1:
			el.y = inf
		case 2:
			el.w = nan
		case 3:
			el.h = inf
		case 4:
			el.rot = nan
		}
		bad_els[i] = Preview_Element {
			id      = "p",
			element = el,
		}
	}
	for i in 0 ..< 5 {
		ov := Overlay {
			preview_elements = bad_els[i:i + 1],
		}
		in_.overlay = &ov
		in_.overlay_revision = u64(1 + i)
		testing.expectf(t, view_prepare(&rig.view, &in_) == .Bad_Input, "preview field %d", i)
		testing.expect(t, rig.view.current == cur)
		testing.expect_value(t, rig.view.generation, gens)
	}
	mq := Overlay {
		marquee_world = dg.World_Rect{0, 0, nan, 10},
	}
	in_.overlay = &mq
	in_.overlay_revision = 20
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Bad_Input)
	pc := Overlay {
		preview_connector = Preview_Connector{from = {0, 0}, to = {inf, 5}, routing = .Orthogonal},
	}
	in_.overlay = &pc
	in_.overlay_revision = 21
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.Bad_Input)
	testing.expect(t, rig.view.current == cur)

	// A finite preview of the same shape is still accepted.
	good := Preview_Element {
		id = "p",
		element = dg.Element{id = "p", shape = "no-such-shape", x = 10, y = 10, w = 20, h = 20},
	}
	goods := [1]Preview_Element{good}
	ov := Overlay {
		preview_elements = goods[:],
	}
	in_.overlay = &ov
	in_.overlay_revision = 22
	testing.expect_value(t, view_prepare(&rig.view, &in_), Error.None)
}
