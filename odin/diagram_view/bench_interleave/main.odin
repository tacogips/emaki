#+build darwin
package main

// Offscreen A/B benchmark for `odin/diagram_view` comparing the scalar production
// `dv.view_encode` (A) against the evaluated 127-sprite batched candidate (B) on the exact
// same prepared `View` generation, device, queue, target and textures.
//
// Build and run from checkout root:
//   odin build odin/diagram_view/bench_interleave -vet -o:speed -out:.raven/diagram-interleave-bench
//   env MTL_DEBUG_LAYER=0 .raven/diagram-interleave-bench [--scale 1|2|both] [--case all|<name>]
//       [--warmup 30] [--pairs 120] [--raw-dir .raven/raw-run1]
//
// Prebuilt preparation, BGRA readback parity verification, and instrumented counting /
// memory checks run outside timing. Timing uses warmed AB/BA alternating pairs, one
// command buffer per sample, no readback blit during timing.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import dg "../../diagram"
import dv ".."
import metal "../../../vendor/gekko/metal"
import paths "../../../vendor/gekko/paths"
import text "../../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

LW :: 800.0
LH :: 600.0
DENSE_TARGET_SPRITES :: 260

Route :: enum {
	Scalar_A,
	Batched_B,
}

Case_Id :: enum {
	Dense_Labels,
	Singleton_Spans,
	Mixed_Spans,
	Geometry_Only,
}

case_name :: proc(c: Case_Id) -> string {
	switch c {
	case .Dense_Labels:    return "dense-labels"
	case .Singleton_Spans: return "singleton-spans"
	case .Mixed_Spans:     return "mixed-spans"
	case .Geometry_Only:   return "geometry-only"
	}
	return "unknown"
}

Config :: struct {
	scale_mode:  int, // 0 = both, 1 = 1x, 2 = 2x
	case_filter: string,
	warmup:      int,
	pairs:       int,
	raw_dir:     string,
}

Host :: struct {
	renderer:     metal.Renderer,
	path_painter: paths.Painter,
	text_painter: text.Painter,
	view:         dv.View,
}

Span_Histogram :: struct {
	quad_spans:         int,
	path_spans:         int,
	sprite_spans:       int,
	total_quads:        int,
	total_paths:        int,
	total_sprites:      int,
	sprite_len_1:       int,
	sprite_len_2_127:   int,
	sprite_len_gt_127:  int,
	sprite_min_len:     int,
	sprite_max_len:     int,
}

Encode_Counts :: struct {
	passes:         u64,
	quad_draws:     u64,
	path_draws:     u64,
	sprite_draws:   u64,
	sprite_uploads: u64,
	sprite_bytes:   u64,
}

Sample :: struct {
	cpu_ms:   f64,
	gpu_ms:   f64,
	complete: bool,
	timed:    bool,
	bad_ts:   bool,
}

Pair_Record :: struct {
	idx:    int,
	order:  string, // "AB" or "BA"
	a:      Sample,
	b:      Sample,
	cpu_dp: f64, // 100 * (B - A) / A
	gpu_dp: f64,
}

// ---------------------------------------------------------------------------------------
// Benchmark-only 127-sprite batched candidate mirroring `interleave-design.md`.
// Identical preflight, span traversal, full-scissor restoration and submission accounting
// as production scalar `dv.view_encode`.
// ---------------------------------------------------------------------------------------

SPRITE_BATCH_CAP :: 127

#assert(size_of(text.Sprite_Constants) == 32)
#assert(align_of(text.Sprite_Constants) == 16)
#assert(offset_of(text.Sprite_Constants, rect) == 0)
#assert(offset_of(text.Sprite_Constants, origin) == 16)
#assert(offset_of(text.Sprite_Constants, size) == 24)
#assert(size_of([SPRITE_BATCH_CAP]text.Sprite_Constants) == 4064)
#assert(size_of([SPRITE_BATCH_CAP]text.Sprite_Constants) < 4096)

view_usable_ref :: #force_inline proc(v: ^dv.View) -> bool {
	if v == nil || !v.ready || v.renderer == nil {return false}
	r := v.renderer
	if r.state != .Ready || r.device == nil || r.queue == nil {return false}
	if v.path_painter == nil || !v.path_painter.ready || v.path_painter.renderer != r {return false}
	if v.text_painter == nil || !v.text_painter.ready || v.text_painter.renderer != r || v.text_painter.pipeline == nil {return false}
	return true
}

to_error_paths_ref :: proc(e: paths.Error) -> dv.Error {
	switch e {
	case .None:        return .None
	case .Limit:       return .Limit
	case .Allocation:  return .Allocation
	case .Metal:       return .Metal
	case .Not_Ready:   return .Not_Ready
	case .Bad_Input, .Unsupported_Target, .Already_Initialized:
		return .Paths
	}
	return .Paths
}

emit_sprite_span_batched_candidate :: proc(enc: ^MTL.RenderCommandEncoder, ops: []dv.Sprite_Op) {
	consts: [SPRITE_BATCH_CAP]text.Sprite_Constants = ---
	off := 0
	rem := len(ops)
	for rem > 0 {
		k := min(rem, SPRITE_BATCH_CAP)
		chunk := ops[off:off + k]
		for j in 0 ..< k {consts[j] = chunk[j].consts}
		nbytes := k * size_of(text.Sprite_Constants)
		enc->setVertexBytes(([^]byte)(&consts[0])[:nbytes], 0)
		for j in 0 ..< k {
			op := &chunk[j]
			enc->setFragmentTexture(op.rec.sprite.texture, 0)
			enc->setScissorRect(
				MTL.ScissorRect {
					x = NS.UInteger(op.scissor[0]),
					y = NS.UInteger(op.scissor[1]),
					width = NS.UInteger(op.scissor[2] - op.scissor[0]),
					height = NS.UInteger(op.scissor[3] - op.scissor[1]),
				},
			)
			enc->drawPrimitives(.TriangleStrip, NS.UInteger(4 * j), 4)
		}
		off += k
		rem -= k
	}
}

