#+test
#+build darwin
package pdf_embed

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import eh "../element_host"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"
import gfx "../gekko/gpu"

// A deterministic page source stands in for a PDF file. Pixel (x, y) of page p is
// {x * 255 / w, y * 255 / h, 60 + 50 * p, 255}. Every page is 400 x 300 points with the
// four words of "Page N alpha. Page N beta." inside the central area.

// A runtime NaN, since a constant 0/0 is rejected by the compiler.
test_nan :: proc() -> f32 {
	zero: f32 = 0
	return zero / zero
}

FX_ID :: u64(0xE3BED)
FX_PAGES :: 4

Fx :: struct {
	words:   [FX_PAGES][4]page.Word_Box,
	blocks:  [FX_PAGES][1]page.Text_Block,
	regions: [FX_PAGES][1]page.Image_Region,
	texts:   [FX_PAGES]string,
	text_acq, text_rel, reg_acq, reg_rel: int,
	renders: int,
	// Nonzero: rendering that page reports this. The render worker reads it, so it is set
	// before the first dispatch and never written again while the fixture lives.
	render_fail: [FX_PAGES]page.Resource_Error,
}

fx_texts := [FX_PAGES]string{"Page 1 alpha. Page 1 beta.", "Page 2 alpha. Page 2 beta.", "Page 3 alpha. Page 3 beta.", "Page 4 alpha. Page 4 beta."}

fx_init :: proc(f: ^Fx) {
	f^ = {}
	for pg in 0 ..< FX_PAGES {
		txt := fx_texts[pg]
		f.texts[pg] = txt
		n, start := 0, -1
		for i in 0 ..= len(txt) {
			sp := i == len(txt) || txt[i] == ' '
			if !sp && start < 0 {
				start = i
			}
			if sp && start >= 0 {
				if n < 4 {
					x0 := u16(3000 + (n % 2) * 2000)
					y0 := u16(3000 + (n / 2) * 1000)
					f.words[pg][n] = page.Word_Box{uint(start), uint(i), page.Norm_Rect{x0, y0, x0 + 1500, y0 + 500}}
					n += 1
				}
				start = -1
			}
		}
		f.blocks[pg][0] = page.Text_Block{id = u32(pg + 1), text = txt, words = f.words[pg][:n]}
	}
	// Page index 2 carries one image that covers the page.
	f.regions[2][0] = page.Image_Region{9, page.Norm_Rect{0, 0, 10000, 10000}}
}

fx_pixel :: proc(pg, w, h: u32, x, y: u32) -> [4]u8 {
	return {u8(x * 255 / w), u8(y * 255 / h), u8(60 + 50 * pg), 255}
}

fx_state :: proc(raw: rawptr) -> ^Fx {
	return cast(^Fx)raw
}

fx_id :: proc(raw: rawptr) -> u64 {
	return FX_ID
}

fx_count :: proc(raw: rawptr) -> u32 {
	return FX_PAGES
}

fx_meta :: proc(raw: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	if pg >= FX_PAGES {
		return {}, false
	}
	return page.Page_Meta{width = 400, height = 300}, true
}

fx_release_text :: proc(owner: rawptr) {
	fx_state(owner).text_rel += 1
}

fx_release_regions :: proc(owner: rawptr) {
	fx_state(owner).reg_rel += 1
}

fx_text :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	f := fx_state(raw)
	if pg >= FX_PAGES {
		return {}, false, .None
	}
	f.text_acq += 1
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = f.blocks[pg][:]}, owner = f, release = fx_release_text}, true, .None
}

fx_regions :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	f := fx_state(raw)
	if pg >= FX_PAGES {
		return {}, .None
	}
	f.reg_acq += 1
	regions := f.regions[pg][:]
	if pg != 2 {
		regions = nil
	}
	return page.Image_Region_Lease{regions = regions, owner = f, release = fx_release_regions}, .None
}

fx_render :: proc(raw: rawptr, pg, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	f := fx_state(raw)
	if pg >= FX_PAGES {
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	}
	f.renders += 1
	if f.render_fail[pg] != .None {
		return {}, {}, f.render_fail[pg]
	}
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	for y in 0 ..< h {
		for x in 0 ..< w {
			p := fx_pixel(pg, w, h, x, y)
			i := (int(y) * int(w) + int(x)) * 4
			copy(bm.pixels[i:i + 4], p[:])
		}
	}
	return bm, {}, .None
}

fx_table := page.Page_Source_Table {
	source_id     = fx_id,
	page_count    = fx_count,
	page_meta     = fx_meta,
	text_layer    = fx_text,
	image_regions = fx_regions,
	render        = fx_render,
}

// Env owns the tracked allocator, the headless cache, the registry and the provider counts.
Env :: struct {
	tr:        mem.Tracking_Allocator,
	alloc:     mem.Allocator,
	fx:        Fx,
	cache:     pc.Page_Bitmap_Cache,
	reg:       rd.Registry,
	e:         Embeds,
	acquired:  int,
	dropped:   int,
	deny:      bool,
	order:     Drop_Order,
}

