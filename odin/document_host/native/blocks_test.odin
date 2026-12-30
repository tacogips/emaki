#+build darwin
#+test
package document_host_native

// Block_Owner on a real Surface with headless Gekko offscreen targets. Expected
// pixels come from the hand-authored 2x1 PNG (left red, right blue) and the Host's
// published slot geometry, not from the owner's own bookkeeping.

import "base:runtime"
import "core:testing"
import NS "core:sys/darwin/Foundation"

import host ".."
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import rf "../../../vendor/gekko/gputest/frame"
import rich "../../rich"
import rp "../../rich_paint"
import f "../../page_images/fixtures"
import vb "../../viewer_blocks"

BODY :: "a￼b￼c￼d"

Owner_Fixture :: struct {
	fixture: gt.Fixture,
	tp:      text.Painter,
	h:       host.Host,
	s:       Surface,
	o:       Block_Owner,
	started: int,
}

bind_blocks :: proc(t: ^testing.T, h: ^host.Host, good_src: string) -> bool {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	items := []rich.Rich_Element {
		{id = 7, pos = 1, display = .Block, media = rich.Image{src = good_src}, metrics = {width = 40, height = 20}},
		{id = 9, pos = 5, display = .Block, media = rich.Image{src = "absent"}, metrics = {width = 30, height = 20}},
		{id = 11, pos = 9, display = .Block, media = rich.Image{src = "corrupt"}, metrics = {width = 30, height = 20}},
	}
	if !testing.expect_value(t, rich.store_restore(&store, BODY, nil, nil, items), rich.Error.None) {
		return false
	}
	return testing.expect_value(t, host.bind(h, dv.Rich_Source{text = BODY, store = &store}).err, host.Error.None)
}

owner_fixture_open :: proc(t: ^testing.T, x: ^Owner_Fixture) -> bool {
	if !testing.expect_value(t, host.host_init(&x.h), host.Error.None) {
		return false
	}
	x.started = 1
	if !testing.expect_value(t, gt.init(&x.fixture), gt.Status.Ok) {
		return false
	}
	x.started = 2
	if e := text.painter_init(&x.tp, gt.renderer(&x.fixture)); !testing.expectf(t, e == .None, "text.painter_init: %v", e) {
		return false
	}
	x.started = 3
	if !bind_blocks(t, &x.h, "good") {
		return false
	}
	if !testing.expect_value(t, surface_init(&x.s, &x.h), Error.None) {
		return false
	}
	x.started = 4
	if !testing.expect_value(t, surface_attach(&x.s, gt.renderer(&x.fixture), &x.tp), Error.None) {
		return false
	}
	if !testing.expect_value(t, surface_resize(&x.s, 100, 140, 1), Error.None) {
		return false
	}
	surface_set_fit(&x.s, true)
	if !testing.expect_value(t, owner_init(&x.o, &x.s), Error.None) {
		return false
	}
	x.started = 5
	return true
}

owner_fixture_close :: proc(t: ^testing.T, x: ^Owner_Fixture) {
	if x.started >= 5 {
		testing.expect_value(t, owner_close(&x.o), Error.None)
	}
	if x.started >= 4 {
		testing.expect_value(t, surface_destroy(&x.s), Error.None)
	}
	if x.started >= 3 {
		text.painter_destroy(&x.tp)
	}
	if x.started >= 2 {
		testing.expect_value(t, gt.destroy(&x.fixture), gt.Status.Ok)
	}
	if x.started >= 1 {
		host.host_destroy(&x.h)
	}
}

two_by_one_png :: proc() -> []u8 {
	pixels := [8]u8{255, 0, 0, 255, 0, 0, 255, 255}
	return f.png(2, 1, 6, pixels[:])
}

add_standard_assets :: proc(t: ^testing.T, o: ^Block_Owner) -> bool {
	png := two_by_one_png()
	defer delete(png)
	garbage := [?]u8{1, 2, 3, 4, 5, 6, 7, 8}
	return testing.expect_value(t, owner_add_image(o, "good", png), Error.None) &&
		testing.expect_value(t, owner_add_image(o, "corrupt", garbage[:]), Error.None)
}

