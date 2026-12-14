#+build darwin
package main

// Headless production A/B benchmark comparing the pre-culling baseline
// `drawing_view_base` (reconstructed by tests/drawing_bench/check.py) against the
// production `drawing_view` package (`..`) on identical pinned imports, device, queue,
// fonts, targets, allocator, and input scenes.
//
// Calls ONLY the real public API (`frame_prepare`, `frame_encode`, `frame_done`,
// `frame_destroy`) on both sides. No replacement emitter or synthetic draw loop.
//
// Usage (built from the staged workspace under .raven):
//   bench_interleave [--mode verify|bench] [--scale 1|2|both] [--case all|<name>]
//                    [--warmup N] [--pairs N] [--scroll-cycles N] [--start ab|ba]
//                    [--csv <path>]

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import d "../../drawing"
import di "../../drawing_input"
import cand ".."
import base "../../drawing_view_base"
import metal "../../../vendor/gekko/metal"
import paths "../../../vendor/gekko/paths"
import text "../../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

LW :: 960.0
LH :: 640.0
SEED :: u64(79)
SCROLL_POSITIONS :: 32

Route :: enum {
	Base,
	Cand,
}

Case_Id :: enum {
	Visible_Control,
	Visible_Rects,
	Dense_Misses,
	Dense_Fills_Only,
	Dense_Labels_Only,
	Scroll,
	Ready_Reencode_Dense,
	Ready_Reencode_Visible,
}

case_name :: proc(c: Case_Id) -> string {
	switch c {
	case .Visible_Control:        return "visible-control"
	case .Visible_Rects:          return "visible-rects"
	case .Dense_Misses:           return "dense-misses"
	case .Dense_Fills_Only:       return "dense-fills-only"
	case .Dense_Labels_Only:      return "dense-labels-only"
	case .Scroll:                 return "scroll"
	case .Ready_Reencode_Dense:   return "ready-reencode-dense"
	case .Ready_Reencode_Visible: return "ready-reencode-visible"
	}
	return "unknown"
}

Config :: struct {
	verify_only:   bool,
	scale_mode:    int, // 0=both, 1=1x, 2=2x
	case_filter:   string,
	warmup:        int,
	pairs:         int,
	scroll_cycles: int,
	start_ba:      bool,
	csv_path:      string,
}

Host :: struct {
	renderer: metal.Renderer,
	pp:       paths.Painter,
	tp:       text.Painter,
}

// ---------------------------------------------------------------------------------------
// Deterministic PRNG & FNV-1a scene/camera hashing (seed 79).
// ---------------------------------------------------------------------------------------

Rng :: struct {
	state: u64,
}

rng_init :: proc(seed: u64) -> Rng {
	return Rng{state = seed ~ 0x9E3779B97F4A7C15}
}

rng_u64 :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x >> 12
	x ~= x << 25
	x ~= x >> 27
	r.state = x
	return x * 0x2545F4914F6CDD1D
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	u := f64(rng_u64(r) >> 11) / f64(u64(1) << 53)
	return lo + u * (hi - lo)
}

fnv_mix_u64 :: proc(h: u64, v: u64) -> u64 {
	x := h
	for shift in u64(0) ..< 8 {
		x ~= (v >> (shift * 8)) & 0xFF
		x *= 1099511628211
	}
	return x
}

fnv_mix_f32 :: proc(h: u64, v: f32) -> u64 {
	return fnv_mix_u64(h, u64(transmute(u32)v))
}

fnv_mix_str :: proc(h: u64, s: string) -> u64 {
	x := h
	for b in transmute([]u8)s {
		x ~= u64(b)
		x *= 1099511628211
	}
	return fnv_mix_u64(x, u64(len(s)))
}

hash_scene :: proc(doc: ^d.Canvas_Doc, preview: ^di.Preview, cams: []d.Canvas_Camera) -> u64 {
	h: u64 = 14695981039346656037
	items := d.shapes(doc)
	h = fnv_mix_u64(h, u64(len(items)))
	if doc.selected_id.present {
		h = fnv_mix_u64(h, 1)
		h = fnv_mix_u64(h, doc.selected_id.value)
	}
	for s in items {
		h = fnv_mix_u64(h, s.id)
		h = fnv_mix_f32(h, s.stroke_width)
		for c in s.stroke {h = fnv_mix_f32(h, c)}
		if s.fill.present {
			h = fnv_mix_u64(h, 1)
			for c in s.fill.value {h = fnv_mix_f32(h, c)}
		}
		switch k in s.kind {
		case nil:
			h = fnv_mix_u64(h, 0)
		case d.Freehand:
			h = fnv_mix_u64(h, 1)
			h = fnv_mix_u64(h, u64(len(k.points)))
			for p in k.points {
				h = fnv_mix_f32(h, p.x)
				h = fnv_mix_f32(h, p.y)
			}
		case d.Rect:
			h = fnv_mix_u64(h, 2)
			h = fnv_mix_f32(h, k.a.x); h = fnv_mix_f32(h, k.a.y)
			h = fnv_mix_f32(h, k.b.x); h = fnv_mix_f32(h, k.b.y)
		case d.Ellipse:
			h = fnv_mix_u64(h, 3)
			h = fnv_mix_f32(h, k.a.x); h = fnv_mix_f32(h, k.a.y)
			h = fnv_mix_f32(h, k.b.x); h = fnv_mix_f32(h, k.b.y)
		case d.Line:
			h = fnv_mix_u64(h, 4)
			h = fnv_mix_f32(h, k.a.x); h = fnv_mix_f32(h, k.a.y)
			h = fnv_mix_f32(h, k.b.x); h = fnv_mix_f32(h, k.b.y)
		case d.Arrow:
			h = fnv_mix_u64(h, 5)
			h = fnv_mix_f32(h, k.a.x); h = fnv_mix_f32(h, k.a.y)
			h = fnv_mix_f32(h, k.b.x); h = fnv_mix_f32(h, k.b.y)
		case d.Text:
			h = fnv_mix_u64(h, 6)
			h = fnv_mix_f32(h, k.origin.x); h = fnv_mix_f32(h, k.origin.y)
			h = fnv_mix_f32(h, k.w); h = fnv_mix_f32(h, k.h)
			h = fnv_mix_str(h, k.label)
		}
	}
	if preview != nil {
		h = fnv_mix_u64(h, 0xCAFE)
		h = fnv_mix_f32(h, preview.stroke_width)
		for c in preview.stroke {h = fnv_mix_f32(h, c)}
	}
	for cam in cams {
		h = fnv_mix_f32(h, cam.pan_x)
		h = fnv_mix_f32(h, cam.pan_y)
		h = fnv_mix_f32(h, cam.zoom)
	}
	return h
}

// ---------------------------------------------------------------------------------------
// Tracking allocator for live / peak / post-destroy memory accounting (untimed pass).
// ---------------------------------------------------------------------------------------

Track_Alloc :: struct {
	inner:      runtime.Allocator,
	live_bytes: i64,
	peak_bytes: i64,
	allocs:     u64,
	frees:      u64,
	sizes:      map[rawptr]int,
}

track_init :: proc(ta: ^Track_Alloc, inner: runtime.Allocator) {
	ta^ = Track_Alloc{inner = inner, sizes = make(map[rawptr]int, 1024, inner)}
}