env_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	env := cast(^Env)user
	if env.deny {
		return {}, .Unavailable
	}
	env.acquired += 1
	return eh.Lease{handle = env, source = page.Page_Source{state = &env.fx, table = &fx_table}}, .None
}

env_drop :: proc(user: rawptr, handle: rawptr) {
	(cast(^Env)user).dropped += 1
}

env_sink :: proc(state: rawptr, ev: pc.Drop) {}

env_init :: proc(t: ^testing.T, env: ^Env) -> bool {
	what, ok := env_build(env)
	return testing.expect(t, ok, what)
}

// env_build is the one constructor of an Env: tracker, fixture, cache, registry and Embeds, in
// that order. A zero init_alloc is the tracked allocator. On failure every completed stage is
// released in reverse order, so no worker thread outlives the caller's Env; `what` names the
// stage that failed.
env_build :: proc(env: ^Env, device: ^gfx.Device = nil, init_alloc: runtime.Allocator = {}, derive: Derive = {}, gpu: ^rd.Gpu = nil) -> (what: string, ok: bool) {
	env^ = {}
	mem.tracking_allocator_init(&env.tr, context.allocator)
	env.alloc = mem.tracking_allocator(&env.tr)
	fx_init(&env.fx)
	if res := pc.cache_init(&env.cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, device, env.alloc); res != .None {
		mem.tracking_allocator_destroy(&env.tr)
		return fmt.tprintf("cache_init %v", res), false
	}
	if err := rd.registry_init(&env.reg, &env.cache, rd.Drop_Sink{state = env, drop = env_sink}, env.alloc); err != .None {
		pc.cache_shutdown(&env.cache) // wakes and joins the worker
		mem.tracking_allocator_destroy(&env.tr)
		return fmt.tprintf("registry_init %v", err), false
	}
	embeds_alloc := init_alloc if init_alloc.procedure != nil else env.alloc
	if err := init(&env.e, embeds_alloc, eh.Provider{user = env, acquire = env_acquire, drop = env_drop}, &env.cache, &env.reg, derive, gpu); err != .None {
		rd.registry_destroy(&env.reg)
		pc.cache_shutdown(&env.cache)
		mem.tracking_allocator_destroy(&env.tr)
		return fmt.tprintf("init %v", err), false
	}
	return "", true
}

env_destroy :: proc(t: ^testing.T, env: ^Env) {
	left, perr := poll(&env.e)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, left, 0)
	testing.expect_value(t, destroy(&env.e), Error.None)
	pc.cache_shutdown(&env.cache)
	rd.registry_destroy(&env.reg)
	testing.expect_value(t, env.acquired, env.dropped)
	testing.expect_value(t, env.fx.text_acq, env.fx.text_rel)
	testing.expect_value(t, env.fx.reg_acq, env.fx.reg_rel)
	testing.expectf(t, len(env.tr.allocation_map) == 0, "%d leaked allocations", len(env.tr.allocation_map))
	testing.expectf(t, len(env.tr.bad_free_array) == 0, "%d bad frees", len(env.tr.bad_free_array))
	mem.tracking_allocator_destroy(&env.tr)
}

// report opens a host with one key at the revision.
host_with :: proc(t: ^testing.T, env: ^Env, rev: u64, keys: []eh.Key) -> eh.Host {
	h, err := open(&env.e)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, report(&env.e, h, rev, keys), Error.None)
	return h
}

resolve_ok :: proc(t: ^testing.T, env: ^Env, h: eh.Host, rev: u64, key: eh.Key, local: u64 = 0) -> (Resolved, bool) {
	r := resolve(&env.e, eh.Context{h, rev, key}, local)
	testing.expectf(t, r.ok, "resolve failed: %v %s", r.fallback.err, r.fallback.label)
	return r.resolved, r.ok
}

PAGE2 :: "doc.pdf#page=2&crop=0.25,0.25,0.75,0.75"
SLOT :: Rect{0, 0, 200, 150}

key_page2 :: proc(id: u64) -> eh.Key {
	return eh.Key{id, "pdf-page", PAGE2}
}

ready_page :: proc(t: ^testing.T, env: ^Env, tool: rd.Tool) -> (h: eh.Host, tok: Token, ok: bool) {
	h = host_with(t, env, 1, []eh.Key{key_page2(77)})
	r: Resolved
	r, ok = resolve_ok(t, env, h, 1, key_page2(77))
	if !ok {
		return
	}
	tok = r.token
	testing.expect_value(t, set_tool(&env.e, tok, tool), Error.None)
	testing.expect_value(t, layout(&env.e, tok, SLOT, SLOT), Error.None)
	return
}

