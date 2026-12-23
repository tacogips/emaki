#+build darwin
#+test
package viewer_blocks_consumer

// An importing consumer sees only the public surface. These checks cover the
// old provider API, the owner's refusal of unusable inputs and the public lease
// decisions. Pixels and resource ownership are covered in document_host/native.

import "core:testing"

import host "../../odin/document_host"
import native "../../odin/document_host/native"
import dv "../../odin/document_view"
import vb "../../odin/viewer_blocks"
import rich "../../odin/rich"
import rp "../../odin/rich_paint"
import gpu "../../vendor/gekko/gpu"

legacy_image :: proc(user: rawptr, request: ^native.Block_Request, image: rich.Image) -> native.Provider_Result {
	return .Unsupported
}

@(test)
legacy_provider_api_is_unchanged :: proc(t: ^testing.T) {
	// The four callbacks plus user pointer remain the whole Providers value.
	p := native.Providers{user = nil, image = legacy_image}
	testing.expect(t, p.image != nil && p.video == nil && p.canvas == nil && p.custom == nil)
	testing.expect_value(t, native.provider_action_for(p, rich.Rich_Element{id = 1, media = rich.Image{src = "x"}}), native.provider_action.Call_Image)
	testing.expect_value(t, native.provider_action_for(p, rich.Rich_Element{id = 2, media = rich.Video{}}), native.provider_action.Placeholder)
	testing.expect_value(t, native.Provider_Result.Unsupported, native.Provider_Result(0))
}

@(test)
owner_refuses_unusable_inputs :: proc(t: ^testing.T) {
	o: native.Block_Owner
	testing.expect_value(t, native.owner_init(nil, nil), native.Error.Bad_Input)
	testing.expect_value(t, native.owner_init(&o, nil), native.Error.Bad_Input)
	s: native.Surface // not initialized: no host
	testing.expect_value(t, native.owner_init(&o, &s), native.Error.Bad_Input)
	testing.expect_value(t, native.owner_add_image(&o, "k", []byte{1}), native.Error.Bad_Input)
	testing.expect_value(t, native.owner_prepare(&o), native.Error.Layout)
	testing.expect_value(t, native.owner_close(&o), native.Error.None)
	testing.expect_value(t, native.owner_close(nil), native.Error.None)
	testing.expect_value(t, native.owner_stats(&o), native.Owner_Stats{})
}

@(test)
public_lease_decisions_for_a_consumer :: proc(t: ^testing.T) {
	l: vb.Lease
	testing.expect_value(t, vb.lease_bind(&l, 1), vb.Status.None)
	serial, status := vb.lease_pin(&l)
	testing.expect(t, serial == 1 && status == .None)
	testing.expect_value(t, vb.lease_close(&l), vb.Status.Busy)
	testing.expect_value(t, vb.lease_submit(&l, serial), vb.Status.None)
	vb.lease_observe(&l, 2) // the document changed under the command
	publish, _ := vb.lease_terminal(&l, serial, true)
	testing.expect(t, !publish && vb.lease_invariants(l))
	testing.expect_value(t, vb.outcome_for(.Missing), vb.Outcome.Decline)
	testing.expect_value(t, vb.outcome_for(.Draw_Error), vb.Outcome.Fail)
	testing.expect(t, vb.admit_raster(2048, 2048, 0) && !vb.admit_raster(2049, 1, 0))
}

// A replacement builds a new owner whose Host restarts its epoch numbering. The
// old command can neither publish through the new lease nor after its own change.
@(test)
replaced_owner_cannot_publish_through_a_reused_epoch :: proc(t: ^testing.T) {
	old, next: vb.Lease
	testing.expect_value(t, vb.lease_bind(&old, 1), vb.Status.None)
	serial, _ := vb.lease_pin(&old)
	testing.expect_value(t, vb.lease_submit(&old, serial), vb.Status.None)
	testing.expect_value(t, vb.lease_bind(&next, 1), vb.Status.None)
	publish, status := vb.lease_terminal(&next, serial, true)
	testing.expect(t, !publish && status == .Rejected)
	vb.lease_observe(&old, 2)
	publish, status = vb.lease_terminal(&old, serial, true)
	testing.expect(t, !publish && status == .None)
	testing.expect_value(t, vb.lease_close(&old), vb.Status.None)
	testing.expect(t, vb.lease_invariants(old) && vb.lease_invariants(next))
}

// The routes below go through the Surface media entry without a GPU. A provider
// that answers Drawn for an unselected element needs no encoder.
Route_Rec :: struct {
	surface:      ^native.Surface,
	draw:         ^rp.Media_Draw, // the draw handed to the Surface adapter
	ret:          native.Provider_Result,
	video_calls:  int,
	custom_calls: int,
	seen_target:  ^gpu.Texture,
	saw_draw:     bool,
}

route_record :: proc(rec: ^Route_Rec, request: ^native.Block_Request) -> native.Provider_Result {
	rec.seen_target = request.target
	rec.saw_draw = rec.surface.media_ctx.draw == rec.draw
	return rec.ret
}

route_video :: proc(user: rawptr, request: ^native.Block_Request, video: rich.Video) -> native.Provider_Result {
	rec := (^Route_Rec)(user)
	rec.video_calls += 1
	return route_record(rec, request)
}

route_custom :: proc(user: rawptr, request: ^native.Block_Request, custom: rich.Custom) -> native.Provider_Result {
	rec := (^Route_Rec)(user)
	rec.custom_calls += 1
	return route_record(rec, request)
}

