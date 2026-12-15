#+build darwin
#+test
package bento_view

// Real Painter public lifetime transitions, native attachment validation, CoreText
// measurement failure recovery and sprite cache bounds, over a real Metal renderer.

import "core:testing"
import gm "../../vendor/gekko/metal"
import bi "interaction"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"

Target_Tex :: struct {
	tex: ^MTL.Texture,
	rpd: ^MTL.RenderPassDescriptor,
}

// make_target makes a private texture; the caller drains the enclosing autorelease pool.
make_target :: proc(r: ^gm.Renderer, w, h: int, format := gm.PIXEL_FORMAT, usage := MTL.TextureUsage{.RenderTarget}) -> Target_Tex {
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(format, NS.UInteger(w), NS.UInteger(h), false)
	td->setUsage(usage)
	td->setStorageMode(.Private)
	tex := r.device->newTextureWithDescriptor(td)
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	return Target_Tex{tex, rpd}
}

LIFE_ITEMS := [2]Standalone{
	{kind = .Icon_Button, rect = {20, 20, 28, 28}, icon = .Search},
	{kind = .Icon_Label_Button, rect = {60, 20, 90, 28}, icon = .Refresh, label = "Refresh"},
}

painter_for_test :: proc(t: ^testing.T, r: ^gm.Renderer, p: ^Painter, cfg: Painter_Config) -> bool {
	return testing.expect_value(t, painter_init(p, r, context.allocator, cfg), Status.Ok)
}

// encode_one prepares and encodes into a fresh uncommitted command buffer.
encode_one :: proc(t: ^testing.T, p: ^Painter, tt: Target_Tex, r: ^gm.Renderer, rev: u64, seq: u32) -> (tok: bi.Token, ok: bool) {
	tk, st := painter_prepare(p, test_scene(LIFE_ITEMS[:], rev), TEST_TARGET)
	if !testing.expect_value(t, st, Status.Ok) {
		return
	}
	cmd := r.queue->commandBuffer()
	if !testing.expect_value(t, painter_encode_pass(p, tk, cmd, tt.rpd, MTL.ClearColor{0, 0, 0, 1}, seq), Status.Ok) {
		return
	}
	return tk, true
}

@(test)
test_painter_lifetime_public_transitions :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	r: gm.Renderer
	if !test_renderer(t, &r) {return}
	defer gm.renderer_destroy(&r)
	p: Painter
	if !painter_for_test(t, &r, &p, default_painter_config()) {return}
	tt := make_target(&r, 240, 120)
	defer tt.tex->release()

	// Abandoned: the attempt was never committed (submitted == seq - 1).
	tok, ok := encode_one(t, &p, tt, &r, 1, 5)
	if !ok {return}
	testing.expect(t, !painter_idle(&p))
	_, busy := painter_prepare(&p, test_scene(LIFE_ITEMS[:], 2), TEST_TARGET)
	testing.expect_value(t, busy, Status.Busy)
	testing.expect_value(t, painter_observe(&p, 4, false, false), Status.Ok)
	testing.expect(t, painter_idle(&p))
	testing.expect(t, painter_take_dirty(&p), "an abandoned attempt leaves a redraw obligation")
	testing.expect(t, !painter_take_dirty(&p))

	// Delayed completion: committed but not settled stays occupied, then settles.
	tok, ok = encode_one(t, &p, tt, &r, 3, 6)
	if !ok {return}
	testing.expect_value(t, painter_observe(&p, 6, false, false), Status.Ok)
	testing.expect(t, !painter_idle(&p))
	_, busy = painter_prepare(&p, test_scene(LIFE_ITEMS[:], 4), TEST_TARGET)
	testing.expect_value(t, busy, Status.Busy)
	testing.expect_value(t, painter_observe(&p, 6, true, false), Status.Ok)
	testing.expect(t, painter_idle(&p))
	testing.expect(t, !painter_take_dirty(&p))

	// Stale and foreign tokens are rejected and change nothing.
	tok, ok = encode_one(t, &p, tt, &r, 5, 7)
	if !ok {return}
	stale := tok
	stale.gen -= 1
	testing.expect_value(t, painter_complete(&p, stale, true), Status.Stale)
	other := tok
	other.owner += 1
	testing.expect_value(t, painter_complete(&p, other, true), Status.Stale)
	testing.expect(t, !painter_idle(&p), "rejected tokens must not retire the frame")
	// Failed GPU evidence faults the frame: it stays occupied.
	testing.expect_value(t, painter_complete(&p, tok, false), Status.Ok)
	testing.expect(t, !painter_idle(&p))
	testing.expect_value(t, p.life.phase, bi.Phase.Faulted)
	// An undrained close keeps it; destroy is Busy until the drained close.
	testing.expect_value(t, painter_close(&p, false), Status.Ok)
	testing.expect_value(t, painter_destroy(&p), Status.Busy)
	testing.expect(t, p.ready, "a refused destroy releases nothing")
	_, closed := painter_prepare(&p, test_scene(LIFE_ITEMS[:], 6), TEST_TARGET)
	testing.expect(t, closed == .Closed || closed == .Busy)
	testing.expect_value(t, painter_close(&p, true), Status.Ok)
	testing.expect_value(t, painter_destroy(&p), Status.Ok)
}