view_encode_batched_candidate :: proc(v: ^dv.View, enc: ^MTL.RenderCommandEncoder, target: paths.Target) -> (sub: dv.Submission, err: dv.Error) {
	if !view_usable_ref(v) {return {}, .Not_Ready}
	f := v.current
	if f == nil {return {}, .Not_Ready}
	if enc == nil {return {}, .Bad_Input}
	if f.target != target {return {}, .Stale}
	if enc->device() != v.renderer.device {return {}, .Metal}
	if e := dv.validate_frame(v, f); e != .None {return {}, e}
	if len(f.spans) == 0 {return {}, .None}
	if perr := paths.validate_draws(v.path_painter, target, f.draws[:]); perr != .None {return {}, to_error_paths_ref(perr)}

	w, h := target.pixels.x, target.pixels.y
	full := MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(w), height = NS.UInteger(h)}
	enc->setScissorRect(full)
	for sp in f.spans {
		switch sp.kind {
		case .Quads:
			metal.emit_quads(v.renderer, enc, target.logical, target.pixels, f.quads[sp.first:sp.first + sp.count], nil)
		case .Paths:
			if perr := paths.emit_paths(v.path_painter, enc, target, f.draws[sp.first:sp.first + sp.count]); perr != .None {
				enc->setScissorRect(full)
				return {}, to_error_paths_ref(perr)
			}
		case .Sprites:
			enc->setRenderPipelineState(v.text_painter.pipeline)
			if sp.count == 1 {
				op := &f.sprites[sp.first]
				bytes := ([^]byte)(&op.consts)[:size_of(text.Sprite_Constants)]
				enc->setVertexBytes(bytes, 0)
				enc->setFragmentTexture(op.rec.sprite.texture, 0)
				enc->setScissorRect(
					MTL.ScissorRect {
						x = NS.UInteger(op.scissor[0]),
						y = NS.UInteger(op.scissor[1]),
						width = NS.UInteger(op.scissor[2] - op.scissor[0]),
						height = NS.UInteger(op.scissor[3] - op.scissor[1]),
					},
				)
				enc->drawPrimitives(.TriangleStrip, 0, 4)
			} else {
				#force_no_inline emit_sprite_span_batched_candidate(enc, f.sprites[sp.first:sp.first + sp.count])
			}
			enc->setScissorRect(full)
		}
	}
	enc->setScissorRect(full)
	f.in_flight += 1
	v.stats.encodes += 1
	return dv.Submission{frame = f}, .None
}

// Matched instrumented encoder run (outside timing) counting actual pass opens, draws by
// kind, sprite constant upload calls and constant bytes at issue sites.
encode_instrumented :: proc(
	v: ^dv.View,
	cmd: ^MTL.CommandBuffer,
	rpd: ^MTL.RenderPassDescriptor,
	target: paths.Target,
	clear: MTL.ClearColor,
	route: Route,
	counts: ^Encode_Counts,
) -> (sub: dv.Submission, ok: bool) {
	w, h := target.pixels.x, target.pixels.y
	att := rpd->colorAttachments()->object(0)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(clear)
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if enc == nil {return {}, false}
	counts.passes += 1
	enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h), 0, 1})

	f := v.current
	if f == nil || dv.validate_frame(v, f) != .None {
		enc->endEncoding()
		return {}, false
	}
	if len(f.spans) == 0 {
		enc->endEncoding()
		return {}, true
	}
	if paths.validate_draws(v.path_painter, target, f.draws[:]) != .None {
		enc->endEncoding()
		return {}, false
	}
	full := MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(w), height = NS.UInteger(h)}
	enc->setScissorRect(full)
	qstats: metal.Encode_Stats
	pstats: paths.Path_Stats
	for sp in f.spans {
		switch sp.kind {
		case .Quads:
			metal.emit_quads(v.renderer, enc, target.logical, target.pixels, f.quads[sp.first:sp.first + sp.count], &qstats)
		case .Paths:
			if paths.emit_paths(v.path_painter, enc, target, f.draws[sp.first:sp.first + sp.count], &pstats) != .None {
				enc->setScissorRect(full)
				enc->endEncoding()
				return {}, false
			}
		case .Sprites:
			enc->setRenderPipelineState(v.text_painter.pipeline)
			if route == .Scalar_A || sp.count == 1 {
				for i in sp.first ..< sp.first + sp.count {
					op := &f.sprites[i]
					nbytes := size_of(text.Sprite_Constants)
					enc->setVertexBytes(([^]byte)(&op.consts)[:nbytes], 0)
					counts.sprite_uploads += 1
					counts.sprite_bytes += u64(nbytes)
					enc->setFragmentTexture(op.rec.sprite.texture, 0)
					enc->setScissorRect(MTL.ScissorRect{
						x = NS.UInteger(op.scissor[0]),
						y = NS.UInteger(op.scissor[1]),
						width = NS.UInteger(op.scissor[2] - op.scissor[0]),
						height = NS.UInteger(op.scissor[3] - op.scissor[1]),
					})
					enc->drawPrimitives(.TriangleStrip, 0, 4)
					counts.sprite_draws += 1
				}
			} else {
				consts: [127]text.Sprite_Constants = ---
				off := sp.first
				rem := sp.count
				for rem > 0 {
					k := min(rem, 127)
					for j in 0 ..< k {consts[j] = f.sprites[off + j].consts}
					nbytes := k * size_of(text.Sprite_Constants)
					enc->setVertexBytes(([^]byte)(&consts[0])[:nbytes], 0)
					counts.sprite_uploads += 1
					counts.sprite_bytes += u64(nbytes)
					for j in 0 ..< k {
						op := &f.sprites[off + j]
						enc->setFragmentTexture(op.rec.sprite.texture, 0)
						enc->setScissorRect(MTL.ScissorRect{
							x = NS.UInteger(op.scissor[0]),
							y = NS.UInteger(op.scissor[1]),
							width = NS.UInteger(op.scissor[2] - op.scissor[0]),
							height = NS.UInteger(op.scissor[3] - op.scissor[1]),
						})
						enc->drawPrimitives(.TriangleStrip, NS.UInteger(4 * j), 4)
						counts.sprite_draws += 1
					}
					off += k
					rem -= k
				}
			}
			enc->setScissorRect(full)
		}
	}
	enc->setScissorRect(full)
	enc->endEncoding()
	counts.quad_draws += qstats.visible
	counts.path_draws += pstats.draws
	f.in_flight += 1
	v.stats.encodes += 1
	return dv.Submission{frame = f}, true
}