track_destroy :: proc(ta: ^Track_Alloc) {
	delete(ta.sizes)
}

track_reset :: proc(ta: ^Track_Alloc) {
	clear(&ta.sizes)
	ta.live_bytes = 0
	ta.peak_bytes = 0
	ta.allocs = 0
	ta.frees = 0
}

track_proc :: proc(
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
	t := (^Track_Alloc)(data)
	res, err := t.inner.procedure(t.inner.data, mode, size, alignment, old_memory, old_size, loc)
	if err != nil {return res, err}
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if raw_data(res) != nil && len(res) > 0 {
			t.sizes[raw_data(res)] = len(res)
			t.live_bytes += i64(len(res))
			if t.live_bytes > t.peak_bytes {t.peak_bytes = t.live_bytes}
			t.allocs += 1
		}
	case .Resize, .Resize_Non_Zeroed:
		if old_memory != nil {
			if prev, ok := t.sizes[old_memory]; ok {
				t.live_bytes -= i64(prev)
				delete_key(&t.sizes, old_memory)
			}
		}
		if raw_data(res) != nil && len(res) > 0 {
			t.sizes[raw_data(res)] = len(res)
			t.live_bytes += i64(len(res))
			if t.live_bytes > t.peak_bytes {t.peak_bytes = t.live_bytes}
			t.allocs += 1
		}
	case .Free:
		if old_memory != nil {
			if prev, ok := t.sizes[old_memory]; ok {
				t.live_bytes -= i64(prev)
				delete_key(&t.sizes, old_memory)
			}
			t.frees += 1
		}
	}
	return res, err
}

track_allocator :: proc(ta: ^Track_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = track_proc, data = ta}
}

// ---------------------------------------------------------------------------------------
// Scene builders matching interleave-design.md workloads (seed 79, 960x640 logical).
// ---------------------------------------------------------------------------------------

Scene :: struct {
	doc:         d.Canvas_Doc,
	has_preview: bool,
	preview:     di.Preview,
	cameras:     [dynamic]d.Canvas_Camera,
	hash:        u64,
}

scene_destroy :: proc(sc: ^Scene) {
	d.canvas_destroy(&sc.doc)
	delete(sc.cameras)
	sc^ = {}
}

append_visible_group :: proc(
	shapes: ^[dynamic]d.Shape,
	pts_storage: ^[dynamic][3]d.Pt,
	next_id: ^u64,
	rng: ^Rng,
	x0, y0, span_w, span_h: f64,
	idx: int,
) {
	gx := f32(x0 + rng_f64(rng, 8, span_w - 110))
	gy := f32(y0 + rng_f64(rng, 8, span_h - 60))
	rw := f32(rng_f64(rng, 28, 96))
	rh := f32(rng_f64(rng, 20, 48))

	fill_col := d.Rgba{
		f32(rng_f64(rng, 0.15, 0.9)),
		f32(rng_f64(rng, 0.15, 0.9)),
		f32(rng_f64(rng, 0.15, 0.9)),
		0.42,
	}
	stroke_col := d.Rgba{
		f32(rng_f64(rng, 0.2, 0.95)),
		f32(rng_f64(rng, 0.2, 0.95)),
		f32(rng_f64(rng, 0.2, 0.95)),
		0.85,
	}
	// 1. Translucent filled rectangle
	append(shapes, d.Shape{
		id           = next_id^,
		kind         = d.Rect{{gx, gy}, {gx + rw, gy + rh}},
		stroke       = stroke_col,
		fill         = {true, fill_col},
		stroke_width = 1.75,
	})
	next_id^ += 1

	// 2. Short 3-point polyline
	p_idx := len(pts_storage)
	append(pts_storage, [3]d.Pt{
		{gx - 6, gy + rh * 0.5},
		{gx + rw * 0.5, gy - 5},
		{gx + rw + 6, gy + rh * 0.6},
	})
	append(shapes, d.Shape{
		id           = next_id^,
		kind         = d.Freehand{points = pts_storage[p_idx][:]},
		stroke       = {0.9, 0.7, 0.25, 0.8},
		stroke_width = 2.0,
	})
	next_id^ += 1

	// 3. Label
	lbls := [8]string{"N0", "Box", "A1", "絵巻", "G7", "Pt", "L4", "Hi"}
	append(shapes, d.Shape{
		id           = next_id^,
		kind         = d.Text{origin = {gx + 4, gy + 4}, w = max(rw - 4, 24), h = 22, label = lbls[idx % len(lbls)]},
		stroke       = {0.95, 0.95, 0.98, 0.9},
		stroke_width = 1.0,
	})
	next_id^ += 1
}

make_offscreen_rect :: proc(id: u64, side: int, rng: ^Rng) -> d.Shape {
	x, y: f32
	rw := f32(rng_f64(rng, 20, 90))
	rh := f32(rng_f64(rng, 16, 60))
	switch side & 3 {
	case 0: // left of [0, LW)
		x = f32(rng_f64(rng, -2400, -120))
		y = f32(rng_f64(rng, -200, LH + 200))
	case 1: // right of [0, LW)
		x = f32(rng_f64(rng, LW + 40, LW + 2400))
		y = f32(rng_f64(rng, -200, LH + 200))
	case 2: // above [0, LH)
		x = f32(rng_f64(rng, -200, LW + 200))
		y = f32(rng_f64(rng, -1800, -100))
	case 3: // below [0, LH)
		x = f32(rng_f64(rng, -200, LW + 200))
		y = f32(rng_f64(rng, LH + 40, LH + 1800))
	}
	return d.Shape{
		id           = id,
		kind         = d.Rect{{x, y}, {x + rw, y + rh}},
		stroke       = {0.7, 0.3, 0.3, 0.7},
		fill         = {true, {0.25, 0.45, 0.75, 0.38}},
		stroke_width = 1.5,
	}
}

make_disjoint_label :: proc(id: u64, side: int, rng: ^Rng) -> d.Shape {
	x, y: f32
	switch side & 3 {
	case 0:
		x = f32(rng_f64(rng, -1200, -140))
		y = f32(rng_f64(rng, 0, LH))
	case 1:
		x = f32(rng_f64(rng, LW + 60, LW + 1200))
		y = f32(rng_f64(rng, 0, LH))
	case 2:
		x = f32(rng_f64(rng, 0, LW))
		y = f32(rng_f64(rng, -900, -80))
	case 3:
		x = f32(rng_f64(rng, 0, LW))
		y = f32(rng_f64(rng, LH + 60, LH + 900))
	}
	return d.Shape{
		id           = id,
		kind         = d.Text{origin = {x, y}, w = 80, h = 22, label = "Disj"},
		stroke       = {0.9, 0.9, 0.9, 0.9},
		stroke_width = 1.0,
	}
}

// Wide box intersecting [0, LW) x [0, LH), with short text placed far left so ink misses clip.
make_wide_offink_label :: proc(id: u64, rng: ^Rng) -> d.Shape {
	ox := f32(rng_f64(rng, -260, -90))
	oy := f32(rng_f64(rng, 10, LH - 30))
	w := f32(-ox + f32(rng_f64(rng, 40, 260))) // extends well into [0, LW)
	return d.Shape{
		id           = id,
		kind         = d.Text{origin = {ox, oy}, w = w, h = 22, label = "Off"},
		stroke       = {0.9, 0.85, 0.8, 0.9},
		stroke_width = 1.0,
	}
}

