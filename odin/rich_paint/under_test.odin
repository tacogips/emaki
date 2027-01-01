#+build darwin
#+test
package rich_paint

import "core:slice"
import "core:testing"
import rl "../rich_layout"

@(test)
extra_backgrounds_match_appended_view_and_refresh_each_frame :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	logical := [2]f64{80, 60}
	bgs := [?]rl.Background {
		{{1, 2, 16, 12}, {1, 0, 0, 1}},
		{{2, 3, 14, 14}, {0, 1, 0, 0.5}},
		{{3, 4, 12, 14}, {0, 0, 1, 0.5}},
	}
	extra := [?]rl.Background{{{2, 3, 14, 14}, {0, 1, 1, 0.5}}}
	view := synthetic_view({0, 0, 80, 60}, nil, bgs[:1])
	params := default_params(view, logical)
	params.origin = {1.25, 2.5}

	first, ok := open_frame(t, &rig, logical, 2)
	if !ok {return}
	defer close_frame(&rig, first)
	params.meta.under = bgs[1:]
	_, e := prepare_panel(&rig.painter, first.frame, view, &params)
	if !testing.expect_value(t, e, Error.None) {return}

	second, ok2 := open_frame(t, &rig, logical, 2)
	if !ok2 {return}
	defer close_frame(&rig, second)
	params.meta.under = extra[:]
	_, e = prepare_panel(&rig.painter, second.frame, view, &params)
	if !testing.expect_value(t, e, Error.None) {return}

	reference, ok3 := open_frame(t, &rig, logical, 2)
	if !ok3 {return}
	defer close_frame(&rig, reference)
	params.meta.under = nil
	view.backgrounds = bgs[:]
	_, e = prepare_panel(&rig.painter, reference.frame, view, &params)
	if !testing.expect_value(t, e, Error.None) {return}

	a, b, want := frame_slabs(&rig, first), frame_slabs(&rig, second), frame_slabs(&rig, reference)
	testing.expect_value(t, len(a.quads), 3)
	testing.expect_value(t, len(b.quads), 2)
	testing.expect(t, slice.equal(a.quads[:], want.quads[:]), "extra quads follow the published quads")
	testing.expect(t, !slice.equal(a.quads[:], b.quads[:]), "same view keys use this frame's extras")
}