// ---------------------------------------------------------------------------------------
// Deterministic diagram fixtures matching the four required distributions.
// ---------------------------------------------------------------------------------------

LIT0 :: dg.Coord{lit = 0}
LIT100 :: dg.Coord{lit = 100}

rect_cmds := [5]dg.Path_Cmd {
	{kind = .Move_To, c = {LIT0, LIT0, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT100, LIT0, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT100, LIT100, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT0, LIT100, {}, {}, {}, {}}},
	{kind = .Close},
}
rect_paths := [1]dg.Path_Def{{w = i64(100), h = i64(100), fill = .Norm, no_stroke = false, cmds = rect_cmds[:]}}
rect_shapes := [1]dg.Shape_Def {
	{
		id = "rect",
		default_size = {100, 60},
		text_rect = dg.Text_Rect_Def{l = {lit = 0}, t = {lit = 0}, r = {is_var = true, name = "r"}, b = {is_var = true, name = "b"}},
		path_lst = rect_paths[:],
	},
}

Scene_Data :: struct {
	els:       [dynamic]dg.Element,
	conns:     [dynamic]dg.Connector,
	styles:    [dynamic]dv.Style_Entry,
	labels:    [dynamic]dv.Label_Entry,
	owned_str: [dynamic]string,
	doc:       dg.Diagram_Doc,
	cat:       dg.Shape_Catalog,
	side:      dv.Sidecar_Input,
}

scene_data_destroy :: proc(sd: ^Scene_Data) {
	for s in sd.owned_str {delete(s)}
	delete(sd.owned_str)
	delete(sd.els)
	delete(sd.conns)
	delete(sd.styles)
	delete(sd.labels)
}

make_multiline_label :: proc(sd: ^Scene_Data, prefix: string, lines: int) -> string {
	sb := strings.builder_make()
	for i in 0 ..< lines {
		if i > 0 {strings.write_byte(&sb, '\n')}
		fmt.sbprintf(&sb, "%s %03d αβ", prefix, i)
	}
	s := strings.to_string(sb)
	append(&sd.owned_str, s)
	return s
}

build_scene_data :: proc(cid: Case_Id) -> (sd: Scene_Data) {
	sd.cat = dg.Shape_Catalog{shapes = rect_shapes[:]}
	switch cid {
	case .Dense_Labels:
		// One large box holding a dense 260-line Unicode label (260 * 1.8 = 468pt < 560pt height).
		// Plus a second overlapping translucent box behind it so real diagram geometry is present.
		append(&sd.els, dg.Element{id = "bg", shape = "rect", x = 16, y = 16, w = 260, h = 200, z = "000"})
		append(&sd.styles, dv.Style_Entry{id = "bg", fields = dv.Style_Fields{fill = "#dbeafe", stroke = "#1d4ed8", opacity = 0.55}})
		append(&sd.els, dg.Element{id = "dense", shape = "rect", x = 32, y = 16, w = 736, h = 568, z = "001"})
		append(&sd.styles, dv.Style_Entry{id = "dense", fields = dv.Style_Fields{fill = "#f8fafc", stroke = "#334155", opacity = 0.85, font_size = 1.5}})
		txt := make_multiline_label(&sd, "DenseLine", DENSE_TARGET_SPRITES)
		append(&sd.labels, dv.Label_Entry{id = "dense", slot = "main", text = txt})

	case .Singleton_Spans:
		// 260 elements arranged in a 20x13 grid, each with real geometry + a 1-line label,
		// yielding exact 260 singleton sprite spans interleaved with path spans.
		cols :: 20
		rows :: 13
		for i in 0 ..< DENSE_TARGET_SPRITES {
			c := i % cols
			r := i / cols
			id := fmt.aprintf("n%03d", i)
			append(&sd.owned_str, id)
			z := fmt.aprintf("%04d", i)
			append(&sd.owned_str, z)
			lbl := fmt.aprintf("S%02d", i % 64)
			append(&sd.owned_str, lbl)
			x := 8.0 + f64(c) * 39.2
			y := 8.0 + f64(r) * 45.0
			append(&sd.els, dg.Element{id = id, shape = "rect", x = x, y = y, w = 36.0, h = 40.0, z = z})
			fill_hex := "#e0f2fe" if i % 2 == 0 else "#fef3c7"
			append(&sd.styles, dv.Style_Entry{id = id, fields = dv.Style_Fields{fill = fill_hex, stroke = "#334155", opacity = 0.75, font_size = 7.0}})
			append(&sd.labels, dv.Label_Entry{id = id, slot = "main", text = lbl})
		}

	case .Mixed_Spans:
		// Mixed short, medium and long spans summing to 260 sprites:
		// 1 + 1 + 3 + 8 + 24 + 63 + 160 = 260 sprites across 7 elements.
		counts := [7]int{1, 1, 3, 8, 24, 63, 160}
		fonts := [7]f64{10.0, 10.0, 9.0, 8.0, 5.0, 3.0, 2.2}
		xs := [7]f64{12, 110, 208, 310, 420, 550, 20}
		ys := [7]f64{12, 12, 12, 12, 12, 12, 130}
		ws := [7]f64{88, 88, 92, 100, 120, 230, 760}
		hs := [7]f64{48, 48, 60, 100, 180, 260, 456}
		for cnt, i in counts {
			id := fmt.aprintf("m%02d", i)
			append(&sd.owned_str, id)
			z := fmt.aprintf("%03d", i)
			append(&sd.owned_str, z)
			append(&sd.els, dg.Element{id = id, shape = "rect", x = xs[i], y = ys[i], w = ws[i], h = hs[i], z = z})
			fill_hex := "#ede9fe" if i % 2 == 0 else "#dcfce7"
			append(&sd.styles, dv.Style_Entry{id = id, fields = dv.Style_Fields{fill = fill_hex, stroke = "#1e293b", opacity = 0.70, font_size = fonts[i]}})
			pfx := fmt.aprintf("Mix%d", i)
			append(&sd.owned_str, pfx)
			txt := make_multiline_label(&sd, pfx, cnt)
			append(&sd.labels, dv.Label_Entry{id = id, slot = "main", text = txt})
		}

	case .Geometry_Only:
		// No-label control: 64 filled/stroked boxes + 16 connectors, 0 sprites.
		for i in 0 ..< 64 {
			c := i % 8
			r := i / 8
			id := fmt.aprintf("g%02d", i)
			append(&sd.owned_str, id)
			z := fmt.aprintf("%03d", i)
			append(&sd.owned_str, z)
			append(&sd.els, dg.Element{id = id, shape = "rect", x = 16 + f64(c) * 96, y = 16 + f64(r) * 70, w = 80, h = 54, z = z})
			fill_hex := "#fee2e2" if i % 2 == 0 else "#dbeafe"
			append(&sd.styles, dv.Style_Entry{id = id, fields = dv.Style_Fields{fill = fill_hex, stroke = "#334155", opacity = 0.65}})
		}
		for i in 0 ..< 16 {
			id := fmt.aprintf("c%02d", i)
			append(&sd.owned_str, id)
			z := fmt.aprintf("9%02d", i)
			append(&sd.owned_str, z)
			append(&sd.conns, dg.Connector{
				id    = id,
				z     = z,
				from  = dg.Free_Endpoint{pt = {24 + f64(i) * 44, 40}},
				to    = dg.Free_Endpoint{pt = {48 + f64(i) * 44, 540}},
				style = dg.Visual_Style{stroke_width = 2.0},
				heads = dg.Arrowheads{end = dg.Arrowhead_Kind.Triangle},
			})
		}
	}
	sd.doc = dg.Diagram_Doc{elements = sd.els[:], connectors = sd.conns[:]}
	sd.side = dv.Sidecar_Input{elements = sd.styles[:], element_labels = sd.labels[:]}
	return
}