build_scene :: proc(cid: Case_Id) -> (sc: Scene, ok: bool) {
	rng := rng_init(SEED + u64(cid) * 1009)
	shapes := make([dynamic]d.Shape, 0, 12000)
	defer delete(shapes)
	// Fixed-capacity backing for Freehand points before canvas_restore deep-copies them.
	pts_storage := make([dynamic][3]d.Pt, 0, 2048)
	defer delete(pts_storage)
	// Reserve up front so slices into pts_storage stay valid before canvas_restore!
	reserve(&pts_storage, 2048)

	next_id: u64 = 1
	sel_id: u64 = 0

	switch cid {
	case .Visible_Control, .Ready_Reencode_Visible:
		for g in 0 ..< 128 {
			if g == 42 {sel_id = next_id}
			append_visible_group(&shapes, &pts_storage, &next_id, &rng, 0, 0, LW, LH, g)
		}
		sc.has_preview = true
		sc.preview = di.Preview{kind = d.Line{{40, 40}, {LW - 40, LH - 40}}, stroke = {1, 0.85, 0.2, 0.75}, stroke_width = 3.0}
		append(&sc.cameras, d.Canvas_Camera{0, 0, 1})

	case .Visible_Rects:
		for g in 0 ..< 256 {
			gx := f32(rng_f64(&rng, 4, LW - 100))
			gy := f32(rng_f64(&rng, 4, LH - 60))
			rw := f32(rng_f64(&rng, 20, 90))
			rh := f32(rng_f64(&rng, 16, 54))
			append(&shapes, d.Shape{
				id           = next_id,
				kind         = d.Rect{{gx, gy}, {gx + rw, gy + rh}},
				stroke       = {0.8, 0.8, 0.8, 0.8},
				fill         = {true, {f32((g % 7) + 1) / 8, 0.4, 0.7, 0.35}},
				stroke_width = 1.5,
			})
			next_id += 1
		}
		append(&sc.cameras, d.Canvas_Camera{0, 0, 1})

	case .Dense_Misses, .Ready_Reencode_Dense:
		// 128 visible groups intermixed with 8,192 offscreen rects (64 per group),
		// 512 disjoint labels (4 per group), and 256 wide off-ink labels (2 per group).
		for g in 0 ..< 128 {
			if g == 42 {sel_id = next_id}
			append_visible_group(&shapes, &pts_storage, &next_id, &rng, 0, 0, LW, LH, g)
			for r in 0 ..< 64 {
				append(&shapes, make_offscreen_rect(next_id, g * 64 + r, &rng))
				next_id += 1
			}
			for dl in 0 ..< 4 {
				append(&shapes, make_disjoint_label(next_id, g * 4 + dl, &rng))
				next_id += 1
			}
			for wl in 0 ..< 2 {
				_ = wl
				append(&shapes, make_wide_offink_label(next_id, &rng))
				next_id += 1
			}
		}
		sc.has_preview = true
		sc.preview = di.Preview{kind = d.Line{{40, 40}, {LW - 40, LH - 40}}, stroke = {1, 0.85, 0.2, 0.75}, stroke_width = 3.0}
		append(&sc.cameras, d.Canvas_Camera{0, 0, 1})

	case .Dense_Fills_Only:
		for g in 0 ..< 128 {
			if g == 42 {sel_id = next_id}
			append_visible_group(&shapes, &pts_storage, &next_id, &rng, 0, 0, LW, LH, g)
			for r in 0 ..< 64 {
				append(&shapes, make_offscreen_rect(next_id, g * 64 + r, &rng))
				next_id += 1
			}
		}
		sc.has_preview = true
		sc.preview = di.Preview{kind = d.Line{{40, 40}, {LW - 40, LH - 40}}, stroke = {1, 0.85, 0.2, 0.75}, stroke_width = 3.0}
		append(&sc.cameras, d.Canvas_Camera{0, 0, 1})

	case .Dense_Labels_Only:
		for g in 0 ..< 128 {
			if g == 42 {sel_id = next_id}
			append_visible_group(&shapes, &pts_storage, &next_id, &rng, 0, 0, LW, LH, g)
			for dl in 0 ..< 4 {
				append(&shapes, make_disjoint_label(next_id, g * 4 + dl, &rng))
				next_id += 1
			}
			for wl in 0 ..< 2 {
				_ = wl
				append(&shapes, make_wide_offink_label(next_id, &rng))
				next_id += 1
			}
		}
		sc.has_preview = true
		sc.preview = di.Preview{kind = d.Line{{40, 40}, {LW - 40, LH - 40}}, stroke = {1, 0.85, 0.2, 0.75}, stroke_width = 3.0}
		append(&sc.cameras, d.Canvas_Camera{0, 0, 1})

	case .Scroll:
		// 1,024 mixed groups tiled over a 3840 x 2560 world (4x4 logical canvases),
		// including wider text boxes and crossing strokes.
		world_w := LW * 4.0
		world_h := LH * 4.0
		for g in 0 ..< 1024 {
			if g == 317 {sel_id = next_id}
			tx := f64(g % 32) * (world_w / 32.0)
			ty := f64(g / 32) * (world_h / 32.0)
			gx := f32(tx + rng_f64(&rng, -20, 80))
			gy := f32(ty + rng_f64(&rng, -15, 50))
			rw := f32(rng_f64(&rng, 36, 140))
			rh := f32(rng_f64(&rng, 24, 72))
			append(&shapes, d.Shape{
				id           = next_id,
				kind         = d.Rect{{gx, gy}, {gx + rw, gy + rh}},
				stroke       = {0.8, 0.5, 0.3, 0.85},
				fill         = {true, {f32(rng_f64(&rng, 0.2, 0.8)), 0.45, 0.75, 0.36}},
				stroke_width = 2.0,
			})
			next_id += 1

			p_idx := len(pts_storage)
			append(&pts_storage, [3]d.Pt{
				{gx - 30, gy + 10},
				{gx + rw * 0.5, gy - 25},
				{gx + rw + 30, gy + rh + 20},
			})
			append(&shapes, d.Shape{
				id           = next_id,
				kind         = d.Freehand{points = pts_storage[p_idx][:]},
				stroke       = {0.3, 0.85, 0.65, 0.8},
				stroke_width = 2.5,
			})
			next_id += 1

			// Wide label box (280pt wide, short text) so panning right leaves ink offscreen while box intersects.
			lbls := [6]string{"S0", "Node", "絵巻", "Item", "P3", "Row"}
			append(&shapes, d.Shape{
				id           = next_id,
				kind         = d.Text{origin = {gx, gy + 4}, w = 280, h = 24, label = lbls[g % len(lbls)]},
				stroke       = {0.95, 0.95, 0.95, 0.9},
				stroke_width = 1.0,
			})
			next_id += 1
		}
		sc.has_preview = true
		sc.preview = di.Preview{kind = d.Line{{200, 150}, {3400, 2200}}, stroke = {1, 0.8, 0.2, 0.6}, stroke_width = 2.5}

		// 32 fractional pans: 16 forward across the 4x4 canvas, then 16 backward on a parallel track.
		for k in 0 ..< SCROLL_POSITIONS {
			if k < 16 {
				t := f32(k) / 15.0
				px := 37.35 + t * f32(world_w - LW - 74.7)
				py := 29.65 + t * f32(world_h - LH - 59.3)
				append(&sc.cameras, d.Canvas_Camera{px, py, 1.0})
			} else {
				t := f32(31 - k) / 15.0
				px := 81.25 + t * f32(world_w - LW - 162.5)
				py := f32(world_h - LH - 43.75) - t * f32(world_h - LH - 87.5)
				append(&sc.cameras, d.Canvas_Camera{px, py, 1.0})
			}
		}
	}

	err, _ := d.canvas_restore(&sc.doc, 1, "bench", sc.cameras[0], shapes[:])
	if err != .None {
		fmt.eprintfln("canvas_restore failed: %v", err)
		return
	}
	if sel_id != 0 {
		sc.doc.selected_id = {true, sel_id}
	}
	pv_ptr := &sc.preview if sc.has_preview else nil
	sc.hash = hash_scene(&sc.doc, pv_ptr, sc.cameras[:])
	return sc, true
}

