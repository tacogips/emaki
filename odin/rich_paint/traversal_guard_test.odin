#+build darwin
#+test
package rich_paint

import "core:testing"

@(test)
traversal_refuses_reentrant_mutation :: proc(t: ^testing.T) {
	p := Painter{ready = true, traversing = true}
	_, begin_err := begin_frame(&p, nil, nil, nil, {})
	testing.expect_value(t, begin_err, Error.Busy)
	_, prepare_err := prepare_panel(&p, {}, {}, nil)
	testing.expect_value(t, prepare_err, Error.Busy)
	testing.expect_value(t, encode_panel(&p, {}, nil), Error.Busy)
	_, submit_err := submit(&p, {})
	testing.expect_value(t, submit_err, Error.Busy)
	testing.expect_value(t, abort(&p, {}), Error.Busy)
	testing.expect_value(t, complete(&p, {}), Error.Busy)
	testing.expect_value(t, painter_destroy(&p), Error.Pinned)
	testing.expect_value(t, painter_trim(&p), 0)
	_, _, place_err := atlas_place(&p, 1, 1)
	testing.expect_value(t, place_err, Error.Busy)
	testing.expect_value(t, atlas_write(&p, 0, {}, nil), Error.Busy)
	testing.expect(t, p.ready && p.traversing)
}

@(test)
hold_refuses_painter_mutation :: proc(t: ^testing.T) {
	kinds := [2]Painter_Hold_Kind{.Uncertain, .Quarantine}
	for kind in kinds {
		p := Painter{ready = true, hold = {kind = kind, owner = 7, serial = 11}}
		_, begin_err := begin_frame(&p, nil, nil, nil, {})
		testing.expect_value(t, begin_err, Error.Busy)
		_, prepare_err := prepare_panel(&p, {}, {}, nil)
		testing.expect_value(t, prepare_err, Error.Busy)
		testing.expect_value(t, encode_panel(&p, {}, nil), Error.Busy)
		_, submit_err := submit(&p, {})
		testing.expect_value(t, submit_err, Error.Busy)
		testing.expect_value(t, abort(&p, {}), Error.Busy)
		testing.expect_value(t, complete(&p, {}), Error.Busy)
		testing.expect_value(t, painter_destroy(&p), Error.Pinned)
		testing.expect_value(t, painter_trim(&p), 0)
		_, _, place_err := atlas_place(&p, 1, 1)
		testing.expect_value(t, place_err, Error.Busy)
		testing.expect_value(t, atlas_write(&p, 0, {}, nil), Error.Busy)
		testing.expect(t, p.ready && p.hold.kind == kind && p.hold.owner == 7 && p.hold.serial == 11)
	}
}

@(test)
traversal_rejected_preflight_does_not_latch :: proc(t: ^testing.T) {
	p := Painter{ready = true}
	testing.expect_value(t, encode_panel(&p, {}, nil), Error.Bad_Input)
	testing.expect(t, !p.traversing)
	_, err := begin_frame(&p, nil, nil, nil, {})
	testing.expect_value(t, err, Error.Bad_Input)
}