compute_histogram :: proc(f: ^dv.Frame) -> (h: Span_Histogram) {
	for sp in f.spans {
		switch sp.kind {
		case .Quads:
			h.quad_spans += 1
			h.total_quads += sp.count
		case .Paths:
			h.path_spans += 1
			h.total_paths += sp.count
		case .Sprites:
			h.sprite_spans += 1
			h.total_sprites += sp.count
			if sp.count == 1 {
				h.sprite_len_1 += 1
			} else if sp.count <= 127 {
				h.sprite_len_2_127 += 1
			} else {
				h.sprite_len_gt_127 += 1
			}
			if h.sprite_min_len == 0 || sp.count < h.sprite_min_len {h.sprite_min_len = sp.count}
			if sp.count > h.sprite_max_len {h.sprite_max_len = sp.count}
		}
	}
	return
}

validate_fixture_distribution :: proc(cid: Case_Id, h: Span_Histogram) -> bool {
	switch cid {
	case .Dense_Labels:
		return h.sprite_spans == 1 && h.total_sprites == DENSE_TARGET_SPRITES && h.sprite_max_len >= 255 && h.sprite_len_gt_127 == 1
	case .Singleton_Spans:
		return h.sprite_spans == DENSE_TARGET_SPRITES && h.total_sprites == DENSE_TARGET_SPRITES && h.sprite_len_1 == DENSE_TARGET_SPRITES && h.sprite_max_len == 1 && h.path_spans >= DENSE_TARGET_SPRITES
	case .Mixed_Spans:
		return h.total_sprites == DENSE_TARGET_SPRITES && h.sprite_len_1 >= 2 && h.sprite_len_2_127 >= 3 && h.sprite_len_gt_127 >= 1
	case .Geometry_Only:
		return h.sprite_spans == 0 && h.total_sprites == 0 && h.total_paths > 0
	}
	return false
}

// ---------------------------------------------------------------------------------------
// Offscreen BGRA parity verification (outside timing).
// ---------------------------------------------------------------------------------------

align256 :: proc(v: int) -> int {return (v + 255) / 256 * 256}