// One owned frame: encode, stage, commit, submit, wait, settle, read back.
render_owned :: proc(t: ^testing.T, x: ^Owner_Fixture, scale: int, settle := true) -> (img: Image, seq: u64, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pixels := [2]int{100 * scale, 140 * scale}
	tr := new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(tr, &x.fixture, pixels), gt.Status.Ok) {
		return
	}
	defer rf.release(tr)
	clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
	dst := Target{gt.renderer(&x.fixture), tr.cmd, tr.pass, pixels, {100, 140}}
	encoded, err := owner_encode(&x.o, dst, clear, 1)
	if !testing.expectf(t, err == .None && encoded != 0, "owner_encode: %v seq=%d", err, encoded) {
		return
	}
	seq = encoded
	if !testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), gt.Status.Ok) ||
	   !testing.expect_value(t, gt.commit(&tr.work), gt.Status.Ok) {
		testing.expect_value(t, owner_abandoned(&x.o, seq), rp.Error.None)
		return
	}
	tr.submitted = true
	testing.expect_value(t, owner_submitted(&x.o, seq), rp.Error.None)
	if !testing.expect_value(t, gt.wait(&tr.work), gt.Status.Ok) {
		return
	}
	bytes, tst := rf.take_rgba(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, tst, gt.Status.Ok) || !testing.expect_value(t, len(bytes), pixels.x * pixels.y * 4) {
		return
	}
	if settle {
		testing.expect_value(t, owner_settle(&x.o, seq, .Completed), rp.Error.None)
	}
	return Image{w = pixels.x, h = pixels.y, px = bytes}, seq, true
}

prepare_owned :: proc(t: ^testing.T, x: ^Owner_Fixture) -> bool {
	if !testing.expect_value(t, owner_prepare(&x.o), Error.None) {
		return false
	}
	_, err := surface_prepare_published(&x.s)
	return testing.expect_value(t, err, Error.None)
}

slot_for :: proc(t: ^testing.T, h: ^host.Host, id: u64) -> (slot: host.Media_Slot, ok: bool) {
	slots, slots_ok := host.media_slots(h)
	if !testing.expect(t, slots_ok) {
		return
	}
	for s in slots {
		if s.id == id {
			return s, true
		}
	}
	testing.expectf(t, false, "no published slot for element %d", id)
	return
}

@(test)
owner_draws_real_png_and_declines_missing_and_corrupt :: proc(t: ^testing.T) {
	x := new(Owner_Fixture)
	defer free(x)
	defer owner_fixture_close(t, x)
	if !owner_fixture_open(t, x) || !add_standard_assets(t, &x.o) {
		return
	}
	testing.expect(t, x.s.providers.image != nil && x.s.providers.user == rawptr(&x.o), "provider installed by the first asset")
	if !prepare_owned(t, x) {
		return
	}
	good, good_ok := slot_for(t, &x.h, 7)
	absent, absent_ok := slot_for(t, &x.h, 9)
	corrupt, corrupt_ok := slot_for(t, &x.h, 11)
	if !good_ok || !absent_ok || !corrupt_ok {
		return
	}
	testing.expect(t, good.w == 40 && good.h == 20)
	for scale in ([2]int{1, 2}) {
		img, _, ok := render_owned(t, x, scale)
		if !ok {
			return
		}
		gy := int(good.y) + 10
		testing.expect(t, pixel_is(img, 4 * scale, gy * scale, {255, 0, 0}), "left half of the PNG is red")
		testing.expect(t, pixel_is(img, 36 * scale, gy * scale, {0, 0, 255}), "right half of the PNG is blue")
		testing.expect(t, is_clear(img, 60 * scale, gy * scale), "clear right of the image slot")
		testing.expect(t, pixel_is(img, 15 * scale, (int(absent.y) + 10) * scale, {255, 0, 255}), "missing key gets the placeholder")
		testing.expect(t, pixel_is(img, 15 * scale, (int(corrupt.y) + 10) * scale, {255, 0, 255}), "corrupt bytes get the placeholder")
	}
	stats := owner_stats(&x.o)
	testing.expect_value(t, stats.rebuilds, u64(1))
	testing.expect_value(t, stats.uploads, u64(1)) // one decode and upload for both scales
	testing.expect_value(t, stats.publications, u64(2))
	testing.expect_value(t, stats.draws, u64(2))
	testing.expect_value(t, stats.declines, u64(4))
	testing.expect_value(t, stats.failures, u64(0))
	testing.expect(t, lease_balanced(&x.o))
}