// ---------------------------------------------------------------------------
// Coordinates

@(test)
crop_mapping_endpoints_offsets_and_bounds :: proc(t: ^testing.T) {
	testing.expect_value(t, crop_axis(0, 2500, 7500), u16(2500))
	testing.expect_value(t, crop_axis(10000, 2500, 7500), u16(7500))
	testing.expect_value(t, crop_axis(2500, 2500, 7500), u16(3750))
	testing.expect_value(t, crop_axis(3333, 2500, 7500), u16(4166))
	testing.expect_value(t, crop_axis(5000, 9999, 10000), u16(9999))
	testing.expect_value(t, crop_axis(10000, 9999, 10000), u16(10000))
	testing.expect_value(t, crop_axis(65535, 0, 10000), u16(10000))
	prev := u16(0)
	for q in 0 ..= 10000 {
		v := crop_axis(u16(q), 1234, 8765)
		testing.expect(t, v >= prev && v >= 1234 && v <= 8765, "monotone and contained")
		prev = v
	}
	p := crop_point(page.Norm_Pt{10000, 0}, page.Norm_Rect{100, 200, 300, 400})
	testing.expect_value(t, p, page.Norm_Pt{300, 200})
}

@(test)
sample_mapping_uses_the_uncut_content :: proc(t: ^testing.T) {
	crop := page.Norm_Rect{2500, 2500, 7500, 7500}
	pt, ok := sample_to_page(Rect{10, 20, 200, 150}, crop, 60, 70, false)
	testing.expect(t, ok)
	testing.expect_value(t, pt, page.Norm_Pt{3750, 4166})
	_, ok = sample_to_page(Rect{10, 20, 200, 150}, crop, 5, 70, false)
	testing.expect(t, !ok, "outside content is rejected")
	pt, ok = sample_to_page(Rect{10, 20, 200, 150}, crop, 5000, -9, true)
	testing.expect(t, ok)
	testing.expect_value(t, pt, page.Norm_Pt{7500, 2500})
	_, ok = sample_to_page(Rect{10, 20, 200, 150}, crop, test_nan(), 70, true)
	testing.expect(t, !ok, "nonfinite sample is rejected")
	_, ok = sample_to_page(Rect{10, 20, 0, 150}, crop, 60, 70, true)
	testing.expect(t, !ok, "degenerate geometry is rejected")
}

// ---------------------------------------------------------------------------
// Resolution

@(test)
resolver_reports_explicit_fallbacks_and_stale_identity :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	keys := []eh.Key{
		{1, "pdf-page", "doc.pdf#page=9"},
		{2, "pdf-page", "doc.pdf#bogus"},
		{3, "pdf-book", "doc.pdf#pages=1-2&crop=0.1,0.1,0.9,0.9"},
		{4, "pdf-page", "doc.pdf#page=1"},
		{5, "other", "x"},
	}
	h := host_with(t, &env, 4, keys)
	r := resolve(&env.e, eh.Context{h, 4, keys[0]}, 0)
	testing.expect(t, !r.ok)
	testing.expect_value(t, r.fallback.err, eh.Error.Out_Of_Range)
	testing.expect_value(t, r.fallback.label, eh.placeholder_label(.Out_Of_Range))
	r = resolve(&env.e, eh.Context{h, 4, keys[1]}, 0)
	testing.expect_value(t, r.fallback.err, eh.Error.Invalid_Spec)
	r = resolve(&env.e, eh.Context{h, 4, keys[2]}, 0)
	testing.expect(t, !r.ok, "a cropped book is never drawn without its crop")
	testing.expect_value(t, r.fallback.err, eh.Error.Invalid_Spec)
	// Stale revision, unreported key and an unknown kind.
	r = resolve(&env.e, eh.Context{h, 3, keys[3]}, 0)
	testing.expect_value(t, r.fallback.err, eh.Error.Stale)
	r = resolve(&env.e, eh.Context{h, 4, eh.Key{4, "pdf-page", "doc.pdf#page=2"}}, 0)
	testing.expect_value(t, r.fallback.err, eh.Error.Stale)
	r = resolve(&env.e, eh.Context{h, 4, keys[4]}, 0)
	testing.expect_value(t, r.fallback.err, eh.Error.Missing)
	// A local index outside a page is out of range.
	r = resolve(&env.e, eh.Context{h, 4, keys[3]}, 1)
	testing.expect_value(t, r.fallback.err, eh.Error.Out_Of_Range)
	// Hidden hosts do not resolve.
	testing.expect_value(t, set_host_visible(&env.e, h, 4, false), Error.None)
	r = resolve(&env.e, eh.Context{h, 4, keys[3]}, 0)
	testing.expect_value(t, r.fallback.err, eh.Error.Hidden)
	testing.expect_value(t, set_host_visible(&env.e, h, 4, true), Error.None)
	r = resolve(&env.e, eh.Context{h, 4, keys[3]}, 0)
	testing.expect(t, r.ok)
	testing.expect_value(t, r.resolved.lo, u32(0))
	testing.expect_value(t, r.resolved.source_id, FX_ID)
	// An unavailable provider is a fallback and a later retry succeeds.
	env.deny = true
	r = resolve(&env.e, eh.Context{h, 4, eh.Key{4, "pdf-page", "doc.pdf#page=1"}}, 0)
	testing.expect(t, r.ok, "an existing mount is not acquired again")
	testing.expect_value(t, release(&env.e, h), Error.None)
	h2 := host_with(t, &env, 1, []eh.Key{key_page2(8)})
	r = resolve(&env.e, eh.Context{h2, 1, key_page2(8)}, 0)
	testing.expect_value(t, r.fallback.err, eh.Error.Unavailable)
	env.deny = false
	r = resolve(&env.e, eh.Context{h2, 1, key_page2(8)}, 0)
	testing.expect(t, r.ok, "retry after the provider recovers")
}

