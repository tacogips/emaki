#+build darwin
#+test
package document_host_contracts

// Canvas and custom provider results through the public Surface media entry.
// No GPU is needed because every checked path settles before an encoder is used.
import "core:testing"
import host "../../odin/document_host"
import native "../../odin/document_host/native"
import dv "../../odin/document_view"
import rich "../../odin/rich"
import rp "../../odin/rich_paint"
import gpu "../../vendor/gekko/gpu"

Result_Rec :: struct {
	canvas_calls: int,
	custom_calls: int,
	canvas_ret:   native.Provider_Result,
	custom_ret:   native.Provider_Result,
	last_id:      u64,
	last_from:    uint,
	last_to:      uint,
}

result_canvas :: proc(user: rawptr, request: ^native.Block_Request, canvas: rich.Canvas) -> native.Provider_Result {
	_ = canvas
	rec := (^Result_Rec)(user)
	rec.canvas_calls += 1
	rec.last_id, rec.last_from, rec.last_to = request.id, request.marker_from, request.marker_to
	return rec.canvas_ret
}

result_custom :: proc(user: rawptr, request: ^native.Block_Request, custom: rich.Custom) -> native.Provider_Result {
	_ = custom
	rec := (^Result_Rec)(user)
	rec.custom_calls += 1
	rec.last_id, rec.last_from, rec.last_to = request.id, request.marker_from, request.marker_to
	return rec.custom_ret
}

result_media_draw :: proc(id: u64, slot: gpu.Rect) -> rp.Media_Draw {
	return rp.Media_Draw{request = rp.Media_Request{id = id, slot = slot, clip = slot, logical = {100, 60}, pixels = {100, 60}, scale = {1, 1}}}
}

@(test)
surface_canvas_and_custom_dispatch_and_provider_results :: proc(t: ^testing.T) {
	// Real Host and the Surface adapter entry, no GPU. An unselected Drawn
	// result settles without an encoder. Unsupported counts a fallback and
	// then fails closed because the placeholder has no encoder. Failed poisons
	// without a fallback. A stale epoch never reaches a provider.
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	body := "a￼b￼c￼d"
	store: rich.Rich_Store
	rich.store_init(&store)
	items := []rich.Rich_Element{
		{id = 5, pos = 1, display = .Block, media = rich.Canvas{}, metrics = {width = 30, height = 20}},
		{id = 6, pos = 5, display = .Block, media = rich.Custom{}, metrics = {width = 30, height = 20}},
		{id = 7, pos = 9, display = .Block, media = rich.Image{src = "i"}, metrics = {width = 30, height = 20}},
	}
	testing.expect_value(t, rich.store_restore(&store, body, nil, nil, items), rich.Error.None)
	testing.expect_value(t, host.bind(&h, dv.Rich_Source{text = body, store = &store}).err, host.Error.None)
	rich.store_destroy(&store)
	// Select only the leading "a" so no media marker is selected.
	testing.expect_value(t, host.set_selection16(&h, {location = 0, length = 1}, false).err, host.Error.None)
	snap, snap_ok := host.snapshot(&h)
	if !testing.expect(t, snap_ok) {
		return
	}

	rec: Result_Rec
	s: native.Surface
	s.host = &h
	s.providers = native.Providers{user = &rec, canvas = result_canvas, custom = result_custom}
	s.media_ctx.surface = &s
	s.prepared_epoch = snap.source_epoch
	probe: rp.Media_Proc = native.surface_media_draw
	slot := gpu.Rect{0, 0, 30, 20}
	canvas_draw := result_media_draw(5, slot)
	custom_draw := result_media_draw(6, slot)
	image_draw := result_media_draw(7, slot)

	rec.canvas_ret, rec.custom_ret = .Drawn, .Drawn
	testing.expect(t, probe(rawptr(&s.media_ctx), nil, &canvas_draw), "unselected canvas Drawn settles")
	testing.expect_value(t, rec.last_id, u64(5))
	testing.expect(t, rec.last_from == 1 && rec.last_to == 4)
	testing.expect(t, probe(rawptr(&s.media_ctx), nil, &custom_draw), "unselected custom Drawn settles")
	testing.expect_value(t, rec.canvas_calls, 1)
	testing.expect_value(t, rec.custom_calls, 1)
	testing.expect_value(t, rec.last_id, u64(6))
	testing.expect(t, rec.last_from == 5 && rec.last_to == 8, "custom marker bytes come from the element position")
	testing.expect_value(t, s.provider_fallbacks, u64(0))

	rec.canvas_ret, rec.custom_ret = .Unsupported, .Unsupported
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &canvas_draw), "Unsupported placeholder fails closed without an encoder")
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &custom_draw))
	testing.expect_value(t, rec.canvas_calls, 2)
	testing.expect_value(t, rec.custom_calls, 2)
	testing.expect_value(t, s.provider_fallbacks, u64(2))

	rec.canvas_ret, rec.custom_ret = .Failed, .Failed
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &canvas_draw), "Failed poisons the frame")
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &custom_draw))
	testing.expect_value(t, rec.canvas_calls, 3)
	testing.expect_value(t, rec.custom_calls, 3)
	testing.expect_value(t, s.provider_fallbacks, u64(2))

	// Recovery: the same Surface draws again once the providers heal.
	rec.canvas_ret, rec.custom_ret = .Drawn, .Drawn
	testing.expect(t, probe(rawptr(&s.media_ctx), nil, &canvas_draw) && probe(rawptr(&s.media_ctx), nil, &custom_draw))
	testing.expect_value(t, rec.canvas_calls, 4)
	testing.expect_value(t, rec.custom_calls, 4)

	// An image element with no image proc takes the placeholder path and
	// never calls the canvas or custom procs.
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &image_draw))
	testing.expect_value(t, rec.canvas_calls, 4)
	testing.expect_value(t, rec.custom_calls, 4)
	testing.expect_value(t, s.provider_fallbacks, u64(3))

	// A stale epoch fails closed before any provider call.
	s.prepared_epoch = snap.source_epoch + 1
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &canvas_draw))
	testing.expect_value(t, rec.canvas_calls, 4)
}