lease_balanced :: proc(o: ^Block_Owner) -> bool {
	return o.lease.pins == o.lease.releases && o.lease.phase == .Idle
}

@(test)
owner_rejects_implicit_keys_and_caps :: proc(t: ^testing.T) {
	x := new(Owner_Fixture)
	defer free(x)
	defer owner_fixture_close(t, x)
	if !owner_fixture_open(t, x) {
		return
	}
	png := two_by_one_png()
	defer delete(png)
	testing.expect_value(t, owner_add_image(&x.o, "", png), Error.Bad_Input)
	testing.expect_value(t, owner_add_image(&x.o, "k", nil), Error.Bad_Input)
	testing.expect_value(t, owner_add_image(&x.o, "good", png), Error.None)
	testing.expect_value(t, owner_add_image(&x.o, "good", png), Error.Bad_Input) // duplicate key
	// A key that looks like a path or URL is only an opaque key. Nothing is opened for it.
	testing.expect_value(t, owner_add_image(&x.o, "/etc/hosts", png), Error.None)
	testing.expect_value(t, owner_add_image(&x.o, "https://example.invalid/a.png", png), Error.None)
	// A key as long as the whole retained key budget overflows it once other keys exist.
	long := make([]byte, vb.MAX_TEXT_BYTES)
	defer delete(long)
	for &c in long {
		c = 'k'
	}
	testing.expect_value(t, owner_add_image(&x.o, string(long), png), Error.Limit)
	testing.expect_value(t, owner_stats(&x.o).assets, 3)
	// The document asks for "good", "absent" and "corrupt". Only "good" is supplied and
	// decodes. The path-like and URL-like keys are never consulted or opened.
	if !prepare_owned(t, x) {
		return
	}
	testing.expect_value(t, owner_stats(&x.o).slots, 1)
	// Without the height scratch nothing is published, with and without media.
	expect_height_scratch_refused(t, x, media = false)
	expect_height_scratch_refused(t, x, media = true)
}

// Refuses only the allocations media_reserved makes.
Height_Refusal :: struct {
	backing: runtime.Allocator,
	refused: int,
}