// ---------------------------------------------------------------------------
// Page gestures

drag_selection :: proc(t: ^testing.T, env: ^Env, tok: Token, from, to: [2]f32) -> Input {
	d := down(&env.e, tok, from.x, from.y)
	testing.expect(t, d.consumed && d.focus && d.capture.serial != 0, "down starts a capture")
	m := move(&env.e, tok, d.capture, (from.x + to.x) / 2, (from.y + to.y) / 2)
	testing.expect(t, m.consumed)
	return up(&env.e, tok, d.capture, to.x, to.y)
}

@(test)
text_drag_selects_with_slot_identity_in_either_direction :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_page(t, &env, .Text_Drag)
	if !ok {
		return
	}
	for pair in ([2][2][2]f32{{{10, 10}, {190, 140}}, {{190, 140}, {10, 10}}}) {
		u := drag_selection(t, &env, tok, pair[0], pair[1])
		testing.expect(t, u.consumed)
		sel, has := u.selection.?
		testing.expect(t, has, "one selection per capture")
		if has {
			id, hid := sel.embed_id.?
			testing.expect(t, hid && id == 77, "selection carries the slot element id")
			testing.expect_value(t, sel.source_rev, FX_ID)
			testing.expect_value(t, sel.abs_page, u32(1))
			testing.expect_value(t, len(sel.rects), 4)
			testing.expect(t, strings.contains(sel.text, "alpha") && strings.contains(sel.text, "beta"))
			page.selection_destroy(&sel)
		}
		snap, _ := snapshot(&env.e, tok)
		testing.expect(t, !snap.capture_active)
	}
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
lasso_uses_ordered_points_and_image_hits_on_the_absolute_page :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	key := eh.Key{5, "pdf-page", "doc.pdf#page=3"}
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key)
	if !ok {
		return
	}
	testing.expect_value(t, set_tool(&env.e, r.token, .Lasso), Error.None)
	testing.expect_value(t, layout(&env.e, r.token, Rect{0, 0, 400, 300}, Rect{0, 0, 400, 300}), Error.None)
	d := down(&env.e, r.token, 100, 50)
	testing.expect(t, d.consumed)
	testing.expect(t, move(&env.e, r.token, d.capture, 300, 60).consumed)
	testing.expect(t, move(&env.e, r.token, d.capture, 300, 250).consumed)
	u := up(&env.e, r.token, d.capture, 100, 250)
	sel, has := u.selection.?
	testing.expect(t, has)
	if has {
		testing.expect_value(t, sel.abs_page, u32(2))
		testing.expect_value(t, len(sel.image_regions), 1)
		id, _ := sel.embed_id.?
		testing.expect_value(t, id, u64(5))
		page.selection_destroy(&sel)
	}
	// Two samples never form a polygon and emit nothing.
	d = down(&env.e, r.token, 100, 50)
	u = up(&env.e, r.token, d.capture, 100, 50)
	testing.expect(t, u.selection == nil, "degenerate polygon emits nothing")
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
gesture_rules_browse_padding_cancel_hide_resize_and_stale_up :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_page(t, &env, .Browse)
	if !ok {
		return
	}
	d := down(&env.e, tok, 20, 20)
	testing.expect(t, !d.consumed && d.capture.serial == 0, "browse bubbles")
	testing.expect_value(t, set_tool(&env.e, tok, .Text_Drag), Error.None)
	// Padding: a taller slot leaves bars above and below the fitted crop.
	testing.expect_value(t, layout(&env.e, tok, Rect{0, 0, 200, 250}, Rect{0, 0, 200, 250}), Error.None)
	testing.expect(t, !down(&env.e, tok, 100, 10).consumed, "padding does not start a capture")
	testing.expect(t, !down(&env.e, tok, test_nan(), 10).consumed, "nonfinite sample is ignored")
	testing.expect_value(t, layout(&env.e, tok, SLOT, SLOT), Error.None)
	// Cancel.
	d = down(&env.e, tok, 20, 20)
	testing.expect(t, d.consumed)
	testing.expect(t, cancel(&env.e, tok).consumed)
	testing.expect(t, up(&env.e, tok, d.capture, 100, 100).selection == nil, "no late selection after cancel")
	// Tool switch, resize and hide each cancel.
	d = down(&env.e, tok, 20, 20)
	testing.expect_value(t, set_tool(&env.e, tok, .Lasso), Error.None)
	testing.expect(t, up(&env.e, tok, d.capture, 100, 100).selection == nil)
	testing.expect_value(t, set_tool(&env.e, tok, .Text_Drag), Error.None)
	d = down(&env.e, tok, 20, 20)
	testing.expect_value(t, layout(&env.e, tok, Rect{0, 0, 100, 75}, Rect{0, 0, 100, 75}), Error.None)
	snap, _ := snapshot(&env.e, tok)
	testing.expect(t, !snap.capture_active, "resize cancels")
	testing.expect_value(t, layout(&env.e, tok, SLOT, SLOT), Error.None)
	d = down(&env.e, tok, 20, 20)
	testing.expect_value(t, set_visible(&env.e, tok, false), Error.None)
	testing.expect(t, up(&env.e, tok, d.capture, 100, 100).selection == nil, "hide cancels")
	testing.expect(t, !down(&env.e, tok, 20, 20).consumed, "hidden slot takes no input")
	testing.expect_value(t, set_visible(&env.e, tok, true), Error.None)
	// A stale up after a newer down changes nothing and the newer capture survives.
	d1 := down(&env.e, tok, 20, 20)
	d2 := down(&env.e, tok, 30, 30)
	testing.expect(t, d1.capture != d2.capture)
	u := up(&env.e, tok, d1.capture, 100, 100)
	testing.expect(t, !u.consumed && u.selection == nil, "stale up is ignored")
	snap, _ = snapshot(&env.e, tok)
	testing.expect(t, snap.capture_active)
	u = up(&env.e, tok, d2.capture, 150, 120)
	_, has := u.selection.?
	testing.expect(t, has)
	if sel, ok2 := u.selection.?; ok2 {
		page.selection_destroy(&sel)
	}
	u = up(&env.e, tok, d2.capture, 150, 120)
	testing.expect(t, !u.consumed && u.selection == nil, "duplicate up emits nothing")
	testing.expect_value(t, release(&env.e, h), Error.None)
}

