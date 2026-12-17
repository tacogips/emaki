#+build darwin
#+test
package rich_paint

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gpu "../../vendor/gekko/gpu"
import rl "../rich_layout"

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

Real_Trim_Host :: struct {
	p: ^Painter,
	trimmed: int,
	begin_err, prepare_err: Error,
	bytes_before, bytes_after: u64,
	entries_before, entries_after: int,
	releases_before, releases_after: u64,
}

// Fresh storage snapshot taken around every refusal below: cache
// bytes/entries and the index length come from a new
// painter_cache_bytes call, live pages and per-page shelf
// counts/cursors/next_y/regions are re-read from the live pages, and
// ledger pins are re-read per page. Comparing two snapshots therefore
// proves the refusal changed no storage, unlike re-asserting a value
// captured earlier inside a callback.
Guard_Snap :: struct {
	bytes, entries: u64,
	index_len, live_pages, shelves, regions: int,
	cursor_x, shelf_y, shelf_h, next_y: i32,
	pins: u32,
}

guard_snap :: proc(p: ^Painter) -> Guard_Snap {
	s: Guard_Snap
	b, e := painter_cache_bytes(p)
	s.bytes, s.entries = b, u64(e)
	s.index_len = len(p.index)
	s.live_pages = p.live_pages
	for pg in p.pages {
		s.shelves += len(pg.shelves)
		s.regions += pg.regions
		s.next_y += pg.next_y
		for sh in pg.shelves {
			s.cursor_x += sh.x
			s.shelf_y += sh.y
			s.shelf_h += sh.h
		}
	}
	for i in 0 ..< len(p.ledger.pins) {s.pins += ledger_pins(&p.ledger, u32(i))}
	return s
}

guard_expect_unchanged :: proc(t: ^testing.T, p: ^Painter, before: Guard_Snap) {
	after := guard_snap(p)
	testing.expect_value(t, after.bytes, before.bytes)
	testing.expect_value(t, after.entries, before.entries)
	testing.expect_value(t, after.index_len, before.index_len)
	testing.expect_value(t, after.live_pages, before.live_pages)
	testing.expect_value(t, after.shelves, before.shelves)
	testing.expect_value(t, after.cursor_x, before.cursor_x)
	testing.expect_value(t, after.shelf_y, before.shelf_y)
	testing.expect_value(t, after.shelf_h, before.shelf_h)
	testing.expect_value(t, after.next_y, before.next_y)
	testing.expect_value(t, after.regions, before.regions)
	testing.expect_value(t, after.pins, before.pins)
}

real_trim_draw :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^Media_Request) -> bool {
	h := (^Real_Trim_Host)(user)
	h.trimmed = painter_trim(h.p)
	_, h.begin_err = begin_frame(h.p, nil, nil, nil, {})
	_, h.prepare_err = prepare_panel(h.p, {}, {}, nil)
	h.bytes_after, h.entries_after = painter_cache_bytes(h.p)
	h.releases_after = painter_stats(h.p).page_releases
	return enc != nil && req != nil
}