// ---------------------------------------------------------------------------------------
// Execution helpers: BGRA parity, memory audit, and timed AB/BA samples.
// ---------------------------------------------------------------------------------------

align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

Sample :: struct {
	prep_ms:     f64,
	pass_ms:     f64,
	enc_ms:      f64,
	teardown_ms: f64,
	gpu_ms:      f64,
	complete:    bool,
	timed:       bool,
	bad_ts:      bool,
	ticket_nz:   bool,
}

Mem_Report :: struct {
	live_after_prep: i64,
	peak_bytes:      i64,
	post_destroy:    i64,
	allocs:          u64,
	mtl_delta:       i64,
	mtl_post_delta:  i64,
}

run_parity_one :: proc(
	h: ^Host,
	ta, tb: ^MTL.Texture,
	target: paths.Target,
	sc: ^Scene,
	cam: d.Canvas_Camera,
	clear: MTL.ClearColor,
) -> (
	ok: bool,
) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	w, h_px := target.pixels.x, target.pixels.y
	stride := align256(4 * w)
	buf_a := h.renderer.device->newBufferWithLength(NS.UInteger(stride * h_px), MTL.ResourceOptions{})
	buf_b := h.renderer.device->newBufferWithLength(NS.UInteger(stride * h_px), MTL.ResourceOptions{})
	defer if buf_a != nil {buf_a->release()}
	defer if buf_b != nil {buf_b->release()}
	if buf_a == nil || buf_b == nil {return false}

	pv := &sc.preview if sc.has_preview else nil
	vp := metal.Rect{0, 0, target.logical.x, target.logical.y}

	// Base
	fb: base.Frame
	defer base.frame_destroy(&fb)
	bp := base.Painters{renderer = &h.renderer, paths_painter = &h.pp, text_painter = &h.tp}
	bin := base.Prepare_Input{doc = &sc.doc, preview = pv, camera = cam, viewport = vp, clip = vp, target = target}
	berr := base.frame_prepare(&fb, bp, bin)

	// Cand
	fc: cand.Frame
	defer cand.frame_destroy(&fc)
	cp := cand.Painters{renderer = &h.renderer, paths_painter = &h.pp, text_painter = &h.tp}
	cin := cand.Prepare_Input{doc = &sc.doc, preview = pv, camera = cam, viewport = vp, clip = vp, target = target}
	cerr := cand.frame_prepare(&fc, cp, cin)

	if u8(berr) != u8(cerr) || berr != .None {
		fmt.eprintfln("  parity: prepare error mismatch base=%v cand=%v", berr, cerr)
		return false
	}

	// Encode Base + blit
	b_sub: base.Submission
	{
		rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
		att := rpd->colorAttachments()->object(0)
		att->setTexture(ta)
		att->setLoadAction(.Clear)
		att->setStoreAction(.Store)
		att->setClearColor(clear)
		cmd := h.renderer.queue->commandBuffer()
		if cmd == nil {return false}
		if text.validate_pass_descriptor(&h.tp, cmd, rpd, ta, target.logical, true, clear) != .None {return false}
		enc := cmd->renderCommandEncoderWithDescriptor(rpd)
		if enc == nil {return false}
		enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h_px), 0, 1})
		enc->setScissorRect(MTL.ScissorRect{0, 0, NS.UInteger(w), NS.UInteger(h_px)})
		be: base.Error
		b_sub, be = base.frame_encode(&fb, enc, ta, target)
		enc->endEncoding()
		if be != .None {
			fmt.eprintfln("  parity: base encode failed: %v", be)
			return false
		}
		blit := cmd->blitCommandEncoder()
		blit->copyFromTexture(ta, 0, 0, {0, 0, 0}, {NS.UInteger(w), NS.UInteger(h_px), 1}, buf_a, 0, NS.UInteger(stride), NS.UInteger(stride * h_px))
		blit->endEncoding()
		cmd->commit()
		cmd->waitUntilCompleted()
		if cmd->status() != .Completed {return false}
		if b_sub.frame != nil {
			if base.frame_done(b_sub) != .None {return false}
		}
	}

	// Encode Cand + blit
	c_sub: cand.Submission
	{
		rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
		att := rpd->colorAttachments()->object(0)
		att->setTexture(tb)
		att->setLoadAction(.Clear)
		att->setStoreAction(.Store)
		att->setClearColor(clear)
		cmd := h.renderer.queue->commandBuffer()
		if cmd == nil {return false}
		if text.validate_pass_descriptor(&h.tp, cmd, rpd, tb, target.logical, true, clear) != .None {return false}
		enc := cmd->renderCommandEncoderWithDescriptor(rpd)
		if enc == nil {return false}
		enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h_px), 0, 1})
		enc->setScissorRect(MTL.ScissorRect{0, 0, NS.UInteger(w), NS.UInteger(h_px)})
		ce: cand.Error
		c_sub, ce = cand.frame_encode(&fc, enc, tb, target)
		enc->endEncoding()
		if ce != .None {
			fmt.eprintfln("  parity: cand encode failed: %v", ce)
			return false
		}
		blit := cmd->blitCommandEncoder()
		blit->copyFromTexture(tb, 0, 0, {0, 0, 0}, {NS.UInteger(w), NS.UInteger(h_px), 1}, buf_b, 0, NS.UInteger(stride), NS.UInteger(stride * h_px))
		blit->endEncoding()
		cmd->commit()
		cmd->waitUntilCompleted()
		if cmd->status() != .Completed {return false}
		if c_sub.frame != nil {
			if cand.frame_done(c_sub) != .None {return false}
		}
	}

	if (b_sub.serial != 0) != (c_sub.serial != 0) {
		fmt.eprintfln("  parity: ticket presence mismatch base=%d cand=%d", b_sub.serial, c_sub.serial)
		return false
	}

	sa := ([^]byte)(buf_a->contents())[:stride * h_px]
	sb := ([^]byte)(buf_b->contents())[:stride * h_px]
	clear_bgra := [4]byte{
		byte(math.round(clear.blue * 255)),
		byte(math.round(clear.green * 255)),
		byte(math.round(clear.red * 255)),
		byte(math.round(clear.alpha * 255)),
	}
	non_clear := 0
	ch_names := [4]string{"B", "G", "R", "A"}
	for y in 0 ..< h_px {
		row := y * stride
		for x in 0 ..< w {
			o := row + x * 4
			if sb[o] != clear_bgra[0] || sb[o + 1] != clear_bgra[1] ||
			   sb[o + 2] != clear_bgra[2] || sb[o + 3] != clear_bgra[3] {
				non_clear += 1
			}
			for ch in 0 ..< 4 {
				if sa[o + ch] != sb[o + ch] {
					fmt.eprintfln(
						"  parity: [BGRA=FAIL] first diff at (%d,%d) ch %s base=%d cand=%d cam=(%.2f,%.2f,%.2f)",
						x, y, ch_names[ch], sa[o + ch], sb[o + ch], cam.pan_x, cam.pan_y, cam.zoom,
					)
					return false
				}
			}
		}
	}
	if non_clear == 0 {
		fmt.eprintln("  parity: [BGRA=FAIL] unexpectedly blank image")
		return false
	}
	return true
}