// ---------------------------------------------------------------------------
// Revision changes

@(test)
a_new_revision_drops_old_tokens_and_pixels :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_page(t, &env, .Text_Drag)
	if !ok {
		return
	}
	d := down(&env.e, tok, 20, 20)
	testing.expect(t, d.consumed)
	f, ferr := frame_prepare(&env.e, tok, eh.Context{h, 1, key_page2(77)}, 1)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, f.pixels.pdf.bitmap.pixels[2], u8(110))
	testing.expect(t, frame_fresh(&env.e, &f))
	// A context of another element never renders for this token.
	_, xerr := frame_prepare(&env.e, tok, eh.Context{h, 1, key_page2(78)}, 1)
	testing.expect_value(t, xerr, Error.Stale)
	// Same key, newer revision. The old binding is gone even though the key is identical.
	testing.expect_value(t, report(&env.e, h, 2, []eh.Key{key_page2(77)}), Error.None)
	testing.expect_value(t, up(&env.e, tok, d.capture, 100, 100).err, Error.Stale)
	testing.expect_value(t, set_tool(&env.e, tok, .Lasso), Error.Stale)
	testing.expect(t, !frame_fresh(&env.e, &f), "a frame of the old revision is not current")
	frame_destroy(&f)
	_, serr := frame_prepare(&env.e, tok, eh.Context{h, 2, key_page2(77)}, 1)
	testing.expect_value(t, serr, Error.Stale)
	old := resolve(&env.e, eh.Context{h, 1, key_page2(77)}, 0)
	testing.expect_value(t, old.fallback.err, eh.Error.Stale)
	// A replacement with another page shows other content.
	key3 := eh.Key{77, "pdf-page", "doc.pdf#page=3&crop=0.25,0.25,0.75,0.75"}
	testing.expect_value(t, report(&env.e, h, 3, []eh.Key{key3}), Error.None)
	r, rok := resolve_ok(t, &env, h, 3, key3)
	if !rok {
		return
	}
	testing.expect_value(t, layout(&env.e, r.token, SLOT, SLOT), Error.None)
	f3, e3 := frame_prepare(&env.e, r.token, eh.Context{h, 3, key3}, 1)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, f3.pixels.pdf.bitmap.pixels[2], u8(160))
	testing.expect_value(t, f3.pixels.pdf.index, u64(2))
	frame_destroy(&f3)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