// A real painter with cached atlas pages: reentering painter_trim (and
// begin/prepare) from a provider callback during traversal releases and
// changes nothing. An Uncertain hold then refuses second-frame writes
// until release_discarded thaws it, and an injected transfer failure
// (frame poisoned between freeze and transfer) lands in Quarantine
// until release_terminal thaws it. Page/cache storage is compared
// before and after every refusal.
@(test)
real_painter_trim_reentry_and_quarantine_thaw :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	l: Layout
	if !layout_init(t, &l) {return}
	defer layout_destroy(&l)
	view, built := layout_build(t, &l, "warm warm warm", 0, 200, 40)
	if !built {return}
	logical := [2]f64{200, 40}
	params := default_params(view, logical)
	if _, ok := render(t, &r, logical, 1, []Panel_Case{{view, params}}); !ok {return}
	p := &r.painter
	bytes0, entries0 := painter_cache_bytes(p)
	testing.expect(t, bytes0 > 0 && entries0 > 0 && p.live_pages >= 1)
	media := []rl.Media{{77, rl.IRect{0, 0, 50, 20}}}
	view.raw_media, view.media = media, media

	// Reentry from a provider callback during ordinary traversal.
	h := Real_Trim_Host{p=p}
	h.bytes_before, h.entries_before = bytes0, entries0
	h.releases_before = painter_stats(p).page_releases
	of, ok := open_frame(t, &r, logical, 1)
	if !ok {return}
	defer close_frame(&r, of)
	marked := params
	marked.media = {&h, real_trim_draw}
	handle, perr := prepare_panel(p, of.frame, view, &marked)
	if !testing.expect_value(t, perr, Error.None) {return}
	enc := open_target(of.tr)
	testing.expect_value(t, encode_panel(p, handle, enc), Error.None)
	end_target(of.tr)
	testing.expect_value(t, h.trimmed, 0)
	testing.expect_value(t, h.begin_err, Error.Busy)
	testing.expect_value(t, h.prepare_err, Error.Busy)
	testing.expect_value(t, h.bytes_after, h.bytes_before)
	testing.expect_value(t, h.entries_after, h.entries_before)
	testing.expect_value(t, h.releases_after, h.releases_before)

	// Uncertain hold: open a REAL second frame before freeze_frame,
	// tag the first frame as a scoped admission would, freeze, then
	// every second-frame mutation is refused with storage intact
	// (fresh snapshot around each refusal).
	of_b, ok_b := open_frame(t, &r, logical, 1)
	if !ok_b {return}
	defer close_frame(&r, of_b)
	fr := frame_rec(p, of.frame.slot)
	key := Frame_Binding{of.frame, 77, 1, uintptr(of.tr.cmd)}
	fr.binding = key
	if !testing.expect_value(t, freeze_frame(p, key), Error.None) {return}
	testing.expect(t, p.hold.kind == .Uncertain)
	snap_u := guard_snap(p)
	testing.expect_value(t, painter_trim(p), 0)
	guard_expect_unchanged(t, p, snap_u)
	_, prepare_err_u := prepare_panel(p, of_b.frame, view, &params)
	testing.expect_value(t, prepare_err_u, Error.Busy)
	guard_expect_unchanged(t, p, snap_u)
	_, begin_err := begin_frame(p, nil, nil, nil, {})
	testing.expect_value(t, begin_err, Error.Busy)
	guard_expect_unchanged(t, p, snap_u)
	_, _, place_err := atlas_place(p, 1, 1)
	testing.expect_value(t, place_err, Error.Busy)
	guard_expect_unchanged(t, p, snap_u)
	release_discarded_err := release_discarded(p, key)
	testing.expect_value(t, release_discarded_err, Error.None)
	testing.expect(t, p.hold.kind == .None)
	thawed := painter_trim(p)
	testing.expect(t, thawed >= 1)
	bytes1, _ := painter_cache_bytes(p)
	testing.expect(t, bytes1 < bytes0)

	// Quarantine: poison the frame phase between freeze and transfer
	// (in-package injection of the ledger_submit failure), then only
	// release_terminal may thaw.
	of2, ok2 := open_frame(t, &r, logical, 1)
	if !ok2 {return}
	defer close_frame(&r, of2)
	handle2, perr2 := prepare_panel(p, of2.frame, view, &params)
	if !testing.expect_value(t, perr2, Error.None) {return}
	enc2 := open_target(of2.tr)
	testing.expect_value(t, encode_panel(p, handle2, enc2), Error.None)
	end_target(of2.tr)
	// A REAL second frame opened before freeze_frame, refused under
	// Quarantine exactly as under Uncertain above.
	of_c, ok_c := open_frame(t, &r, logical, 1)
	if !ok_c {return}
	defer close_frame(&r, of_c)
	fr2 := frame_rec(p, of2.frame.slot)
	key2 := Frame_Binding{of2.frame, 77, 2, uintptr(of2.tr.cmd)}
	fr2.binding = key2
	if !testing.expect_value(t, freeze_frame(p, key2), Error.None) {return}
	lf2, _ := ledger_frame(&p.ledger, of2.frame)
	lf2.phase = .Poisoned
	testing.expect(t, transfer_frozen(p, key2) != .None)
	testing.expect(t, p.hold.kind == .Quarantine)
	snap_q := guard_snap(p)
	testing.expect_value(t, painter_trim(p), 0)
	guard_expect_unchanged(t, p, snap_q)
	_, prepare_err_q := prepare_panel(p, of_c.frame, view, &params)
	testing.expect_value(t, prepare_err_q, Error.Busy)
	guard_expect_unchanged(t, p, snap_q)
	_, begin_err2 := begin_frame(p, nil, nil, nil, {})
	testing.expect_value(t, begin_err2, Error.Busy)
	guard_expect_unchanged(t, p, snap_q)
	testing.expect_value(t, release_discarded(p, key2), Error.Wrong_Phase)
	guard_expect_unchanged(t, p, snap_q)
	testing.expect_value(t, release_terminal(p, key2), Error.None)
	testing.expect(t, p.hold.kind == .None)
	testing.expect_value(t, complete_owned(p, key2), Error.Stale)
}