height_refusal_proc :: proc(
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
	r := (^Height_Refusal)(data)
	if loc.procedure == "media_reserved" && (mode == .Alloc || mode == .Alloc_Non_Zeroed) {
		r.refused += 1
		return nil, .Out_Of_Memory
	}
	return r.backing.procedure(r.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

expect_height_scratch_refused :: proc(t: ^testing.T, x: ^Owner_Fixture, media: bool) {
	if media {
		if !bind_blocks(t, &x.h, "good") {
			return
		}
	} else if !testing.expect_value(t, host.bind(&x.h, dv.Text_Source{text = "one\ntwo\nthree"}).err, host.Error.None) {
		return
	}
	lines, ok := host.line_count(&x.h)
	testing.expect(t, ok && lines > 0)
	testing.expect_value(t, len(host.media_anchors(&x.h)) > 0, media)
	before, _ := surface_stats(&x.s)
	refusal := Height_Refusal{backing = context.temp_allocator}
	{
		context.temp_allocator = runtime.Allocator{procedure = height_refusal_proc, data = &refusal}
		reserved, reserved_ok := media_reserved(&x.s, lines)
		testing.expectf(t, reserved == nil && !reserved_ok, "media %v: heights accepted without scratch", media)
		_, err := surface_prepare_published(&x.s)
		testing.expectf(t, err == .Layout, "media %v: %v", media, err)
	}
	testing.expect_value(t, refusal.refused, 2)
	testing.expect(t, !x.s.prepared && !x.s.has_stamp && !x.s.layout.valid, "nothing was published")
	after, _ := surface_stats(&x.s)
	testing.expect_value(t, after.shaped_lines, before.shaped_lines)
	_, err := surface_prepare_published(&x.s)
	testing.expect_value(t, err, Error.None)
	reserved, reserved_ok := media_reserved(&x.s, lines)
	if !testing.expect(t, reserved_ok && len(reserved) == int(lines)) {
		return
	}
	total := 0.0
	for height in reserved {
		total += height
	}
	testing.expect_value(t, total > 0, media)
}

@(test)
owner_busy_close_stale_publication_and_cleanup :: proc(t: ^testing.T) {
	x := new(Owner_Fixture)
	defer free(x)
	defer owner_fixture_close(t, x)
	if !owner_fixture_open(t, x) || !add_standard_assets(t, &x.o) || !prepare_owned(t, x) {
		return
	}
	// A settled-late command: pinned until settlement, so everything refuses.
	_, seq, ok := render_owned(t, x, 1, settle = false)
	if !ok {
		return
	}
	testing.expect_value(t, x.o.lease.phase, vb.Phase.Submitted)
	png := two_by_one_png()
	defer delete(png)
	testing.expect_value(t, owner_prepare(&x.o), Error.Busy)
	testing.expect_value(t, owner_add_image(&x.o, "late", png), Error.Busy)
	testing.expect_value(t, owner_close(&x.o), Error.Busy)
	testing.expect(t, x.s.providers.image != nil, "busy close clears nothing")
	// The document changes while the command is pending: completion releases the pin
	// but is stale and must not publish.
	testing.expect(t, bind_blocks(t, &x.h, "good"))
	before := owner_stats(&x.o).publications
	testing.expect_value(t, owner_settle(&x.o, seq, .Completed), rp.Error.None)
	testing.expect_value(t, owner_stats(&x.o).publications, before)
	testing.expect_value(t, owner_settle(&x.o, seq, .Completed), rp.Error.Bad_Input) // repeated report
	testing.expect(t, lease_balanced(&x.o))
	// Replacement now succeeds, the new epoch rebuilds with a fresh generation.
	generation := x.o.lease.generation
	if !prepare_owned(t, x) {
		return
	}
	testing.expect(t, x.o.lease.generation == generation + 1)
	testing.expect_value(t, owner_stats(&x.o).rebuilds, u64(2))
	img, _, drew := render_owned(t, x, 1)
	if drew {
		good, _ := slot_for(t, &x.h, 7)
		testing.expect(t, pixel_is(img, 4, int(good.y) + 10, {255, 0, 0}), "replacement frame draws the new epoch")
	}
	// Abandonment before submission discards the pin without a publication.
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	tr := new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(tr, &x.fixture, {100, 140}), gt.Status.Ok) {
		return
	}
	defer rf.release(tr)
	clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
	dst := Target{gt.renderer(&x.fixture), tr.cmd, tr.pass, {100, 140}, {100, 140}}
	abandoned_seq, aerr := owner_encode(&x.o, dst, clear, 1)
	testing.expect(t, aerr == .None && abandoned_seq != 0)
	testing.expect_value(t, owner_abandoned(&x.o, abandoned_seq), rp.Error.None)
	testing.expect(t, lease_balanced(&x.o))
	published := owner_stats(&x.o).publications
	testing.expect_value(t, published, u64(1))
	// Close clears the provider pointers and is inert when repeated.
	testing.expect_value(t, owner_close(&x.o), Error.None)
	testing.expect(t, x.s.providers.image == nil && x.s.providers.user == nil)
	testing.expect_value(t, owner_close(&x.o), Error.None)
}

@(test)
owner_draw_failure_discards_the_command_and_retries :: proc(t: ^testing.T) {
	x := new(Owner_Fixture)
	defer free(x)
	defer owner_fixture_close(t, x)
	if !owner_fixture_open(t, x) || !add_standard_assets(t, &x.o) || !prepare_owned(t, x) {
		return
	}
	// White-box fault: a slot that rich_images does not own makes its draw return false.
	good_slot := x.o.slots[0].slot
	x.o.slots[0].slot = 99
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	tr := new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(tr, &x.fixture, {100, 140}), gt.Status.Ok) {
		return
	}
	defer rf.release(tr)
	clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
	dst := Target{gt.renderer(&x.fixture), tr.cmd, tr.pass, {100, 140}, {100, 140}}
	seq, err := owner_encode(&x.o, dst, clear, 1)
	testing.expect(t, seq == 0 && err == .Encode)
	testing.expect_value(t, x.s.draw.sequence, u64(0))
	testing.expect(t, lease_balanced(&x.o))
	testing.expect_value(t, owner_stats(&x.o).failures, u64(1))
	testing.expect_value(t, owner_stats(&x.o).publications, u64(0))
	// Healed: the same owner paints successfully and publishes once.
	x.o.slots[0].slot = good_slot
	img, _, ok := render_owned(t, x, 1)
	if ok {
		good, _ := slot_for(t, &x.h, 7)
		testing.expect(t, pixel_is(img, 4, int(good.y) + 10, {255, 0, 0}))
	}
	testing.expect_value(t, owner_stats(&x.o).publications, u64(1))
}