verify_bgra_parity :: proc(
	h: ^Host,
	ta, tb: ^MTL.Texture,
	target: paths.Target,
	clear: MTL.ClearColor,
) -> (
	counts_a: Encode_Counts,
	counts_b: Encode_Counts,
	non_clear_px: int,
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
	if buf_a == nil || buf_b == nil {
		fmt.eprintln("  verify: readback buffer allocation failed")
		return
	}

	run_and_blit :: proc(
		h: ^Host,
		tex: ^MTL.Texture,
		buf: ^MTL.Buffer,
		target: paths.Target,
		stride: int,
		clear: MTL.ClearColor,
		route: Route,
	) -> bool {
		w, h_px := target.pixels.x, target.pixels.y
		rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
		att := rpd->colorAttachments()->object(0)
		att->setTexture(tex)
		att->setLoadAction(.Clear)
		att->setStoreAction(.Store)
		att->setClearColor(clear)
		cmd := h.renderer.queue->commandBuffer()
		if cmd == nil {return false}
		enc := cmd->renderCommandEncoderWithDescriptor(rpd)
		if enc == nil {return false}
		enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h_px), 0, 1})
		sub: dv.Submission
		err: dv.Error
		switch route {
		case .Scalar_A:
			sub, err = dv.view_encode(&h.view, enc, target)
		case .Batched_B:
			sub, err = view_encode_batched_candidate(&h.view, enc, target)
		}
		enc->endEncoding()
		if err != .None {return false}
		blit := cmd->blitCommandEncoder()
		if blit == nil {return false}
		blit->copyFromTexture(
			tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(w), NS.UInteger(h_px), 1},
			buf, 0, NS.UInteger(stride), NS.UInteger(stride * h_px),
		)
		blit->endEncoding()
		cmd->commit()
		cmd->waitUntilCompleted()
		if cmd->status() != .Completed {return false}
		dv.view_submission_done(&h.view, sub)
		return true
	}

	// Verify exact BGRA parity using production scalar `dv.view_encode` (A) vs batched candidate (B).
	if !run_and_blit(h, ta, buf_a, target, stride, clear, .Scalar_A) {
		fmt.eprintln("  verify: scalar A execution failed")
		return
	}
	if !run_and_blit(h, tb, buf_b, target, stride, clear, .Batched_B) {
		fmt.eprintln("  verify: batched B execution failed")
		return
	}

	// Also run matched instrumented encodes (outside timing) to observe exact issue-site counts.
	run_inst :: proc(h: ^Host, tex: ^MTL.Texture, target: paths.Target, clear: MTL.ClearColor, route: Route, counts: ^Encode_Counts) -> bool {
		rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
		rpd->colorAttachments()->object(0)->setTexture(tex)
		cmd := h.renderer.queue->commandBuffer()
		if cmd == nil {return false}
		sub, iok := encode_instrumented(&h.view, cmd, rpd, target, clear, route, counts)
		if !iok {return false}
		cmd->commit()
		cmd->waitUntilCompleted()
		if cmd->status() != .Completed {return false}
		dv.view_submission_done(&h.view, sub)
		return true
	}
	if !run_inst(h, ta, target, clear, .Scalar_A, &counts_a) || !run_inst(h, tb, target, clear, .Batched_B, &counts_b) {
		fmt.eprintln("  verify: instrumented execution failed")
		return
	}

	sa := ([^]byte)(buf_a->contents())[:stride * h_px]
	sb := ([^]byte)(buf_b->contents())[:stride * h_px]
	clear_bgra := [4]byte{
		byte(math.round(clear.blue * 255)),
		byte(math.round(clear.green * 255)),
		byte(math.round(clear.red * 255)),
		byte(math.round(clear.alpha * 255)),
	}
	mismatches := 0
	first_x, first_y := -1, -1
	first_a, first_b: [4]byte
	for y in 0 ..< h_px {
		row := y * stride
		for x in 0 ..< w {
			o := row + x * 4
			pa := [4]byte{sa[o], sa[o + 1], sa[o + 2], sa[o + 3]}
			pb := [4]byte{sb[o], sb[o + 1], sb[o + 2], sb[o + 3]}
			if pb != clear_bgra {non_clear_px += 1}
			if pa != pb {
				if mismatches == 0 {
					first_x, first_y = x, y
					first_a, first_b = pa, pb
				}
				for ch in 0 ..< 4 {
					if pa[ch] != pb[ch] {mismatches += 1}
				}
			}
		}
	}
	if mismatches > 0 {
		fmt.eprintfln("  verify: [BGRA=FAIL] %d bytes differ; first (%d,%d) A=%v B=%v", mismatches, first_x, first_y, first_a, first_b)
		return
	}
	if non_clear_px == 0 {
		fmt.eprintln("  verify: [BGRA=FAIL] image is unexpectedly blank")
		return
	}
	if counts_a.passes != 1 || counts_b.passes != 1 ||
	   counts_a.quad_draws != counts_b.quad_draws ||
	   counts_a.path_draws != counts_b.path_draws ||
	   counts_a.sprite_draws != counts_b.sprite_draws ||
	   counts_a.sprite_bytes != counts_b.sprite_bytes {
		fmt.eprintfln("  verify: [COUNTS=FAIL] A=%v B=%v", counts_a, counts_b)
		return
	}
	return counts_a, counts_b, non_clear_px, true
}

// ---------------------------------------------------------------------------------------
// Allocation check during warmed encodes (outside timing).
// ---------------------------------------------------------------------------------------

Alloc_Check :: struct {
	view_allocs: int,
	ctx_allocs:  int,
	tmp_allocs:  int,
	bad_frees:   int,
	peak_bytes:  i64,
}