same_revision_deletion_hides_and_undo_gets_fresh_identity :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h, tok, ok := ready_page(t, &env, .Text_Drag)
	if !ok {
		return
	}
	d := down(&env.e, tok, 20, 20)
	testing.expect(t, d.consumed)
	testing.expect_value(t, report(&env.e, h, 1, nil), Error.None)
	snap, err := snapshot(&env.e, tok)
	testing.expect_value(t, err, Error.Stale)
	_ = snap
	testing.expect(t, up(&env.e, tok, d.capture, 100, 100).selection == nil)
	testing.expect_value(t, report(&env.e, h, 1, []eh.Key{key_page2(77)}), Error.None)
	r, rok := resolve_ok(t, &env, h, 1, key_page2(77))
	if !rok {
		return
	}
	testing.expect(t, r.token.igen != tok.igen, "restored mount has a fresh interaction identity")
	testing.expect_value(t, set_tool(&env.e, tok, .Lasso), Error.Stale)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

// ---------------------------------------------------------------------------
// Paint

@(test)
page_frames_show_the_crop_and_matching_highlights_only :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	h := host_with(t, &env, 1, []eh.Key{key_page2(77)})
	r, ok := resolve_ok(t, &env, h, 1, key_page2(77))
	if !ok {
		return
	}
	ctx := eh.Context{h, 1, key_page2(77)}
	_, nerr := frame_prepare(&env.e, r.token, ctx, 1)
	testing.expect_value(t, nerr, Error.No_Layout)
	slot := Rect{10, 20, 200, 150}
	testing.expect_value(t, layout(&env.e, r.token, slot, slot), Error.None)
	rects := []page.Norm_Rect{{2500, 2500, 5000, 5000}, {0, 0, 1000, 1000}}
	other := []page.Norm_Rect{{2500, 2500, 5000, 5000}}
	hs := []page.Page_Highlight{{id = 1, page = 1, rects = rects, rgba = {1, 1, 0, 0.5}}, {id = 2, page = 3, rects = other, rgba = {0, 1, 0, 1}}}
	testing.expect_value(t, set_highlights(&env.e, r.token, hs), Error.None)
	rects[0] = {0, 0, 0, 0} // the slot owns a copy
	for scale in ([2]f32{1, 2}) {
		f, ferr := frame_prepare(&env.e, r.token, ctx, scale)
		testing.expect_value(t, ferr, Error.None)
		bm := f.pixels.pdf.bitmap
		testing.expect_value(t, bm.width, u32(200 * scale))
		testing.expect_value(t, bm.height, u32(150 * scale))
		testing.expect_value(t, f.pixels.pdf.index, u64(1))
		testing.expect(t, f.pixels.pdf.cropped)
		testing.expect_value(t, bm.pixels[2], u8(110))
		red := int(bm.pixels[0])
		testing.expect(t, red >= 62 && red <= 65, "crop starts a quarter into the page")
		testing.expect_value(t, len(f.overlay), 1)
		if len(f.overlay) == 1 {
			o := f.overlay[0]
			testing.expect_value(t, o.id, u64(1))
			testing.expect_value(t, o.rect, Rect{10, 20, 100, 75})
		}
		testing.expect_value(t, f.content, slot)
		frame_destroy(&f)
	}
	testing.expect_value(t, set_highlights(&env.e, r.token, nil), Error.None)
	f, _ := frame_prepare(&env.e, r.token, ctx, 1)
	testing.expect_value(t, len(f.overlay), 0)
	frame_destroy(&f)
	// A hidden slot paints nothing.
	testing.expect_value(t, set_visible(&env.e, r.token, false), Error.None)
	_, herr := frame_prepare(&env.e, r.token, ctx, 1)
	testing.expect_value(t, herr, Error.Hidden)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

// ---------------------------------------------------------------------------
// Sharing and ownership