// Elements 1 (image), 2 (video) and 3 (custom), with only the leading "a" selected.
bind_routes :: proc(t: ^testing.T, h: ^host.Host) -> (epoch: u64, ok: bool) {
	body := "a￼b￼c￼d"
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	items := []rich.Rich_Element{
		{id = 1, pos = 1, display = .Block, media = rich.Image{src = "i"}, metrics = {width = 30, height = 20}},
		{id = 2, pos = 5, display = .Block, media = rich.Video{src = "v"}, metrics = {width = 30, height = 20}},
		{id = 3, pos = 9, display = .Block, media = rich.Custom{kind = "pdf-page"}, metrics = {width = 30, height = 20}},
	}
	testing.expect_value(t, rich.store_restore(&store, body, nil, nil, items), rich.Error.None) or_return
	testing.expect_value(t, host.bind(h, dv.Rich_Source{text = body, store = &store}).err, host.Error.None) or_return
	testing.expect_value(t, host.set_selection16(h, {location = 0, length = 1}, false).err, host.Error.None) or_return
	snap, snap_ok := host.snapshot(h)
	testing.expect(t, snap_ok) or_return
	return snap.source_epoch, true
}

route_draw :: proc(id: u64, target: ^gpu.Texture) -> rp.Media_Draw {
	slot := gpu.Rect{0, 0, 30, 20}
	return rp.Media_Draw{
		request = rp.Media_Request{id = id, slot = slot, clip = slot, logical = {100, 60}, pixels = {100, 60}, scale = {1, 1}},
		target = target,
	}
}

@(test)
surface_routes_borrow_target_and_restore_the_outer_draw :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	epoch, bound := bind_routes(t, &h)
	if !bound {
		return
	}
	rec: Route_Rec
	s: native.Surface
	providers := native.Providers{user = &rec, video = route_video, custom = route_custom}
	if !testing.expect_value(t, native.surface_init(&s, &h, providers), native.Error.None) {
		return
	}
	defer testing.expect_value(t, native.surface_destroy(&s), native.Error.None)
	rec.surface = &s
	s.prepared_epoch = epoch

	// Identity only: the adapter passes the texture through and never reads it.
	token: u8
	target := (^gpu.Texture)(&token)
	outer: rp.Media_Draw
	s.media_ctx.draw = &outer
	probe: rp.Media_Proc = native.surface_media_draw
	results := [3]native.Provider_Result{.Drawn, .Failed, .Unsupported}
	for id in ([]u64{2, 3}) {
		draw := route_draw(id, target)
		rec.draw = &draw
		for ret in results {
			rec.ret, rec.seen_target, rec.saw_draw = ret, nil, false
			// Unsupported needs a placeholder, which fails closed without an encoder.
			testing.expect_value(t, probe(rawptr(&s.media_ctx), nil, &draw), ret == .Drawn)
			testing.expect(t, rec.seen_target == target && rec.saw_draw, "the provider sees this call's draw and target")
			testing.expect(t, s.media_ctx.draw == &outer, "every return restores the outer draw")
		}
	}
	testing.expect(t, rec.video_calls == 3 && rec.custom_calls == 3)

	stale := route_draw(2, target)
	s.prepared_epoch = epoch + 1
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &stale))
	testing.expect(t, s.media_ctx.draw == &outer)
	testing.expect_value(t, rec.video_calls, 3)
}

@(test)
owner_never_takes_over_another_providers_slot :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	if _, bound := bind_routes(t, &h); !bound {
		return
	}
	rec: Route_Rec
	// A PDF-style owner of the shared user pointer, then a caller image provider.
	others := [2]native.Providers{
		{user = &rec, custom = route_custom},
		{image = legacy_image},
	}
	for providers in others {
		s: native.Surface
		if !testing.expect_value(t, native.surface_init(&s, &h, providers), native.Error.None) {
			return
		}
		o: native.Block_Owner
		testing.expect_value(t, native.owner_init(&o, &s), native.Error.None)
		testing.expect_value(t, native.owner_add_image(&o, "i", []byte{1}), native.Error.Bad_Input)
		testing.expect_value(t, native.owner_stats(&o).assets, 0)
		testing.expect(t, s.providers == providers, "a refusal changes nothing")
		testing.expect_value(t, native.owner_close(&o), native.Error.None)
		testing.expect(t, s.providers == providers, "close clears only its own pointers")
		testing.expect_value(t, native.surface_destroy(&s), native.Error.None)
	}
}

@(test)
owner_route_declines_without_a_pin_and_detaches_on_close :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	epoch, bound := bind_routes(t, &h)
	if !bound {
		return
	}
	s: native.Surface
	if !testing.expect_value(t, native.surface_init(&s, &h), native.Error.None) {
		return
	}
	defer testing.expect_value(t, native.surface_destroy(&s), native.Error.None)
	s.prepared_epoch = epoch
	o: native.Block_Owner
	testing.expect_value(t, native.owner_init(&o, &s), native.Error.None)
	testing.expect_value(t, native.owner_add_image(&o, "i", []byte{1}), native.Error.None)

	probe: rp.Media_Proc = native.surface_media_draw
	draw := route_draw(1, nil)
	// No command holds a pin, so the owner declines and draws nothing itself.
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &draw))
	testing.expect_value(t, native.owner_stats(&o).declines, u64(1))
	testing.expect_value(t, native.owner_stats(&o).draws, u64(0))
	testing.expect_value(t, s.provider_fallbacks, u64(1))
	testing.expect(t, s.media_ctx.draw == nil)

	testing.expect_value(t, native.owner_close(&o), native.Error.None)
	testing.expect(t, s.providers == native.Providers{})
	testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &draw), "the placeholder route still fails closed")
	testing.expect_value(t, s.provider_fallbacks, u64(2))
}