measure_encode_allocs :: proc(h: ^Host, tex: ^MTL.Texture, target: paths.Target, clear: MTL.ClearColor, route: Route) -> (ac: Alloc_Check, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	vt, ct, tt: mem.Tracking_Allocator
	mem.tracking_allocator_init(&vt, h.view.allocator)
	mem.tracking_allocator_init(&ct, context.allocator)
	mem.tracking_allocator_init(&tt, context.temp_allocator)
	defer {
		mem.tracking_allocator_destroy(&vt)
		mem.tracking_allocator_destroy(&ct)
		mem.tracking_allocator_destroy(&tt)
	}

	saved_v := h.view.allocator
	saved_c := context.allocator
	saved_t := context.temp_allocator
	h.view.allocator = mem.tracking_allocator(&vt)
	context.allocator = mem.tracking_allocator(&ct)
	context.temp_allocator = mem.tracking_allocator(&tt)

	w, h_px := target.pixels.x, target.pixels.y
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(clear)
	cmd := h.renderer.queue->commandBuffer()
	enc := cmd->renderCommandEncoderWithDescriptor(rpd) if cmd != nil else nil
	sub: dv.Submission
	err: dv.Error = .Metal
	if enc != nil {
		enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h_px), 0, 1})
		switch route {
		case .Scalar_A:
			sub, err = dv.view_encode(&h.view, enc, target)
		case .Batched_B:
			sub, err = view_encode_batched_candidate(&h.view, enc, target)
		}
		enc->endEncoding()
	}

	h.view.allocator = saved_v
	context.allocator = saved_c
	context.temp_allocator = saved_t

	if cmd != nil && err == .None {
		cmd->commit()
		cmd->waitUntilCompleted()
		if cmd->status() == .Completed {
			dv.view_submission_done(&h.view, sub)
			ok = true
		}
	}
	ac.view_allocs = int(vt.total_allocation_count)
	ac.ctx_allocs = int(ct.total_allocation_count)
	ac.tmp_allocs = int(tt.total_allocation_count)
	ac.bad_frees = len(vt.bad_free_array) + len(ct.bad_free_array) + len(tt.bad_free_array)
	ac.peak_bytes = vt.peak_memory_allocated + ct.peak_memory_allocated + tt.peak_memory_allocated
	return
}

// ---------------------------------------------------------------------------------------
// Timed single sample: monotonic CPU ticks around pass open + view_encode + endEncoding,
// GPU duration from completed command buffer GPUStartTime..GPUEndTime.
// ---------------------------------------------------------------------------------------

run_timed_sample :: proc(
	h: ^Host,
	tex: ^MTL.Texture,
	target: paths.Target,
	clear: MTL.ClearColor,
	route: Route,
) -> (s: Sample) {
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

	t0 := time.tick_now()
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if enc == nil {return}
	enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h_px), 0, 1})
	sub: dv.Submission
	err: dv.Error
	switch route {
	case .Scalar_A:
		sub, err = dv.view_encode(&h.view, enc, target)
	case .Batched_B:
		sub, err = view_encode_batched_candidate(&h.view, enc, target)
	}
	enc->endEncoding()
	t1 := time.tick_now()
	if err != .None {return}

	s.cpu_ms = time.duration_milliseconds(time.tick_diff(t0, t1))
	cmd->commit()
	cmd->waitUntilCompleted()
	dv.view_submission_done(&h.view, sub)
	if cmd->status() != .Completed {return}
	s.complete = true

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

median_of :: proc(vals: []f64) -> f64 {
	if len(vals) == 0 {return math.nan_f64()}
	cp := make([]f64, len(vals))
	defer delete(cp)
	copy(cp, vals)
	slice.sort(cp)
	n := len(cp)
	if n % 2 == 1 {return cp[n / 2]}
	return 0.5 * (cp[n / 2 - 1] + cp[n / 2])
}

p95_of :: proc(vals: []f64) -> f64 {
	if len(vals) == 0 {return math.nan_f64()}
	cp := make([]f64, len(vals))
	defer delete(cp)
	copy(cp, vals)
	slice.sort(cp)
	return percentile(cp, 0.95)
}

parse_args :: proc(cfg: ^Config) -> bool {
	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		if i + 1 >= len(args) {
			fmt.eprintfln("missing value for %s", args[i])
			return false
		}
		switch args[i] {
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
		case "--raw-dir":
			cfg.raw_dir = args[i + 1]
		case:
			fmt.eprintfln("unknown option: %s", args[i])
			return false
		}
		i += 1
	}
	return true
}

write_raw_csv :: proc(dir: string, scale_factor: int, cname: string, recs: []Pair_Record) {
	if len(dir) == 0 {return}
	_ = os.make_directory(dir)
	path := fmt.tprintf("%s/%s-%dx.csv", dir, cname, scale_factor)
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	strings.write_string(&sb, "pair,order,cpu_a_ms,cpu_b_ms,cpu_pct,gpu_a_ms,gpu_b_ms,gpu_pct\n")
	for r in recs {
		fmt.sbprintfln(&sb, "%d,%s,%.6f,%.6f,%.4f,%.6f,%.6f,%.4f", r.idx, r.order, r.a.cpu_ms, r.b.cpu_ms, r.cpu_dp, r.a.gpu_ms, r.b.gpu_ms, r.gpu_dp)
	}
	_ = os.write_entire_file_from_string(path, strings.to_string(sb))
}