measure_memory :: proc(
	h: ^Host,
	target: paths.Target,
	sc: ^Scene,
	cam: d.Canvas_Camera,
	route: Route,
) -> Mem_Report {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	ta: Track_Alloc
	track_init(&ta, context.allocator)
	defer track_destroy(&ta)
	alloc := track_allocator(&ta)

	pv := &sc.preview if sc.has_preview else nil
	vp := metal.Rect{0, 0, target.logical.x, target.logical.y}
	mtl_before := i64(h.renderer.device->currentAllocatedSize())

	rep: Mem_Report
	switch route {
	case .Base:
		f: base.Frame
		bp := base.Painters{renderer = &h.renderer, paths_painter = &h.pp, text_painter = &h.tp}
		in_ := base.Prepare_Input{doc = &sc.doc, preview = pv, camera = cam, viewport = vp, clip = vp, target = target}
		_ = base.frame_prepare(&f, bp, in_, alloc)
		rep.live_after_prep = ta.live_bytes
		rep.peak_bytes = ta.peak_bytes
		rep.allocs = ta.allocs
		rep.mtl_delta = i64(h.renderer.device->currentAllocatedSize()) - mtl_before
		_ = base.frame_destroy(&f)
		rep.post_destroy = ta.live_bytes
		rep.mtl_post_delta = i64(h.renderer.device->currentAllocatedSize()) - mtl_before
	case .Cand:
		f: cand.Frame
		cp := cand.Painters{renderer = &h.renderer, paths_painter = &h.pp, text_painter = &h.tp}
		in_ := cand.Prepare_Input{doc = &sc.doc, preview = pv, camera = cam, viewport = vp, clip = vp, target = target}
		_ = cand.frame_prepare(&f, cp, in_, alloc)
		rep.live_after_prep = ta.live_bytes
		rep.peak_bytes = ta.peak_bytes
		rep.allocs = ta.allocs
		rep.mtl_delta = i64(h.renderer.device->currentAllocatedSize()) - mtl_before
		_ = cand.frame_destroy(&f)
		rep.post_destroy = ta.live_bytes
		rep.mtl_post_delta = i64(h.renderer.device->currentAllocatedSize()) - mtl_before
	}
	return rep
}

run_timed_full :: proc(
	h: ^Host,
	tex: ^MTL.Texture,
	target: paths.Target,
	sc: ^Scene,
	cam: d.Canvas_Camera,
	clear: MTL.ClearColor,
	route: Route,
) -> (
	s: Sample,
) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	w, h_px := target.pixels.x, target.pixels.y
	pv := &sc.preview if sc.has_preview else nil
	vp := metal.Rect{0, 0, target.logical.x, target.logical.y}

	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(clear)
	cmd := h.renderer.queue->commandBuffer()
	if cmd == nil {return}

	switch route {
	case .Base:
		f: base.Frame
		bp := base.Painters{renderer = &h.renderer, paths_painter = &h.pp, text_painter = &h.tp}
		in_ := base.Prepare_Input{doc = &sc.doc, preview = pv, camera = cam, viewport = vp, clip = vp, target = target}

		t0 := time.tick_now()
		perr := base.frame_prepare(&f, bp, in_)
		t1 := time.tick_now()
		if perr != .None {return}
		s.prep_ms = time.duration_milliseconds(time.tick_diff(t0, t1))

		tp0 := time.tick_now()
		enc := cmd->renderCommandEncoderWithDescriptor(rpd)
		if enc == nil {
			_ = base.frame_destroy(&f)
			return
		}
		enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h_px), 0, 1})
		enc->setScissorRect(MTL.ScissorRect{0, 0, NS.UInteger(w), NS.UInteger(h_px)})
		tp1 := time.tick_now()

		te0 := time.tick_now()
		sub, eerr := base.frame_encode(&f, enc, tex, target)
		te1 := time.tick_now()

		tp2 := time.tick_now()
		enc->endEncoding()
		tp3 := time.tick_now()

		s.enc_ms = time.duration_milliseconds(time.tick_diff(te0, te1))
		s.pass_ms = time.duration_milliseconds(time.tick_diff(tp0, tp1)) + time.duration_milliseconds(time.tick_diff(tp2, tp3))
		s.ticket_nz = sub.serial != 0
		if eerr != .None {
			if sub.frame != nil {_ = base.frame_done(sub)}
			_ = base.frame_destroy(&f)
			return
		}

		cmd->commit()
		cmd->waitUntilCompleted()
		status := cmd->status()

		td0 := time.tick_now()
		if sub.frame != nil {_ = base.frame_done(sub)}
		_ = base.frame_destroy(&f)
		td1 := time.tick_now()
		s.teardown_ms = time.duration_milliseconds(time.tick_diff(td0, td1))

		if status != .Completed {return}
		s.complete = true

	case .Cand:
		f: cand.Frame
		cp := cand.Painters{renderer = &h.renderer, paths_painter = &h.pp, text_painter = &h.tp}
		in_ := cand.Prepare_Input{doc = &sc.doc, preview = pv, camera = cam, viewport = vp, clip = vp, target = target}

		t0 := time.tick_now()
		perr := cand.frame_prepare(&f, cp, in_)
		t1 := time.tick_now()
		if perr != .None {return}
		s.prep_ms = time.duration_milliseconds(time.tick_diff(t0, t1))

		tp0 := time.tick_now()
		enc := cmd->renderCommandEncoderWithDescriptor(rpd)
		if enc == nil {
			_ = cand.frame_destroy(&f)
			return
		}
		enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h_px), 0, 1})
		enc->setScissorRect(MTL.ScissorRect{0, 0, NS.UInteger(w), NS.UInteger(h_px)})
		tp1 := time.tick_now()

		te0 := time.tick_now()
		sub, eerr := cand.frame_encode(&f, enc, tex, target)
		te1 := time.tick_now()

		tp2 := time.tick_now()
		enc->endEncoding()
		tp3 := time.tick_now()

		s.enc_ms = time.duration_milliseconds(time.tick_diff(te0, te1))
		s.pass_ms = time.duration_milliseconds(time.tick_diff(tp0, tp1)) + time.duration_milliseconds(time.tick_diff(tp2, tp3))
		s.ticket_nz = sub.serial != 0
		if eerr != .None {
			if sub.frame != nil {_ = cand.frame_done(sub)}
			_ = cand.frame_destroy(&f)
			return
		}

		cmd->commit()
		cmd->waitUntilCompleted()
		status := cmd->status()

		td0 := time.tick_now()
		if sub.frame != nil {_ = cand.frame_done(sub)}
		_ = cand.frame_destroy(&f)
		td1 := time.tick_now()
		s.teardown_ms = time.duration_milliseconds(time.tick_diff(td0, td1))

		if status != .Completed {return}
		s.complete = true
	}

	g0 := f64(cmd->GPUStartTime())
	g1 := f64(cmd->GPUEndTime())
	if !math.is_nan(g0) && !math.is_inf(g0) && !math.is_nan(g1) && !math.is_inf(g1) && g0 > 0 && g1 > g0 {
		s.timed = true
		s.gpu_ms = (g1 - g0) * 1000.0
	} else {
		s.bad_ts = true
	}
	return
}