@(test)
two_ids_on_one_source_share_content_only :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	ka := eh.Key{1, "pdf-page", "doc.pdf#page=2&crop=0.25,0.25,0.75,0.75"}
	kb := eh.Key{2, "pdf-page", "doc.pdf#page=2"}
	ha := host_with(t, &env, 1, []eh.Key{ka})
	hb := host_with(t, &env, 1, []eh.Key{kb})
	ra, oka := resolve_ok(t, &env, ha, 1, ka)
	rb, okb := resolve_ok(t, &env, hb, 1, kb)
	if !oka || !okb {
		return
	}
	testing.expect_value(t, set_tool(&env.e, ra.token, .Text_Drag), Error.None)
	testing.expect_value(t, layout(&env.e, ra.token, SLOT, SLOT), Error.None)
	testing.expect_value(t, layout(&env.e, rb.token, Rect{0, 0, 400, 300}, Rect{0, 0, 400, 300}), Error.None)
	// The second slot stays in Browse and unhighlighted while the first selects.
	testing.expect(t, !down(&env.e, rb.token, 50, 50).consumed)
	testing.expect_value(t, set_highlights(&env.e, ra.token, []page.Page_Highlight{{id = 3, page = 1, rects = []page.Norm_Rect{{3000, 3000, 4000, 4000}}, rgba = {1, 0, 0, 1}}}), Error.None)
	sa, _ := snapshot(&env.e, ra.token)
	sb, _ := snapshot(&env.e, rb.token)
	testing.expect_value(t, sa.highlights, 1)
	testing.expect_value(t, sb.highlights, 0)
	testing.expect_value(t, sa.element_id, u64(1))
	testing.expect_value(t, sb.element_id, u64(2))
	// Releasing one host leaves the other drawing and selecting.
	testing.expect_value(t, release(&env.e, ha), Error.None)
	testing.expect_value(t, set_tool(&env.e, ra.token, .Lasso), Error.Stale)
	testing.expect_value(t, set_tool(&env.e, rb.token, .Text_Drag), Error.None)
	u := drag_selection(t, &env, rb.token, {50, 50}, {350, 250})
	sel, has := u.selection.?
	testing.expect(t, has)
	if has {
		id, _ := sel.embed_id.?
		testing.expect_value(t, id, u64(2))
		page.selection_destroy(&sel)
	}
	f, ferr := frame_prepare(&env.e, rb.token, eh.Context{hb, 1, kb}, 1)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, f.pixels.pdf.bitmap.width, u32(400))
	frame_destroy(&f)
	testing.expect_value(t, release(&env.e, hb), Error.None)
}

// A current job that fails to render keeps its class through poll; a job whose demand was
// dropped reports nothing.
render_failures_keep_their_class :: proc(t: ^testing.T, env: ^Env) {
	id, res := pc.cache_register(&env.cache, page.Page_Source{state = &env.fx, table = &fx_table})
	if !testing.expect_value(t, res, page.Resource_Error.None) {
		return
	}
	// Releasing drains a render that a timeout leaves running, before env is destroyed.
	defer pc.cache_release_consumer(&env.cache, id)
	Case :: struct {
		page: u32,
		want: Error,
	}
	for c in ([?]Case{{0, .Overflow}, {1, .Out_Of_Memory}}) {
		key := pc.Cache_Key{source_id = FX_ID, page = c.page, width_px = 100}
		if !testing.expect_value(t, pc.cache_request(&env.cache, id, {key}), page.Resource_Error.None) {
			return
		}
		if !job_finished(t, env) {
			return
		}
		left, err := poll(&env.e)
		testing.expect_value(t, err, c.want)
		testing.expect_value(t, left, 0)
		testing.expect_value(t, pc.job_count(pc.cache_core(&env.cache)), 0)
		left, err = poll(&env.e)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, left, 0)
		testing.expect_value(t, pc.cache_request(&env.cache, id, {}), page.Resource_Error.None)
	}
	if !testing.expect_value(t, pc.cache_request(&env.cache, id, {pc.Cache_Key{source_id = FX_ID, page = 2, width_px = 100}}), page.Resource_Error.None) {
		return
	}
	if !job_finished(t, env) {
		return
	}
	testing.expect_value(t, pc.cache_request(&env.cache, id, {}), page.Resource_Error.None)
	left, err := poll(&env.e)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, left, 0)
}

// Waits until the worker has published a result that the next poll will apply.
job_finished :: proc(t: ^testing.T, env: ^Env) -> bool {
	start := time.tick_now()
	for {
		sync.mutex_lock(&env.cache.mu)
		done := len(env.cache.done) > 0 && !env.cache.running
		sync.mutex_unlock(&env.cache.mu)
		if done {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > 60 {
			return testing.expect(t, false, "the render worker did not finish")
		}
		time.sleep(500 * time.Microsecond)
	}
}

@(test)
destroy_closes_hosts_and_a_closed_value_is_inert :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	env.fx.render_fail = {0 = .Overflow, 1 = .Out_Of_Memory, 2 = .Overflow}
	_ = host_with(t, &env, 1, []eh.Key{key_page2(1)})
	render_failures_keep_their_class(t, &env)
	_, err := open(nil)
	testing.expect_value(t, err, Error.Invalid)
	testing.expect_value(t, init(&env.e, env.alloc, eh.Provider{}), Error.In_Use)
	env_destroy(t, &env)
	_, err = open(&env.e)
	testing.expect_value(t, err, Error.Closed)
}

// ---------------------------------------------------------------------------
// Books

BOOK :: "doc.pdf#pages=2-4"