run :: proc() -> int {
	cfg := Config {
		scale_mode  = 0,
		case_filter = "all",
		warmup      = 30,
		pairs       = 120,
	}
	if !parse_args(&cfg) {return 2}

	h: Host
	if err := metal.renderer_init(&h.renderer); err != "" {
		fmt.eprintfln("renderer_init: %s", err)
		delete(err)
		return 1
	}
	defer metal.renderer_destroy(&h.renderer)
	if err := paths.painter_init(&h.path_painter, &h.renderer); err != .None {
		fmt.eprintfln("paths.painter_init: %v", err)
		return 1
	}
	defer paths.painter_destroy(&h.path_painter)
	if err := text.painter_init(&h.text_painter, &h.renderer); err != .None {
		fmt.eprintfln("text.painter_init: %v", err)
		return 1
	}
	defer text.painter_destroy(&h.text_painter)
	if err := dv.view_init(&h.view, &h.renderer, &h.path_painter, &h.text_painter); err != .None {
		fmt.eprintfln("view_init: %v", err)
		return 1
	}
	defer dv.view_destroy(&h.view)

	dev_name: string
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		dev_name = fmt.tprintf("%s", h.renderer.device->name()->odinString())
	}
	fmt.printfln("device: %s", dev_name)
	fmt.printfln("logical: %.0fx%.0f, warmup=%d pairs, measured=%d pairs (AB/BA alternating), case=%s", LW, LH, cfg.warmup, cfg.pairs, cfg.case_filter)
	fmt.printfln("stack_scratch: singleton=0 B, batched_helper=%d B (127 * 32 B < 4096 B)", size_of([127]text.Sprite_Constants))

	scales_all := [2]int{1, 2}
	scales := scales_all[:]
	if cfg.scale_mode == 1 {scales = scales_all[0:1]}
	if cfg.scale_mode == 2 {scales = scales_all[1:2]}

	cases := [4]Case_Id{.Dense_Labels, .Singleton_Spans, .Mixed_Spans, .Geometry_Only}
	clear := MTL.ClearColor{0.12, 0.14, 0.18, 1}
	lsize := [2]f64{LW, LH}
	rev := u64(0)
	any_ran := false

	for factor in scales {
		W, H := int(LW) * factor, int(LH) * factor
		target := paths.Target{logical = lsize, pixels = {W, H}}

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

			sd := build_scene_data(cid)
			defer scene_data_destroy(&sd)

			rev += 1
			in_ := dv.Prepare_Input {
				doc            = &sd.doc,
				catalog        = &sd.cat,
				sidecar        = &sd.side,
				scene_revision = rev,
				camera         = dg.camera_make(0, 0, 10000),
				origin         = {0, 0},
				size           = lsize,
				clip           = metal.Rect{0, 0, LW, LH},
				target         = target,
			}
			sprites_before := h.view.stats.sprites_made
			if err := dv.view_prepare(&h.view, &in_); err != .None {
				fmt.eprintfln("case %s: view_prepare failed: %v", cname, err)
				return 1
			}
			prep_tex_uploads := h.view.stats.sprites_made - sprites_before
			f := h.view.current
			hist := compute_histogram(f)
			fmt.printfln(
				"case=%s scale=%dx hist: spans(q=%d p=%d s=%d) ops(q=%d p=%d s=%d) sprite_len(1:%d 2..127:%d >127:%d min=%d max=%d) prep_tex_uploads=%d frame_bytes=%d cache_bytes=%d retired=%d",
				cname, factor,
				hist.quad_spans, hist.path_spans, hist.sprite_spans,
				hist.total_quads, hist.total_paths, hist.total_sprites,
				hist.sprite_len_1, hist.sprite_len_2_127, hist.sprite_len_gt_127,
				hist.sprite_min_len, hist.sprite_max_len,
				prep_tex_uploads, f.bytes, h.view.cache_bytes, len(h.view.retired),
			)
			if !validate_fixture_distribution(cid, hist) {
				fmt.eprintfln("FAIL: fixture %s scale %dx missed intended span distribution!", cname, factor)
				return 1
			}

			// 1. Exact BGRA parity + matched instrumented counts (outside timing).
			counts_a, counts_b, non_clear, pok := verify_bgra_parity(&h, ta, tb, target, clear)
			if !pok {return 1}

			// 2. Warmed encode heap-allocation checks (outside timing).
			alloc_a, aok := measure_encode_allocs(&h, ta, target, clear, .Scalar_A)
			alloc_b, bok := measure_encode_allocs(&h, tb, target, clear, .Batched_B)
			if !aok || !bok {
				fmt.eprintfln("FAIL: alloc measurement failed on %s %dx", cname, factor)
				return 1
			}
			if alloc_a.view_allocs != 0 || alloc_a.ctx_allocs != 0 || alloc_a.tmp_allocs != 0 ||
			   alloc_a.bad_frees != 0 || alloc_a.peak_bytes != 0 ||
			   alloc_b.view_allocs != 0 || alloc_b.ctx_allocs != 0 || alloc_b.tmp_allocs != 0 ||
			   alloc_b.bad_frees != 0 || alloc_b.peak_bytes != 0 {
				fmt.eprintfln("FAIL: non-zero encode heap allocations or bad frees A=%v B=%v", alloc_a, alloc_b)
				return 1
			}

			// 3. Device currentAllocatedSize before warmed run.
			dev_alloc_before := h.renderer.device->currentAllocatedSize()

			// Warmup pairs (alternating AB/BA).
			for p in 0 ..< cfg.warmup {
				if p % 2 == 0 {
					sa := run_timed_sample(&h, ta, target, clear, .Scalar_A)
					sb := run_timed_sample(&h, tb, target, clear, .Batched_B)
					if !sa.complete || !sb.complete {
						fmt.eprintfln("FAIL: warmup failure on %s %dx", cname, factor)
						return 1
					}
				} else {
					sb := run_timed_sample(&h, tb, target, clear, .Batched_B)
					sa := run_timed_sample(&h, ta, target, clear, .Scalar_A)
					if !sa.complete || !sb.complete {
						fmt.eprintfln("FAIL: warmup failure on %s %dx", cname, factor)
						return 1
					}
				}
			}

			// Measured pairs (alternating AB/BA).
			recs := make([dynamic]Pair_Record, 0, cfg.pairs)
			defer delete(recs)
			cpu_a := make([dynamic]f64, 0, cfg.pairs)
			cpu_b := make([dynamic]f64, 0, cfg.pairs)
			gpu_a := make([dynamic]f64, 0, cfg.pairs)
			gpu_b := make([dynamic]f64, 0, cfg.pairs)
			cpu_dp_all := make([dynamic]f64, 0, cfg.pairs)
			cpu_dp_ab := make([dynamic]f64, 0, cfg.pairs / 2 + 1)
			cpu_dp_ba := make([dynamic]f64, 0, cfg.pairs / 2 + 1)
			gpu_dp_all := make([dynamic]f64, 0, cfg.pairs)
			gpu_dp_ab := make([dynamic]f64, 0, cfg.pairs / 2 + 1)
			gpu_dp_ba := make([dynamic]f64, 0, cfg.pairs / 2 + 1)
			defer {
				delete(cpu_a); delete(cpu_b); delete(gpu_a); delete(gpu_b)
				delete(cpu_dp_all); delete(cpu_dp_ab); delete(cpu_dp_ba)
				delete(gpu_dp_all); delete(gpu_dp_ab); delete(gpu_dp_ba)
			}

			failures := 0
			bad_ts := 0
			for p in 0 ..< cfg.pairs {
				sa, sb: Sample
				ord: string
				if p % 2 == 0 {
					ord = "AB"
					sa = run_timed_sample(&h, ta, target, clear, .Scalar_A)
					sb = run_timed_sample(&h, tb, target, clear, .Batched_B)
				} else {
					ord = "BA"
					sb = run_timed_sample(&h, tb, target, clear, .Batched_B)
					sa = run_timed_sample(&h, ta, target, clear, .Scalar_A)
				}
				if !sa.complete || !sb.complete {
					failures += 1
					continue
				}
				if !sa.timed || !sb.timed || sa.bad_ts || sb.bad_ts {
					bad_ts += 1
					continue
				}
				cdp := 100.0 * (sb.cpu_ms - sa.cpu_ms) / sa.cpu_ms
				gdp := 100.0 * (sb.gpu_ms - sa.gpu_ms) / sa.gpu_ms
				append(&recs, Pair_Record{idx = p, order = ord, a = sa, b = sb, cpu_dp = cdp, gpu_dp = gdp})
				append(&cpu_a, sa.cpu_ms)
				append(&cpu_b, sb.cpu_ms)
				append(&gpu_a, sa.gpu_ms)
				append(&gpu_b, sb.gpu_ms)
				append(&cpu_dp_all, cdp)
				append(&gpu_dp_all, gdp)
				if ord == "AB" {
					append(&cpu_dp_ab, cdp)
					append(&gpu_dp_ab, gdp)
				} else {
					append(&cpu_dp_ba, cdp)
					append(&gpu_dp_ba, gdp)
				}
			}

			dev_alloc_after := h.renderer.device->currentAllocatedSize()
			// Drain already occurred synchronously per command buffer; verify in_flight == 0.
			in_flight_after := h.view.current.in_flight
			dev_alloc_drained := h.renderer.device->currentAllocatedSize()

			if failures > 0 || bad_ts > 0 || len(recs) != cfg.pairs || in_flight_after != 0 {
				fmt.eprintfln("FAIL: case=%s scale=%dx failures=%d bad_ts=%d samples=%d/%d in_flight=%d",
					cname, factor, failures, bad_ts, len(recs), cfg.pairs, in_flight_after)
				return 1
			}

			write_raw_csv(cfg.raw_dir, factor, cname, recs[:])

			c_a_med := median_of(cpu_a[:])
			c_a_p95 := p95_of(cpu_a[:])
			c_b_med := median_of(cpu_b[:])
			c_b_p95 := p95_of(cpu_b[:])
			c_dp_med := median_of(cpu_dp_all[:])
			c_dp_ab := median_of(cpu_dp_ab[:])
			c_dp_ba := median_of(cpu_dp_ba[:])
			c_p95_dp := 100.0 * (c_b_p95 - c_a_p95) / c_a_p95

			g_a_med := median_of(gpu_a[:])
			g_a_p95 := p95_of(gpu_a[:])
			g_b_med := median_of(gpu_b[:])
			g_b_p95 := p95_of(gpu_b[:])
			g_dp_med := median_of(gpu_dp_all[:])
			g_dp_ab := median_of(gpu_dp_ab[:])
			g_dp_ba := median_of(gpu_dp_ba[:])
			g_p95_dp := 100.0 * (g_b_p95 - g_a_p95) / g_a_p95

			fmt.printfln(
				"  [BGRA=OK non_clear=%d] passes=%d/%d draws(q=%d p=%d s=%d) sprite_uploads(A=%d B=%d) sprite_bytes(A=%d B=%d) allocs(A=%d/%d/%d peak=%dB bad=%d B=%d/%d/%d peak=%dB bad=%d)",
				non_clear, counts_a.passes, counts_b.passes,
				counts_b.quad_draws, counts_b.path_draws, counts_b.sprite_draws,
				counts_a.sprite_uploads, counts_b.sprite_uploads,
				counts_a.sprite_bytes, counts_b.sprite_bytes,
				alloc_a.view_allocs, alloc_a.ctx_allocs, alloc_a.tmp_allocs, alloc_a.peak_bytes, alloc_a.bad_frees,
				alloc_b.view_allocs, alloc_b.ctx_allocs, alloc_b.tmp_allocs, alloc_b.peak_bytes, alloc_b.bad_frees,
			)
			fmt.printfln(
				"  CPU(ms): A med=%.4f p95=%.4f | B med=%.4f p95=%.4f | paired_pct med=%+.2f%% (AB=%+.2f%% BA=%+.2f%%) p95_pct=%+.2f%%",
				c_a_med, c_a_p95, c_b_med, c_b_p95, c_dp_med, c_dp_ab, c_dp_ba, c_p95_dp,
			)
			fmt.printfln(
				"  GPU(ms): A med=%.4f p95=%.4f | B med=%.4f p95=%.4f | paired_pct med=%+.2f%% (AB=%+.2f%% BA=%+.2f%%) p95_pct=%+.2f%%",
				g_a_med, g_a_p95, g_b_med, g_b_p95, g_dp_med, g_dp_ab, g_dp_ba, g_p95_dp,
			)
			fmt.printfln(
				"  MEM: frame_bytes=%d cache_bytes=%d retired=%d dev_alloc(before=%d after=%d drained=%d) fail=%d bad_ts=%d",
				f.bytes, h.view.cache_bytes, len(h.view.retired),
				dev_alloc_before, dev_alloc_after, dev_alloc_drained, failures, bad_ts,
			)
		}
	}

	if !any_ran {
		fmt.eprintfln("no cases matched --case %s", cfg.case_filter)
		return 2
	}
	return 0
}

main :: proc() {
	os.exit(run())
}