run_timed_reencode :: proc(
	h: ^Host,
	tex: ^MTL.Texture,
	target: paths.Target,
	fb: ^base.Frame,
	fc: ^cand.Frame,
	clear: MTL.ClearColor,
	route: Route,
) -> (
	s: Sample,
) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	w, h_px := target.pixels.x, target.pixels.y
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(clear)
	cmd := h.renderer.queue->commandBuffer()
	if cmd == nil {return}

	tp0 := time.tick_now()
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if enc == nil {return}
	enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h_px), 0, 1})
	enc->setScissorRect(MTL.ScissorRect{0, 0, NS.UInteger(w), NS.UInteger(h_px)})
	tp1 := time.tick_now()

	switch route {
	case .Base:
		te0 := time.tick_now()
		sub, eerr := base.frame_encode(fb, enc, tex, target)
		te1 := time.tick_now()
		tp2 := time.tick_now()
		enc->endEncoding()
		tp3 := time.tick_now()
		s.enc_ms = time.duration_milliseconds(time.tick_diff(te0, te1))
		s.pass_ms = time.duration_milliseconds(time.tick_diff(tp0, tp1)) + time.duration_milliseconds(time.tick_diff(tp2, tp3))
		s.ticket_nz = sub.serial != 0
		if eerr != .None {
			if sub.frame != nil {_ = base.frame_done(sub)}
			return
		}
		cmd->commit()
		cmd->waitUntilCompleted()
		status := cmd->status()
		td0 := time.tick_now()
		if sub.frame != nil {_ = base.frame_done(sub)}
		td1 := time.tick_now()
		s.teardown_ms = time.duration_milliseconds(time.tick_diff(td0, td1))
		if status != .Completed {return}
		s.complete = true
	case .Cand:
		te0 := time.tick_now()
		sub, eerr := cand.frame_encode(fc, enc, tex, target)
		te1 := time.tick_now()
		tp2 := time.tick_now()
		enc->endEncoding()
		tp3 := time.tick_now()
		s.enc_ms = time.duration_milliseconds(time.tick_diff(te0, te1))
		s.pass_ms = time.duration_milliseconds(time.tick_diff(tp0, tp1)) + time.duration_milliseconds(time.tick_diff(tp2, tp3))
		s.ticket_nz = sub.serial != 0
		if eerr != .None {
			if sub.frame != nil {_ = cand.frame_done(sub)}
			return
		}
		cmd->commit()
		cmd->waitUntilCompleted()
		status := cmd->status()
		td0 := time.tick_now()
		if sub.frame != nil {_ = cand.frame_done(sub)}
		td1 := time.tick_now()
		s.teardown_ms = time.duration_milliseconds(time.tick_diff(td0, td1))
		if status != .Completed {return}
		s.complete = true
	}

	g0 := f64(cmd->GPUStartTime())
	g1 := f64(cmd->GPUEndTime())
	if !math.is_nan(g0) && !math.is_inf(g0) && !math.is_nan(g1) && !math.is_inf(g1) && g0 > 0 && g1 > g0 {
		s.timed = true
		s.gpu_ms = (g1 - g0) * 1000.0
	} else {
		s.bad_ts = true
	}
	return
}

percentile :: proc(sorted: []f64, q: f64) -> f64 {
	if len(sorted) == 0 {return math.nan_f64()}
	i := int(math.ceil(q * f64(len(sorted)))) - 1
	return sorted[clamp(i, 0, len(sorted) - 1)]
}

parse_args :: proc(cfg: ^Config) -> bool {
	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		if i + 1 >= len(args) {
			fmt.eprintfln("missing value for %s", args[i])
			return false
		}
		switch args[i] {
		case "--mode":
			switch args[i + 1] {
			case "verify": cfg.verify_only = true
			case "bench":  cfg.verify_only = false
			case:
				fmt.eprintfln("bad --mode: %s", args[i + 1])
				return false
			}
		case "--scale":
			switch args[i + 1] {
			case "both": cfg.scale_mode = 0
			case "1":    cfg.scale_mode = 1
			case "2":    cfg.scale_mode = 2
			case:
				fmt.eprintfln("bad --scale: %s", args[i + 1])
				return false
			}
		case "--case":
			cfg.case_filter = args[i + 1]
		case "--warmup":
			v, ok := strconv.parse_int(args[i + 1])
			if !ok || v < 0 {return false}
			cfg.warmup = v
		case "--pairs":
			v, ok := strconv.parse_int(args[i + 1])
			if !ok || v <= 0 {return false}
			cfg.pairs = v
		case "--scroll-cycles":
			v, ok := strconv.parse_int(args[i + 1])
			if !ok || v <= 0 {return false}
			cfg.scroll_cycles = v
		case "--start":
			switch args[i + 1] {
			case "ab": cfg.start_ba = false
			case "ba": cfg.start_ba = true
			case: return false
			}
		case "--csv":
			cfg.csv_path = args[i + 1]
		case:
			fmt.eprintfln("unknown option: %s", args[i])
			return false
		}
		i += 1
	}
	return true
}