@(test)
book_hosts_a_reader_with_page_choice_visibility_and_scroll_bubbling :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	key := eh.Key{11, "pdf-book", BOOK}
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key, 1)
	if !ok {
		return
	}
	testing.expect_value(t, r.kind, page.Embed_Kind.Pdf_Book)
	testing.expect_value(t, r.lo, u32(1))
	testing.expect_value(t, r.hi, u32(4))
	bad := resolve(&env.e, eh.Context{h, 1, key}, 3)
	testing.expect_value(t, bad.fallback.err, eh.Error.Out_Of_Range)
	// Choice before layout is deferred and applied once the slot is laid out.
	c, cerr := choose_page(&env.e, r.token, 2)
	testing.expect_value(t, cerr, Error.None)
	testing.expect_value(t, c, Choose.Deferred)
	view := Rect{0, 0, 300, 200}
	testing.expect_value(t, layout(&env.e, r.token, view, view), Error.None)
	snap, _ := snapshot(&env.e, r.token)
	testing.expect_value(t, snap.page, u32(3))
	// Out of range choices change nothing.
	_, cerr = choose_page(&env.e, r.token, 3)
	testing.expect_value(t, cerr, Error.Out_Of_Range)
	snap, _ = snapshot(&env.e, r.token)
	testing.expect_value(t, snap.page, u32(3))
	// Hidden choices defer and resume on show.
	testing.expect_value(t, set_visible(&env.e, r.token, false), Error.None)
	c, _ = choose_page(&env.e, r.token, 0)
	testing.expect_value(t, c, Choose.Deferred)
	snap, _ = snapshot(&env.e, r.token)
	testing.expect(t, !snap.visible)
	testing.expect_value(t, snap.page, u32(3))
	testing.expect(t, !scroll(&env.e, r.token, -3, .Lines).consumed, "hidden slot takes no wheel")
	testing.expect_value(t, set_visible(&env.e, r.token, true), Error.None)
	snap, _ = snapshot(&env.e, r.token)
	testing.expect_value(t, snap.page, u32(1))
	// At the top the outward wheel bubbles and inward wheel is consumed.
	testing.expect(t, !can_scroll(&env.e, r.token, .Up))
	testing.expect(t, !scroll(&env.e, r.token, 3, .Lines).consumed, "outward wheel bubbles")
	testing.expect(t, can_scroll(&env.e, r.token, .Down))
	testing.expect(t, scroll(&env.e, r.token, -3, .Lines).consumed)
	testing.expect(t, can_scroll(&env.e, r.token, .Up))
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
book_selection_carries_slot_identity_and_highlights_replace :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	key := eh.Key{12, "pdf-book", "doc.pdf#pages=3-4"}
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key)
	if !ok {
		return
	}
	view := Rect{0, 0, 300, 200}
	testing.expect_value(t, layout(&env.e, r.token, view, view), Error.None)
	testing.expect_value(t, set_tool(&env.e, r.token, .Lasso), Error.None)
	d := down(&env.e, r.token, 20, 20)
	testing.expect(t, d.consumed && d.capture.serial != 0)
	testing.expect(t, move(&env.e, r.token, d.capture, 250, 30).consumed)
	testing.expect(t, move(&env.e, r.token, d.capture, 250, 180).consumed)
	// A stale capture cannot finish another gesture.
	stale := Capture{d.capture.uid, d.capture.serial + 1}
	testing.expect(t, !up(&env.e, r.token, stale, 20, 180).consumed)
	u := up(&env.e, r.token, d.capture, 20, 180)
	sel, has := u.selection.?
	testing.expect(t, has, "reader emits one selection")
	if has {
		id, _ := sel.embed_id.?
		testing.expect_value(t, id, u64(12))
		testing.expect_value(t, sel.source_rev, FX_ID)
		testing.expect_value(t, sel.abs_page, u32(2))
		testing.expect_value(t, len(sel.image_regions), 1)
		page.selection_destroy(&sel)
	}
	hs := []page.Page_Highlight{{id = 1, page = 2, rects = []page.Norm_Rect{{1000, 1000, 2000, 2000}}, rgba = {1, 0, 0, 1}}}
	testing.expect_value(t, set_highlights(&env.e, r.token, hs), Error.None)
	snap, _ := snapshot(&env.e, r.token)
	testing.expect_value(t, snap.highlights, 1)
	testing.expect_value(t, set_highlights(&env.e, r.token, nil), Error.None)
	snap, _ = snapshot(&env.e, r.token)
	testing.expect_value(t, snap.highlights, 0)
	// Hiding the host cancels input and a newer revision makes the token stale.
	d = down(&env.e, r.token, 20, 20)
	testing.expect(t, d.consumed)
	testing.expect_value(t, set_host_visible(&env.e, h, 1, false), Error.None)
	testing.expect(t, up(&env.e, r.token, d.capture, 100, 100).selection == nil)
	testing.expect_value(t, set_host_visible(&env.e, h, 1, true), Error.None)
	testing.expect_value(t, set_tool(&env.e, r.token, .Browse), Error.Stale)
	testing.expect_value(t, release(&env.e, h), Error.None)
}