@(test)
test_painter_protocol_fault_and_timeout :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	r: gm.Renderer
	if !test_renderer(t, &r) {return}
	defer gm.renderer_destroy(&r)
	p: Painter
	if !painter_for_test(t, &r, &p, default_painter_config()) {return}
	tt := make_target(&r, 240, 120)
	defer tt.tex->release()

	// Observation that contradicts the encoded sequence is a protocol fault.
	_, ok := encode_one(t, &p, tt, &r, 1, 3)
	if !ok {return}
	testing.expect_value(t, painter_observe(&p, 9, true, false), Status.Protocol)
	testing.expect(t, !painter_idle(&p))
	testing.expect_value(t, p.life.phase, bi.Phase.Faulted)
	testing.expect_value(t, painter_destroy(&p), Status.Busy)
	testing.expect_value(t, painter_close(&p, true), Status.Ok)
	testing.expect_value(t, painter_destroy(&p), Status.Ok)

	// A reported GPU failure and an expired wait both fault and retain the frame.
	if !painter_for_test(t, &r, &p, default_painter_config()) {return}
	_, ok = encode_one(t, &p, tt, &r, 1, 2)
	if !ok {return}
	testing.expect_value(t, painter_observe(&p, 2, false, true), Status.Ok)
	testing.expect_value(t, p.life.phase, bi.Phase.Faulted)
	testing.expect_value(t, painter_destroy(&p), Status.Busy)
	testing.expect_value(t, painter_close(&p, true), Status.Ok)
	testing.expect_value(t, painter_destroy(&p), Status.Ok)

	if !painter_for_test(t, &r, &p, default_painter_config()) {return}
	_, ok = encode_one(t, &p, tt, &r, 1, 2)
	if !ok {return}
	testing.expect_value(t, painter_timeout(&p), Status.Ok)
	testing.expect_value(t, p.life.phase, bi.Phase.Faulted)
	testing.expect_value(t, painter_destroy(&p), Status.Busy)
	testing.expect_value(t, painter_close(&p, false), Status.Ok)
	testing.expect_value(t, painter_destroy(&p), Status.Busy)
	testing.expect_value(t, painter_close(&p, true), Status.Ok)
	testing.expect_value(t, painter_destroy(&p), Status.Ok)
}

@(test)
test_encode_rejects_invalid_attachments_and_arguments :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	r: gm.Renderer
	if !test_renderer(t, &r) {return}
	defer gm.renderer_destroy(&r)
	p: Painter
	if !painter_for_test(t, &r, &p, default_painter_config()) {return}
	defer {
		_ = painter_close(&p, true)
		_ = painter_destroy(&p)
	}
	good := make_target(&r, 240, 120)
	wrong_format := make_target(&r, 240, 120, .RGBA8Unorm)
	wrong_size := make_target(&r, 120, 120)
	no_usage := make_target(&r, 240, 120, gm.PIXEL_FORMAT, {.ShaderRead})
	defer {
		good.tex->release()
		wrong_format.tex->release()
		wrong_size.tex->release()
		no_usage.tex->release()
	}
	tok, st := painter_prepare(&p, test_scene(LIFE_ITEMS[:], 1), TEST_TARGET)
	if !testing.expect_value(t, st, Status.Ok) {return}
	cmd := r.queue->commandBuffer()
	clear := MTL.ClearColor{0, 0, 0, 1}
	nil_tex := MTL.RenderPassDescriptor.renderPassDescriptor()
	for rpd, name in ([4]^MTL.RenderPassDescriptor{wrong_format.rpd, wrong_size.rpd, no_usage.rpd, nil_tex}) {
		testing.expect_value(t, painter_encode_pass(&p, tok, cmd, rpd, clear, 1), Status.Metal_Failed)
		testing.expectf(t, !painter_idle(&p) && p.life.phase == .Prepared, "case %d: validation must leave the frame prepared", name)
	}
	testing.expect_value(t, painter_encode_pass(&p, tok, cmd, good.rpd, clear, 0), Status.Bad_Argument)
	testing.expect_value(t, painter_encode_pass(&p, tok, nil, good.rpd, clear, 1), Status.Bad_Argument)
	testing.expect_value(t, painter_encode_pass(&p, tok, cmd, nil, clear, 1), Status.Bad_Argument)
	testing.expect_value(t, painter_encode(&p, tok, nil, good.tex, 1), Status.Bad_Argument)
	testing.expect_value(t, p.life.phase, bi.Phase.Prepared)
	// The valid attachment still encodes the same prepared frame, then retires.
	testing.expect_value(t, painter_encode_pass(&p, tok, cmd, good.rpd, clear, 1), Status.Ok)
	testing.expect_value(t, painter_observe(&p, 0, false, false), Status.Ok)
	testing.expect(t, painter_idle(&p))
}