@(test)
owner_warm_paints_do_not_upload_again :: proc(t: ^testing.T) {
	x := new(Owner_Fixture)
	defer free(x)
	defer owner_fixture_close(t, x)
	if !owner_fixture_open(t, x) || !add_standard_assets(t, &x.o) || !prepare_owned(t, x) {
		return
	}
	for _ in 0 ..< 100 {
		if !testing.expect_value(t, owner_prepare(&x.o), Error.None) {
			return
		}
		_, _, ok := render_owned(t, x, 1)
		free_all(context.temp_allocator)
		if !ok {
			return
		}
	}
	stats := owner_stats(&x.o)
	testing.expect_value(t, stats.rebuilds, u64(1))
	testing.expect_value(t, stats.uploads, u64(1))
	testing.expect_value(t, stats.publications, u64(100))
	testing.expect(t, lease_balanced(&x.o))
	testing.expect_value(t, x.o.lease.pins, u64(100))
}

@(test)
owner_encode_refuses_assets_changed_after_prepare :: proc(t: ^testing.T) {
	x := new(Owner_Fixture)
	defer free(x)
	defer owner_fixture_close(t, x)
	if !owner_fixture_open(t, x) || !add_standard_assets(t, &x.o) || !prepare_owned(t, x) {
		return
	}
	png := two_by_one_png()
	defer delete(png)
	// A new asset changes the revision. Encoding before a fresh prepare must
	// refuse without taking a pin, so a stale slot table never draws.
	testing.expect_value(t, owner_add_image(&x.o, "extra", png), Error.None)
	pins := x.o.lease.pins
	_, err := owner_encode(&x.o, Target{}, gpu.Clear_Color{}, 1)
	testing.expect_value(t, err, Error.Layout)
	testing.expect_value(t, x.o.lease.pins, pins)
	testing.expect_value(t, x.o.lease.phase, vb.Phase.Idle)
	testing.expect(t, lease_balanced(&x.o))
	// Prepare rebuilds and the same frame then draws.
	if !prepare_owned(t, x) {
		return
	}
	_, _, drew := render_owned(t, x, 1)
	testing.expect(t, drew)
}

// The owner rejects duplicate element IDs defensively, but the real registry
// already refuses them at restore time, so the owner branch cannot be reached
// through public APIs. This pins the upstream guarantee the owner relies on.
@(test)
owner_relies_on_registry_rejecting_duplicate_ids :: proc(t: ^testing.T) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	items := []rich.Rich_Element {
		{id = 7, pos = 1, display = .Block, media = rich.Image{src = "good"}, metrics = {width = 40, height = 20}},
		{id = 7, pos = 5, display = .Block, media = rich.Image{src = "good"}, metrics = {width = 40, height = 20}},
	}
	testing.expect_value(t, rich.store_restore(&store, BODY, nil, nil, items), rich.Error.Invalid_Data)
}