run :: proc() -> int {
	cfg := Config{
		verify_only   = false,
		scale_mode    = 0,
		case_filter   = "all",
		warmup        = 12,
		pairs         = 30,
		scroll_cycles = 10,
		start_ba      = false,
	}
	if !parse_args(&cfg) {return 2}

	h: Host
	if err := metal.renderer_init(&h.renderer); err != "" {
		fmt.eprintfln("renderer_init: %s", err)
		delete(err)
		return 1
	}
	defer metal.renderer_destroy(&h.renderer)
	if err := paths.painter_init(&h.pp, &h.renderer); err != .None {
		fmt.eprintfln("paths.painter_init: %v", err)
		return 1
	}
	defer paths.painter_destroy(&h.pp)
	if err := text.painter_init(&h.tp, &h.renderer); err != .None {
		fmt.eprintfln("text.painter_init: %v", err)
		return 1
	}
	defer text.painter_destroy(&h.tp)

	dev_name: string
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		dev_name = fmt.tprintf("%s", h.renderer.device->name()->odinString())
	}
	fmt.printfln(
		"device: %s | seed=%d logical=%.0fx%.0f mode=%s start=%s warmup=%d pairs=%d scroll_cycles=%d",
		dev_name, SEED, LW, LH,
		"verify" if cfg.verify_only else "bench",
		"ba" if cfg.start_ba else "ab",
		cfg.warmup, cfg.pairs, cfg.scroll_cycles,
	)

	csv_buf: strings.Builder
	strings.builder_init(&csv_buf)
	defer strings.builder_destroy(&csv_buf)
	if len(cfg.csv_path) > 0 {
		strings.write_string(&csv_buf, "scale,case,cycle,pos,order,base_prep_ms,cand_prep_ms,base_enc_ms,cand_enc_ms,base_pass_ms,cand_pass_ms,base_td_ms,cand_td_ms,base_gpu_ms,cand_gpu_ms\n")
	}

	scales_all := [2]int{1, 2}
	scales := scales_all[:]
	if cfg.scale_mode == 1 {scales = scales_all[0:1]}
	if cfg.scale_mode == 2 {scales = scales_all[1:2]}

	cases := [?]Case_Id{
		.Visible_Control,
		.Visible_Rects,
		.Dense_Misses,
		.Dense_Fills_Only,
		.Dense_Labels_Only,
		.Scroll,
		.Ready_Reencode_Dense,
		.Ready_Reencode_Visible,
	}

	clear := MTL.ClearColor{0.12, 0.14, 0.18, 1}
	any_ran := false

	for factor in scales {
		W, H := int(LW) * factor, int(LH) * factor
		target := paths.Target{logical = {LW, LH}, pixels = {W, H}}

		ta, tb: ^MTL.Texture
		{
			pool := NS.AutoreleasePool.alloc()->init()
			defer pool->drain()
			td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(W), NS.UInteger(H), false)
			td->setUsage({.RenderTarget})
			td->setStorageMode(.Private)
			ta = h.renderer.device->newTextureWithDescriptor(td)
			tb = h.renderer.device->newTextureWithDescriptor(td)
		}
		if ta == nil || tb == nil {
			if ta != nil {ta->release()}
			if tb != nil {tb->release()}
			fmt.eprintln("target texture allocation failed")
			return 1
		}
		defer ta->release()
		defer tb->release()

		fmt.printfln("\n=== scale %dx (%dx%d pixels) ===", factor, W, H)

		for cid in cases {
			cname := case_name(cid)
			if cfg.case_filter != "all" && cfg.case_filter != cname {continue}
			any_ran = true

			sc, sc_ok := build_scene(cid)
			if !sc_ok {return 1}
			defer scene_destroy(&sc)

			// 1. Parity across every camera position (independent targets ta, tb).
			for cam, pos in sc.cameras {
				if !run_parity_one(&h, ta, tb, target, &sc, cam, clear) {
					fmt.eprintfln("case=%s scale=%dx pos=%d FAILED BGRA parity", cname, factor, pos)
					return 1
				}
			}

			// 2. Untimed memory & Metal allocation audit (on first camera position).
			mem_b := measure_memory(&h, target, &sc, sc.cameras[0], .Base)
			mem_c := measure_memory(&h, target, &sc, sc.cameras[0], .Cand)
			if mem_b.post_destroy != 0 || mem_c.post_destroy != 0 {
				fmt.eprintfln("case=%s scale=%dx LEAK post_destroy base=%d cand=%d", cname, factor, mem_b.post_destroy, mem_c.post_destroy)
				return 1
			}

			fmt.printfln(
				"case=%-22s [BGRA=OK] hash=%016x shapes=%d cams=%d | mem_live(B/C)=%d/%d peak(B/C)=%d/%d allocs(B/C)=%d/%d mtl_delta(B/C)=%d/%d post(B/C)=%d/%d",
				cname, sc.hash, len(d.shapes(&sc.doc)), len(sc.cameras),
				mem_b.live_after_prep, mem_c.live_after_prep,
				mem_b.peak_bytes, mem_c.peak_bytes,
				mem_b.allocs, mem_c.allocs,
				mem_b.mtl_delta, mem_c.mtl_delta,
				mem_b.post_destroy, mem_c.post_destroy,
			)

			if cfg.verify_only {continue}

			// 3. Timed AB/BA loop on independent targets ta (base) and tb (cand), zero readback blits.
			b_prep, c_prep, b_enc, c_enc, b_tot, c_tot, b_gpu, c_gpu, d_tot, d_enc, d_gpu: [dynamic]f64
			defer {
				delete(b_prep); delete(c_prep)
				delete(b_enc);  delete(c_enc)
				delete(b_tot);  delete(c_tot)
				delete(b_gpu);  delete(c_gpu)
				delete(d_tot);  delete(d_enc); delete(d_gpu)
			}

			failed, bad_ts := 0, 0
			is_reencode := cid == .Ready_Reencode_Dense || cid == .Ready_Reencode_Visible

			if is_reencode {
				fb: base.Frame
				fc: cand.Frame
				defer base.frame_destroy(&fb)
				defer cand.frame_destroy(&fc)
				pv := &sc.preview if sc.has_preview else nil
				vp := metal.Rect{0, 0, target.logical.x, target.logical.y}
				if base.frame_prepare(&fb, {&h.renderer, &h.pp, &h.tp}, {&sc.doc, pv, sc.cameras[0], vp, vp, target}) != .None {return 1}
				if cand.frame_prepare(&fc, {&h.renderer, &h.pp, &h.tp}, {&sc.doc, pv, sc.cameras[0], vp, vp, target}) != .None {return 1}

				total := cfg.warmup + cfg.pairs
				for iter in 0 ..< total {
					ba := ((iter % 2) == 1) != cfg.start_ba
					order := [2]Route{.Cand, .Base} if ba else [2]Route{.Base, .Cand}
					res: [Route]Sample
					for rt in order {
						tex := ta if rt == .Base else tb
						res[rt] = run_timed_reencode(&h, tex, target, &fb, &fc, clear, rt)
					}
					if iter < cfg.warmup {continue}
					if !res[.Base].complete || !res[.Cand].complete {failed += 1; continue}
					if !res[.Base].timed || !res[.Cand].timed {bad_ts += 1; continue}
					append(&b_prep, 0); append(&c_prep, 0)
					append(&b_enc, res[.Base].enc_ms); append(&c_enc, res[.Cand].enc_ms)
					append(&b_tot, res[.Base].enc_ms); append(&c_tot, res[.Cand].enc_ms)
					append(&b_gpu, res[.Base].gpu_ms); append(&c_gpu, res[.Cand].gpu_ms)
					append(&d_enc, res[.Cand].enc_ms - res[.Base].enc_ms)
					append(&d_tot, res[.Cand].enc_ms - res[.Base].enc_ms)
					append(&d_gpu, res[.Cand].gpu_ms - res[.Base].gpu_ms)
					if len(cfg.csv_path) > 0 {
						fmt.sbprintfln(
							&csv_buf, "%d,%s,%d,0,%s,0,0,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f",
							factor, cname, iter - cfg.warmup, "BA" if ba else "AB",
							res[.Base].enc_ms, res[.Cand].enc_ms,
							res[.Base].pass_ms, res[.Cand].pass_ms,
							res[.Base].teardown_ms, res[.Cand].teardown_ms,
							res[.Base].gpu_ms, res[.Cand].gpu_ms,
						)
					}
				}
			} else if cid == .Scroll {
				// 1 full warmup scroll cycle + cfg.scroll_cycles measured cycles across all 32 positions.
				total_cycles := 1 + cfg.scroll_cycles
				for cyc in 0 ..< total_cycles {
					for cam, pos in sc.cameras {
						pair_idx := cyc * len(sc.cameras) + pos
						ba := ((pair_idx % 2) == 1) != cfg.start_ba
						order := [2]Route{.Cand, .Base} if ba else [2]Route{.Base, .Cand}
						res: [Route]Sample
						for rt in order {
							tex := ta if rt == .Base else tb
							res[rt] = run_timed_full(&h, tex, target, &sc, cam, clear, rt)
						}
						if cyc == 0 {continue}
						if !res[.Base].complete || !res[.Cand].complete {failed += 1; continue}
						if !res[.Base].timed || !res[.Cand].timed {bad_ts += 1; continue}
						bt := res[.Base].prep_ms + res[.Base].enc_ms
						ct := res[.Cand].prep_ms + res[.Cand].enc_ms
						append(&b_prep, res[.Base].prep_ms); append(&c_prep, res[.Cand].prep_ms)
						append(&b_enc, res[.Base].enc_ms);   append(&c_enc, res[.Cand].enc_ms)
						append(&b_tot, bt);                  append(&c_tot, ct)
						append(&b_gpu, res[.Base].gpu_ms);   append(&c_gpu, res[.Cand].gpu_ms)
						append(&d_enc, res[.Cand].enc_ms - res[.Base].enc_ms)
						append(&d_tot, ct - bt)
						append(&d_gpu, res[.Cand].gpu_ms - res[.Base].gpu_ms)
						if len(cfg.csv_path) > 0 {
							fmt.sbprintfln(
								&csv_buf, "%d,%s,%d,%d,%s,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f",
								factor, cname, cyc - 1, pos, "BA" if ba else "AB",
								res[.Base].prep_ms, res[.Cand].prep_ms,
								res[.Base].enc_ms, res[.Cand].enc_ms,
								res[.Base].pass_ms, res[.Cand].pass_ms,
								res[.Base].teardown_ms, res[.Cand].teardown_ms,
								res[.Base].gpu_ms, res[.Cand].gpu_ms,
							)
						}
					}
				}
			} else {
				total := cfg.warmup + cfg.pairs
				for iter in 0 ..< total {
					ba := ((iter % 2) == 1) != cfg.start_ba
					order := [2]Route{.Cand, .Base} if ba else [2]Route{.Base, .Cand}
					res: [Route]Sample
					for rt in order {
						tex := ta if rt == .Base else tb
						res[rt] = run_timed_full(&h, tex, target, &sc, sc.cameras[0], clear, rt)
					}
					if iter < cfg.warmup {continue}
					if !res[.Base].complete || !res[.Cand].complete {failed += 1; continue}
					if !res[.Base].timed || !res[.Cand].timed {bad_ts += 1; continue}
					bt := res[.Base].prep_ms + res[.Base].enc_ms
					ct := res[.Cand].prep_ms + res[.Cand].enc_ms
					append(&b_prep, res[.Base].prep_ms); append(&c_prep, res[.Cand].prep_ms)
					append(&b_enc, res[.Base].enc_ms);   append(&c_enc, res[.Cand].enc_ms)
					append(&b_tot, bt);                  append(&c_tot, ct)
					append(&b_gpu, res[.Base].gpu_ms);   append(&c_gpu, res[.Cand].gpu_ms)
					append(&d_enc, res[.Cand].enc_ms - res[.Base].enc_ms)
					append(&d_tot, ct - bt)
					append(&d_gpu, res[.Cand].gpu_ms - res[.Base].gpu_ms)
					if len(cfg.csv_path) > 0 {
						fmt.sbprintfln(
							&csv_buf, "%d,%s,%d,0,%s,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f",
							factor, cname, iter - cfg.warmup, "BA" if ba else "AB",
							res[.Base].prep_ms, res[.Cand].prep_ms,
							res[.Base].enc_ms, res[.Cand].enc_ms,
							res[.Base].pass_ms, res[.Cand].pass_ms,
							res[.Base].teardown_ms, res[.Cand].teardown_ms,
							res[.Base].gpu_ms, res[.Cand].gpu_ms,
						)
					}
				}
			}

			if failed > 0 || bad_ts > 0 || len(d_tot) == 0 {
				fmt.eprintfln("  ERROR: incomplete/untimed pairs fail=%d bad_ts=%d valid=%d", failed, bad_ts, len(d_tot))
				return 1
			}

			slice.sort(b_prep[:]); slice.sort(c_prep[:])
			slice.sort(b_enc[:]);  slice.sort(c_enc[:])
			slice.sort(b_tot[:]);  slice.sort(c_tot[:])
			slice.sort(b_gpu[:]);  slice.sort(c_gpu[:])
			slice.sort(d_tot[:]);  slice.sort(d_enc[:]); slice.sort(d_gpu[:])

			bt_med := percentile(b_tot[:], 0.5); ct_med := percentile(c_tot[:], 0.5)
			dt_med := percentile(d_tot[:], 0.5)
			dt_pct := (dt_med / bt_med * 100.0) if bt_med > 0 else 0

			be_med := percentile(b_enc[:], 0.5); ce_med := percentile(c_enc[:], 0.5)
			de_med := percentile(d_enc[:], 0.5)
			de_pct := (de_med / be_med * 100.0) if be_med > 0 else 0

			bg_med := percentile(b_gpu[:], 0.5); cg_med := percentile(c_gpu[:], 0.5)
			dg_med := percentile(d_gpu[:], 0.5)
			dg_pct := (dg_med / bg_med * 100.0) if bg_med > 0 else 0

			fmt.printfln(
				"  PREP+ENC(ms) [n=%d]: base med=%.4f p95=%.4f | cand med=%.4f p95=%.4f | delta med=%+.4f (%+.2f%%)",
				len(d_tot), bt_med, percentile(b_tot[:], 0.95), ct_med, percentile(c_tot[:], 0.95), dt_med, dt_pct,
			)
			fmt.printfln(
				"  PREP(ms):     base med=%.4f p95=%.4f | cand med=%.4f p95=%.4f",
				percentile(b_prep[:], 0.5), percentile(b_prep[:], 0.95), percentile(c_prep[:], 0.5), percentile(c_prep[:], 0.95),
			)
			fmt.printfln(
				"  ENCODE(ms):   base med=%.4f p95=%.4f | cand med=%.4f p95=%.4f | delta med=%+.4f (%+.2f%%)",
				be_med, percentile(b_enc[:], 0.95), ce_med, percentile(c_enc[:], 0.95), de_med, de_pct,
			)
			fmt.printfln(
				"  GPU(ms):      base med=%.4f p95=%.4f | cand med=%.4f p95=%.4f | delta med=%+.4f (%+.2f%%)",
				bg_med, percentile(b_gpu[:], 0.95), cg_med, percentile(c_gpu[:], 0.95), dg_med, dg_pct,
			)
		}
	}

	if !any_ran {
		fmt.eprintfln("no matching case for --case %s", cfg.case_filter)
		return 2
	}
	if len(cfg.csv_path) > 0 {
		werr := os.write_entire_file(cfg.csv_path, transmute([]u8)strings.to_string(csv_buf))
		if werr != nil {
			fmt.eprintfln("failed to write csv %s: %v", cfg.csv_path, werr)
			return 1
		}
	}
	return 0
}

main :: proc() {
	os.exit(run())
}