long_title_view :: proc(v: ^bi.View, title: string, w, h: f32) -> bool {
	panels := [1]bi.Panel{{id = 1, height = 80, title = title}}
	if bi.view_load(v, bi.Content{panels = panels[:]}).status != .Ok {return false}
	m := bi.View_Metrics{width = w, height = h, margin = 8, scale = 1, min_column_width = 100, column_gap = 8, row_gap = 8}
	return bi.view_resize(v, m).status == .Ok
}

@(test)
test_measure_failure_unwinds_and_retries :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	r: gm.Renderer
	if !test_renderer(t, &r) {return}
	defer gm.renderer_destroy(&r)
	cfg := default_painter_config()
	cfg.measure_bytes = 8 * size_of(Stop_Pair) // at most 8 caret stops fit: long titles cannot be cached
	p: Painter
	if !painter_for_test(t, &r, &p, cfg) {return}
	defer {
		_ = painter_close(&p, true)
		_ = painter_destroy(&p)
	}
	v: bi.View
	if !testing.expect_value(t, bi.view_init(&v, bi.Config{max_panels = 2}, context.allocator), bi.Status.Ok) {return}
	defer bi.view_destroy(&v)
	painter_attach(&p, &v)
	defer painter_detach(&v)
	if !testing.expect(t, long_title_view(&v, "A title that is far longer than sixteen bytes", 240, 120)) {return}
	scene := Scene_Input{view = &v}
	_, st := painter_prepare(&p, scene, TEST_TARGET)
	testing.expect_value(t, st, Status.Measure_Failed)
	testing.expect(t, painter_idle(&p), "failed measurement unwinds to idle")
	testing.expect_value(t, painter_stats(&p).stage_failures, u64(1))
	// The same content fails closed again; zero-width text is never encoded.
	_, st = painter_prepare(&p, scene, TEST_TARGET)
	testing.expect_value(t, st, Status.Measure_Failed)
	testing.expect(t, painter_idle(&p))
	// Content within the bound prepares cleanly through the same painter.
	if !testing.expect(t, long_title_view(&v, "Short", 240, 120)) {return}
	tok, st2 := painter_prepare(&p, scene, TEST_TARGET)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, painter_discard(&p, tok), Status.Ok)
}

@(test)
test_sprite_cache_evicts_lru_and_pinned_set_limits :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	r: gm.Renderer
	if !test_renderer(t, &r) {return}
	defer gm.renderer_destroy(&r)
	cfg := default_painter_config()
	cfg.sprite_entries = 2
	p: Painter
	if !painter_for_test(t, &r, &p, cfg) {return}
	defer {
		_ = painter_close(&p, true)
		_ = painter_destroy(&p)
	}
	label :: proc(s: string, x: f32) -> Standalone {
		return Standalone{kind = .Icon_Label_Button, rect = {x, 20, 80, 28}, icon = .Refresh, label = s}
	}
	two := [2]Standalone{label("Alpha", 4), label("Beta", 100)}
	tok, st := painter_prepare(&p, test_scene(two[:], 1), TEST_TARGET)
	if !testing.expect_value(t, st, Status.Ok) {return}
	testing.expect_value(t, painter_discard(&p, tok), Status.Ok)
	// A discarded frame stays staged, so its pins remain until the next rebuild.
	testing.expect_value(t, sprites_pin_count(&p), u64(len(p.frame.pins)))
	testing.expect_value(t, sprites_len(&p), 2)
	evictions := painter_stats(&p).sprite_evictions
	one := [1]Standalone{label("Gamma", 4)}
	tok, st = painter_prepare(&p, test_scene(one[:], 2), TEST_TARGET)
	if !testing.expect_value(t, st, Status.Ok) {return}
	testing.expect_value(t, painter_discard(&p, tok), Status.Ok)
	testing.expect(t, painter_stats(&p).sprite_evictions > evictions, "an unpinned entry must be evicted")
	testing.expect(t, sprites_len(&p) <= 2)
	testing.expect_value(t, sprites_pin_count(&p), u64(len(p.frame.pins)))
	// A working set larger than the bound pins everything: Limit, pins unwound.
	three := [3]Standalone{label("Delta", 4), label("Epsilon", 90), label("Zeta", 170)}
	_, st = painter_prepare(&p, test_scene(three[:], 3), TEST_TARGET)
	testing.expect_value(t, st, Status.Limit)
	testing.expect(t, painter_idle(&p))
	testing.expect_value(t, sprites_pin_count(&p), u64(0))
	testing.expect(t, sprites_len(&p) <= 2)
	tok, st = painter_prepare(&p, test_scene(two[:], 4), TEST_TARGET)
	testing.expect_value(t, st, Status.Ok)
	if st == .Ok {
		testing.expect_value(t, painter_discard(&p, tok), Status.Ok)
	}
	testing.expect_value(t, sprites_pin_count(&p), u64(len(p.frame.pins)))
	testing.expect_value(t, painter_close(&p, true), Status.Ok)
	testing.expect_value(t, sprites_pin_count(&p), u64(0))
}
