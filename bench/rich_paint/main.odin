#+build darwin
package main

// Matched offscreen timing and exact BGRA pixel verification harness for odin/rich_paint.
//
// Both variants use Gekko's fixture lifecycle and identical workloads.
// Only the private Gekko atlas package differs between builds.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import text "../../vendor/gekko/text"
import d "../../odin/document"
import r "../../odin/rich"
import rl "../../odin/rich_layout"
import rp "../../odin/rich_paint"
import t_ "../../odin/typography"

CLEAR_DEFAULT :: [4]f32{0.9, 0.85, 0.7, 1.0}
CLEAR_TRANSPARENT :: [4]f32{0.0, 0.0, 0.0, 0.0}
CLEAR_SEMI :: [4]f32{0.2, 0.4, 0.6, 0.5}

GUTTER_STYLE :: rp.Gutter {
	enabled     = true,
	family      = "Helvetica",
	size        = 13,
	line_height = 22,
	background  = rp.Color{0.93, 0.93, 0.95, 1.0},
	foreground  = rp.Color{0.35, 0.35, 0.40, 1.0},
}

Panel_Spec :: struct {
	view:   rl.View,
	params: rp.Panel_Params,
	// lifetime: the workload owns this optional store for all frames.
	class_store: ^r.Rich_Store,
}

Workload :: struct {
	name:       string,
	logical:    [2]f64,
	clear:      [4]f32,
	panels:     []Panel_Spec,
	expect_ink: bool,
	is_timing:  bool,
	// Owned backing allocations freed on workload_destroy:
	plans:      [dynamic]^rl.Plan,
	works:      [dynamic]^rl.Workspace,
	owned_text: [dynamic]string,
	owned_rows: [dynamic][]rl.Row,
	owned_pcs:  [dynamic][]rl.Piece,
	owned_gl:   [dynamic][]rl.Glyph,
	owned_fc:   [dynamic][]rl.Face,
	owned_ht:   [dynamic][]f32,
	owned_bg:   [dynamic][]rl.Background,
	owned_med:  [dynamic][]rl.Media,
	owned_pan:  []Panel_Spec,
	media_ctx:  ^Media_Ctx,
}

Media_Ctx :: struct {
	renderer: ^gpu.Renderer,
	calls:    int,
}

patterned_media_draw :: proc(user: rawptr, enc: ^gpu.Encoder, request: ^rp.Media_Draw) -> bool {
	ctx := (^Media_Ctx)(user)
	ctx.calls += 1
	slot := request.slot
	bands: [8]gpu.Quad
	count := 0
	for i in 0 ..< 8 {
		y := slot.y + f64(i * 10)
		if y >= slot.y + slot.height {
			break
		}
		h := min(10.0, slot.y + slot.height - y)
		color := [4]f32{0.85, 0.15, 0.15, 1.0} if i % 2 == 0 else [4]f32{0.15, 0.25, 0.85, 1.0}
		bands[count] = gpu.Quad {
			bounds = gpu.Rect{slot.x, y, slot.width, h},
			clip   = request.clip,
			rgba   = color,
		}
		count += 1
	}
	gpu.emit_quads(ctx.renderer, enc, request.logical, request.pixels, bands[:count], nil)
	return true
}

Rig :: struct {
	fixture:  gt.Fixture,
	tp:       text.Painter,
	painter:  rp.Painter,
	track:    mem.Tracking_Allocator,
	has_p:    bool,
}

rig_init_device :: proc(rig: ^Rig) -> bool {
	if st := gt.init(&rig.fixture); st != .Ok {
		fmt.eprintf("ERROR: fixture init: %v\n", st)
		return false
	}
	if err := text.painter_init(&rig.tp, gt.renderer(&rig.fixture)); err != .None {
		fmt.eprintf("ERROR: text.painter_init: %v\n", err)
		check_status(gt.destroy(&rig.fixture))
		return false
	}
	return true
}

rig_init_painter :: proc(rig: ^Rig, limits := rp.DEFAULT_LIMITS) -> bool {
	mem.tracking_allocator_init(&rig.track, context.allocator)
	if err := rp.painter_init(&rig.painter, gt.renderer(&rig.fixture), &rig.tp, mem.tracking_allocator(&rig.track), limits); err != .None {
		fmt.eprintf("ERROR: painter_init: %v\n", err)
		mem.tracking_allocator_destroy(&rig.track)
		return false
	}
	rig.has_p = true
	return true
}

rig_destroy_painter :: proc(rig: ^Rig) -> bool {
	if !rig.has_p {
		return true
	}
	err := rp.painter_destroy(&rig.painter)
	rig.has_p = false
	ok := true
	if err != .None {
		fmt.eprintf("ERROR: painter_destroy: %v\n", err)
		ok = false
	}
	if len(rig.track.allocation_map) != 0 {
		fmt.eprintf("ERROR: painter leaked %d allocations\n", len(rig.track.allocation_map))
		ok = false
	}
	if len(rig.track.bad_free_array) != 0 {
		fmt.eprintf("ERROR: painter had %d bad frees\n", len(rig.track.bad_free_array))
		ok = false
	}
	mem.tracking_allocator_destroy(&rig.track)
	return ok
}

rig_destroy_device :: proc(rig: ^Rig) {
	_ = rig_destroy_painter(rig)
	text.painter_destroy(&rig.tp)
	check_status(gt.destroy(&rig.fixture))
}

Target :: struct {
	tex:     ^gt.Color,
	logical: [2]f64,
	pixels:  [2]int,
}

make_target :: proc(rig: ^Rig, logical: [2]f64, scale: f64) -> (t: Target, ok: bool) {
	t.logical = logical
	t.pixels = {int(math.round(logical.x * scale)), int(math.round(logical.y * scale))}
	t.tex = new(gt.Color)
	if gt.make_color(&rig.fixture, t.tex, t.pixels, .Private) != .Ok {
		free(t.tex)
		return {}, false
	}
	return t, true
}

check_status :: proc(st: gt.Status) {
	if st != .Ok {
		panic(fmt.tprintf("GPU fixture error: %v", st))
	}
}

release_target :: proc(t: Target) {
	check_status(gt.release_color(t.tex))
	free(t.tex)
}

fnv64 :: proc(b: []u8) -> u64 {
	h := u64(0xcbf29ce484222325)
	for v in b {
		h = (h ~ u64(v)) * 0x100000001b3
	}
	return h
}

Frame_Sample :: struct {
	prepare_ns: i64,
	encode_ns:  i64,
	frame_ns:   i64,
	gpu_ns:     i64, // -1 if unavailable
}

// run_frame executes one complete frame against an already-allocated target.
// If out_bgra != nil, performs blit readback and fills out_bgra with tightly packed BGRA8 bytes.
run_frame :: proc(
	rig: ^Rig,
	target: Target,
	clear: [4]f32,
	panels: []Panel_Spec,
	sample: ^Frame_Sample,
	out_bgra: ^[dynamic]u8 = nil,
) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	k: gt.Command
	if gt.begin(&rig.fixture, &k, target.tex, target.pixels) != .Ok {return false}
	submitted := false
	defer {
		if submitted {
			check_status(gt.close(&k))
		} else {
			check_status(gt.discard(&k))
		}
	}
	clear_c := gpu.Clear_Color{f64(clear[0]), f64(clear[1]), f64(clear[2]), f64(clear[3])}
	rpd, st := gt.pass(&k, .Clear, clear_c)
	if st != .Ok {return false}
	t_frame0 := time.tick_now()
	frame, berr := rp.begin_frame(&rig.painter, gt.handle(&k), rpd, gt.target(target.tex), target.logical, true, clear_c)
	if berr != .None {
		fmt.eprintf("ERROR: begin_frame: %v\n", berr)
		return false
	}

	handles: [16]rp.Panel_Handle
	if len(panels) > len(handles) {
		fmt.eprintln("ERROR: too many panels")
		_ = rp.abort(&rig.painter, frame)
		return false
	}

	t_prep0 := time.tick_now()
	for i in 0 ..< len(panels) {
		perr: rp.Error
		panel := panels[i]
		classes: [dynamic]rp.Segment_Class
		defer delete(classes)
		if panel.class_store != nil {
			err: rp.Error
			window, range_err := rp.panel_row_range(&rig.painter, frame, panel.view, &panel.params)
			if range_err != .None {
				_ = rp.abort(&rig.painter, frame)
				return false
			}
			classes, err = rp.classify_rows(panel.class_store, panel.view.rows[window[0]:window[1]], context.allocator)
			if err != .None {
				_ = rp.abort(&rig.painter, frame)
				return false
			}
			panel.params.meta.classes = classes[:]
		}
		handles[i], perr = rp.prepare_panel(&rig.painter, frame, panel.view, &panel.params)
		if perr != .None {
			fmt.eprintf("ERROR: prepare_panel[%d]: %v\n", i, perr)
			_ = rp.abort(&rig.painter, frame)
			return false
		}
	}
	t_prep1 := time.tick_now()

	enc, est := gt.open(&k, .Clear, clear_c)
	if est != .Ok {
		fmt.eprintf("ERROR: open: %v\n", est)
		_ = rp.abort(&rig.painter, frame)
		return false
	}

	t_enc0 := time.tick_now()
	for i in 0 ..< len(panels) {
		if eerr := rp.encode_panel(&rig.painter, handles[i], enc); eerr != .None {
			fmt.eprintf("ERROR: encode_panel[%d]: %v\n", i, eerr)
			check_status(gt.end(&k))
			_ = rp.abort(&rig.painter, frame)
			return false
		}
	}
	t_enc1 := time.tick_now()

	check_status(gt.end(&k))

	if out_bgra != nil && gt.stage_bgra(&k, target.pixels) != .Ok {
		_ = rp.abort(&rig.painter, frame)
		return false
	}
	token, serr := rp.submit(&rig.painter, frame)
	if serr != .None {
		fmt.eprintf("ERROR: submit: %v\n", serr)
		_ = rp.abort(&rig.painter, frame)
		return false
	}
	status := gt.commit(&k)
	if status == .Ok {
		submitted = true
		status = gt.wait(&k)
	}
	if cerr := rp.complete(&rig.painter, token); cerr != .None {
		fmt.eprintf("ERROR: complete: %v\n", cerr)
		return false
	}
	t_frame1 := time.tick_now()

	if status != .Ok {
		fmt.eprintf("ERROR: command buffer status %v\n", status)
		return false
	}

	gpu_ns := i64(-1)
	g0, g1, available := gt.gpu_interval(&k)
	if available && g1 > g0 && g0 > 0 {
		gpu_ns = i64(math.round((g1 - g0) * 1e9))
	}

	if sample != nil {
		sample.prepare_ns = i64(time.tick_diff(t_prep0, t_prep1))
		sample.encode_ns = i64(time.tick_diff(t_enc0, t_enc1))
		sample.frame_ns = i64(time.tick_diff(t_frame0, t_frame1))
		sample.gpu_ns = gpu_ns
	}

	if out_bgra != nil {
		src, read_status := gt.take_bgra(&k)
		if read_status != .Ok {return false}
		defer delete(src)
		if len(src) != target.pixels.x * target.pixels.y * 4 {return false}
		resize(out_bgra, len(src))
		copy(out_bgra[:], src)
	}
	return true
}

// ---------------------------------------------------------------------------
// Workload builders

default_params :: proc(v: rl.View, logical: [2]f64) -> rp.Panel_Params {
	return rp.Panel_Params {
		bounds      = gpu.Rect{0, 0, logical.x, logical.y},
		clip        = gpu.Rect{0, 0, logical.x, logical.y},
		composition = rp.Color{0.2, 0.2, 0.9, 1.0},
		cursor      = rp.Color{0, 0, 0, 1.0},
		content_key = v.inputs.content_key,
		font_key    = v.inputs.font_key,
	}
}

build_shaped_plan :: proc(
	wl: ^Workload,
	content: rl.Content,
	viewport: rl.IRect,
	font_size: f32,
	line_height: f32,
	wrap := true,
	cursor := rl.Cursor.Bar,
	scroll_y: f32 = 0,
) -> (
	rl.View,
	bool,
) {
	font, status := t_.named_font("Helvetica")
	if status != .Ok {
		fmt.eprintf("ERROR: named_font Helvetica: %v\n", status)
		return {}, false
	}
	plan := new(rl.Plan)
	work := new(rl.Workspace)
	if rl.workspace_init(work, context.allocator) != .None {
		free(plan)
		free(work)
		return {}, false
	}
	opts := rl.Options {
		inputs = rl.Inputs {
			viewport   = viewport,
			scroll_y   = scroll_y,
			wrap_width = viewport.w,
			wrap       = wrap,
			selection  = content.selection,
			marked     = content.marked,
		},
		font       = t_.Text_Style_Spec{size = font_size, weight = 400, line_height = line_height, family = font},
		cursor     = cursor,
		foreground = rl.Color{0.05, 0.05, 0.05, 1.0},
	}
	if err := rl.build(plan, work, content, opts); err != .None {
		fmt.eprintf("ERROR: rl.build failed: %v\n", err)
		rl.plan_destroy(plan)
		rl.workspace_destroy(work)
		free(plan)
		free(work)
		return {}, false
	}
	append(&wl.plans, plan)
	append(&wl.works, work)
	return rl.view(plan), true
}

resolve_helvetica_glyph :: proc(ch: string, size: f32) -> (face: rl.Face, gid: u16, adv: rl.Point, ok: bool) {
	font, status := t_.named_font("Helvetica")
	if status != .Ok {
		return {}, 0, {}, false
	}
	plan: rl.Plan
	work: rl.Workspace
	if rl.workspace_init(&work, context.allocator) != .None {
		return {}, 0, {}, false
	}
	defer rl.plan_destroy(&plan)
	defer rl.workspace_destroy(&work)
	opts := rl.Options {
		inputs     = rl.Inputs{viewport = rl.IRect{0, 0, 200, 40}, wrap_width = 200, wrap = false},
		font       = t_.Text_Style_Spec{size = size, weight = 400, line_height = 22, family = font},
		foreground = rl.Color{0, 0, 0, 1},
	}
	if rl.build(&plan, &work, rl.Content{text = ch}, opts) != .None {
		return {}, 0, {}, false
	}
	v := rl.view(&plan)
	if len(v.faces) == 0 || len(v.rows) == 0 || len(v.rows[0].pieces) == 0 || len(v.rows[0].pieces[0].glyphs) == 0 {
		return {}, 0, {}, false
	}
	g := v.rows[0].pieces[0].glyphs[0]
	f := v.faces[g.face]
	return rl.Face{postscript_name = strings.clone(f.postscript_name), size = f.size}, g.id, g.advance, true
}

workload_destroy :: proc(wl: ^Workload) {
	for p in wl.plans {
		rl.plan_destroy(p)
		free(p)
	}
	delete(wl.plans)
	for w in wl.works {
		rl.workspace_destroy(w)
		free(w)
	}
	delete(wl.works)
	for s in wl.owned_text {
		delete(s)
	}
	delete(wl.owned_text)
	for r_ in wl.owned_rows {
		delete(r_)
	}
	delete(wl.owned_rows)
	for p_ in wl.owned_pcs {
		delete(p_)
	}
	delete(wl.owned_pcs)
	for g_ in wl.owned_gl {
		delete(g_)
	}
	delete(wl.owned_gl)
	for f_ in wl.owned_fc {
		for face in f_ {
			delete(face.postscript_name)
		}
		delete(f_)
	}
	delete(wl.owned_fc)
	for h_ in wl.owned_ht {
		delete(h_)
	}
	delete(wl.owned_ht)
	for bg_ in wl.owned_bg {
		delete(bg_)
	}
	delete(wl.owned_bg)
	for m_ in wl.owned_med {
		delete(m_)
	}
	delete(wl.owned_med)
	for panel in wl.owned_pan {
		if panel.class_store != nil {
			r.store_destroy(panel.class_store)
			free(panel.class_store)
		}
	}
	delete(wl.owned_pan)
	if wl.media_ctx != nil {
		free(wl.media_ctx)
	}
}

make_r6_fixture :: proc() -> (wl: Workload, ok: bool) {
	wl.name = "r6_fixture"
	wl.logical = {200, 60}
	wl.clear = CLEAR_DEFAULT
	wl.expect_ink = true
	wl.is_timing = true
	view, built := build_shaped_plan(
		&wl,
		rl.Content{text = "The quick brown fox 日本語 jumps over the lazy dog, 12345."},
		rl.IRect{0, 0, 200, 60},
		16,
		20,
	)
	if !built {
		workload_destroy(&wl)
		return {}, false
	}
	params := default_params(view, wl.logical)
	params.gutter = rp.Gutter{}
	wl.owned_pan = make([]Panel_Spec, 1)
	wl.owned_pan[0] = Panel_Spec{view = view, params = params}
	wl.panels = wl.owned_pan
	return wl, true
}

// Primary workload from optimization.md:
// 1024x768 logical viewport, 32 rows of 80 ASCII A glyphs at 14 pt Helvetica,
// integer pens 10 points apart, baselines 22 points apart starting at (8,20),
// one color, no decorations, full mask and default limits.
make_dense_ascii :: proc(name: string, frac_clip: bool, backing_lines: int) -> (wl: Workload, ok: bool) {
	wl.name = name
	wl.logical = {1024, 768}
	wl.clear = CLEAR_DEFAULT
	wl.expect_ink = true
	wl.is_timing = true

	face, gid, adv, rok := resolve_helvetica_glyph("A", 14)
	if !rok {
		return {}, false
	}
	faces := make([]rl.Face, 1)
	faces[0] = face
	append(&wl.owned_fc, faces)

	ROWS :: 32
	COLS :: 80
	TOTAL :: ROWS * COLS

	// Build backing text of `backing_lines` lines of 80 'A's + '\n'.
	sb: strings.Builder
	strings.builder_init_len_cap(&sb, 0, backing_lines * (COLS + 1))
	line_buf: [COLS + 1]u8
	for i in 0 ..< COLS {
		line_buf[i] = 'A'
	}
	line_buf[COLS] = '\n'
	line_str := string(line_buf[:])
	for _ in 0 ..< backing_lines {
		strings.write_string(&sb, line_str)
	}
	backing := strings.to_string(sb)
	append(&wl.owned_text, backing)

	heights := make([]f32, backing_lines)
	for i in 0 ..< backing_lines {
		heights[i] = 22
	}
	append(&wl.owned_ht, heights)

	glyphs := make([]rl.Glyph, TOTAL)
	pieces := make([]rl.Piece, ROWS)
	rows := make([]rl.Row, ROWS)
	append(&wl.owned_gl, glyphs)
	append(&wl.owned_pcs, pieces)
	append(&wl.owned_rows, rows)

	style := rl.Style {
		weight = 400,
		color  = rl.Color{0.05, 0.05, 0.05, 1.0},
	}

	for row_i in 0 ..< ROWS {
		row_byte_start := uint(row_i * (COLS + 1))
		for col_i in 0 ..< COLS {
			idx := row_i * COLS + col_i
			b0 := row_byte_start + uint(col_i)
			glyphs[idx] = rl.Glyph {
				id      = gid,
				face    = 0,
				bytes   = d.Range{b0, b0 + 1},
				display = d.Range{uint(col_i), uint(col_i + 1)},
				pen     = rl.Point{f32(8 + col_i * 10), 0},
				advance = adv,
			}
		}
		pieces[row_i] = rl.Piece {
			display = d.Range{0, COLS},
			pen     = rl.Point{8, 0},
			style   = style,
			glyphs  = glyphs[row_i * COLS:(row_i + 1) * COLS],
		}
		top, err := rl.content_top(f32(row_i * 22))
		assert(err == .None)
		rows[row_i] = rl.Row {
			visual   = rl.Row_Visual{line = uint(row_i), wrap_index = 0, bytes = d.Range{row_byte_start, row_byte_start + COLS}},
			segment  = d.Range{row_byte_start, row_byte_start + COLS},
			display  = d.Range{0, COLS},
			content_top = top,
			height   = 22,
			baseline_offset = {0, 20},
			origin_x = 8,
			pieces   = pieces[row_i:row_i + 1],
		}
	}

	view := rl.View {
		text    = backing,
		inputs  = rl.Inputs{viewport = rl.IRect{0, 0, 1024, 768}, wrap_width = 1024, wrap = false},
		faces   = faces,
		rows    = rows,
		heights = heights,
	}
	params := default_params(view, wl.logical)
	if frac_clip {
		params.clip = gpu.Rect{10.3, 12.7, 980.4, 720.6}
	}
	wl.owned_pan = make([]Panel_Spec, 1)
	wl.owned_pan[0] = Panel_Spec{view = view, params = params}
	wl.panels = wl.owned_pan
	return wl, true
}

make_large_japanese :: proc() -> (wl: Workload, ok: bool) {
	wl.name = "large_japanese"
	wl.logical = {1024, 768}
	wl.clear = CLEAR_DEFAULT
	wl.expect_ink = true
	wl.is_timing = true

	lines := [?]string {
		"「絵巻」Metalレンダリング最適化：日本語テキスト描画の性能と正確性を検証する。第01行 ABC-123",
		"漢字・ひらがな・カタカナ・約物（「」、。・！）と数字0123456789が混在する自然な段落テスト。",
		"朝霧の晴れ間に広がる山並みを見渡しながら、エディタ画面のスクロールと再描画を計測します。",
		"高速なグリフアトラスとインスタンシング描画により、CPUエンコード負荷の削減を確認する。",
		"全角文字と半角英数(width=1024, height=768, scale=2x)の合成とクリッピング境界の整合性。",
		"変換中の未確定文字列（IMEコンポジション）と選択範囲ハイライトが正しく重なることを確認。",
		"複数のフォントフォールバック（Helvetica / HiraginoSans）が同一行内で正確に配置される。",
		"透過アルファ合成・下線・取り消し線・キャレット描画の順序不変条件を保持し続ける設計。",
	}

	sb: strings.Builder
	strings.builder_init(&sb)
	spans := make([dynamic]r.Rich_Span, context.temp_allocator)
	blocks := make([dynamic]r.Block_Entry, context.temp_allocator)

	sel_start := uint(0)
	sel_end := uint(0)
	mark_start := uint(0)
	mark_end := uint(0)

	for i in 0 ..< 34 {
		line_start := uint(strings.builder_len(sb))
		src := lines[i % len(lines)]
		strings.write_string(&sb, src)
		line_end := uint(strings.builder_len(sb))
		if i < 33 {
			strings.write_byte(&sb, '\n')
		}
		if i == 3 {
			sel_start = line_start + 6
		}
		if i == 5 {
			sel_end = line_end - 6
		}
		if i == 6 {
			mark_start = line_start + 3
			mark_end = line_start + 30
		}
		if i % 4 == 0 {
			append(&blocks, r.Block_Entry {
				line = uint(i),
				layout = r.Block_Layout{background = r.Opt(r.Rgba){true, {0.86, 0.90, 0.96, 0.45}}},
			})
		}
		// Style prefix and middle span with varied colors and underline.
		mid := line_start + 24
		if mid < line_end {
			append(&spans, r.Rich_Span {
				from  = line_start,
				to    = mid,
				color = r.Opt(r.Rgba){true, {0.10, 0.25, 0.65, 1.0}},
				bold  = r.Opt(bool){true, i % 3 == 0},
			})
			append(&spans, r.Rich_Span {
				from      = mid,
				to        = min(mid + 24, line_end),
				color     = r.Opt(r.Rgba){true, {0.65, 0.15, 0.15, 1.0}},
				underline = r.Opt(bool){true, i % 2 == 0},
			})
		}
	}

	body := strings.to_string(sb)
	append(&wl.owned_text, body)

	content := rl.Content {
		text      = body,
		selection = d.Selection{anchor = sel_start, head = sel_end},
		marked    = rl.Opt_Range{true, d.Range{mark_start, mark_end}},
		spans     = spans[:],
		blocks    = blocks[:],
	}
	view, built := build_shaped_plan(&wl, content, rl.IRect{40, 0, 984, 768}, 14, 22, true, .Bar)
	if !built {
		workload_destroy(&wl)
		return {}, false
	}
	params := default_params(view, wl.logical)
	params.gutter = GUTTER_STYLE
	wl.owned_pan = make([]Panel_Spec, 1)
	wl.owned_pan[0] = Panel_Spec{view = view, params = params}
	wl.panels = wl.owned_pan
	return wl, true
}

make_styled_ascii :: proc() -> (wl: Workload, ok: bool) {
	wl.name = "styled_ascii"
	wl.logical = {1024, 768}
	wl.clear = CLEAR_DEFAULT
	wl.expect_ink = true
	wl.is_timing = true

	lines := [?]string {
		"func encode_atlas_batch(enc: ^RenderEncoder, consts: []Atlas_Constants) -> int {",
		"    // Uniform scissor batches issue a single instanced TriangleStrip draw call.",
		"    if len(consts) == 0 { return 0 } // guard empty flush with zero Metal state",
		"    enc->setVertexBytes(consts[:n], 0); // 48 bytes * 85 <= 4080 bytes inline",
		"    let ratio: f64 = (median_b / median_a) * 100.0; // paired bootstrap CI95%",
		"    for i := 0; i < count; i += 1 { verify_bgra_pixels(ref[i], cand[i], 1e-6) }",
		"    return int(stats.batch_flushes + stats.page_switches + stats.scissor_sets);",
		"} // preserve exact alpha, clipping, order, 1x/2x Retina and OOM rollback gates",
	}

	sb: strings.Builder
	strings.builder_init(&sb)
	spans := make([dynamic]r.Rich_Span, context.temp_allocator)
	blocks := make([dynamic]r.Block_Entry, context.temp_allocator)

	sel_start := uint(0)
	sel_end := uint(0)

	colors := [5]r.Rgba {
		{0.55, 0.12, 0.60, 1.0}, // keyword purple
		{0.08, 0.35, 0.68, 1.0}, // identifier blue
		{0.12, 0.48, 0.22, 1.0}, // comment green
		{0.72, 0.28, 0.08, 1.0}, // literal orange
		{0.15, 0.15, 0.18, 1.0}, // punctuation dark
	}

	for i in 0 ..< 36 {
		line_start := uint(strings.builder_len(sb))
		src := lines[i % len(lines)]
		strings.write_string(&sb, src)
		line_end := uint(strings.builder_len(sb))
		if i < 35 {
			strings.write_byte(&sb, '\n')
		}
		if i == 8 {
			sel_start = line_start + 4
		}
		if i == 11 {
			sel_end = line_end - 8
		}
		if i % 6 == 0 {
			append(&blocks, r.Block_Entry {
				line = uint(i),
				layout = r.Block_Layout{background = r.Opt(r.Rgba){true, {0.95, 0.92, 0.80, 0.50}}},
			})
		}
		// Partition line into 4 styled spans with colors, bold/italic, underline/strike.
		ln := line_end - line_start
		seg := ln / 4
		for k in 0 ..< 4 {
			s0 := line_start + uint(k) * seg
			s1 := line_end if k == 3 else s0 + seg
			if s1 <= s0 {
				continue
			}
			append(&spans, r.Rich_Span {
				from      = s0,
				to        = s1,
				color     = r.Opt(r.Rgba){true, colors[(i + k) % len(colors)]},
				bold      = r.Opt(bool){true, k == 0 && i % 2 == 0},
				italic    = r.Opt(bool){true, k == 3 && i % 3 == 0},
				underline = r.Opt(bool){true, k == 1 && i % 4 == 0},
				strike    = r.Opt(bool){true, k == 2 && i % 7 == 0},
			})
		}
	}

	body := strings.to_string(sb)
	append(&wl.owned_text, body)

	content := rl.Content {
		text      = body,
		selection = d.Selection{anchor = sel_start, head = sel_end},
		spans     = spans[:],
		blocks    = blocks[:],
	}
	view, built := build_shaped_plan(&wl, content, rl.IRect{40, 0, 984, 768}, 14, 21, true, .Bar)
	if !built {
		workload_destroy(&wl)
		return {}, false
	}
	params := default_params(view, wl.logical)
	params.gutter = GUTTER_STYLE
	params.gutter.line_height = 21
	wl.owned_pan = make([]Panel_Spec, 1)
	wl.owned_pan[0] = Panel_Spec{view = view, params = params}
	wl.panels = wl.owned_pan
	return wl, true
}

// Public-API workload that puts gutter labels (gutter_mask) and text glyphs (text_mask)
// into the same Sprite span with zero separating quads, exercising the mixed-scissor batch
// fallback path in emit_sprites.
make_mixed_fallback :: proc() -> (wl: Workload, ok: bool) {
	wl.name = "mixed_fallback"
	wl.logical = {1024, 768}
	wl.clear = CLEAR_DEFAULT
	wl.expect_ink = true
	wl.is_timing = true

	sb: strings.Builder
	strings.builder_init(&sb)
	for i in 0 ..< 32 {
		strings.write_string(&sb, "AB")
		if i < 31 {
			strings.write_byte(&sb, '\n')
		}
	}
	body := strings.to_string(sb)
	append(&wl.owned_text, body)
	view, built := build_shaped_plan(&wl, rl.Content{text = body}, rl.IRect{40, 0, 984, 768}, 14, 22, false, .Bar)
	if !built {
		workload_destroy(&wl)
		return {}, false
	}
	params := default_params(view, wl.logical)
	params.gutter = GUTTER_STYLE
	params.gutter.background = rp.Color{0, 0, 0, 0} // transparent -> no quad separating gutter labels & text sprites
	wl.owned_pan = make([]Panel_Spec, 1)
	wl.owned_pan[0] = Panel_Spec{view = view, params = params}
	wl.panels = wl.owned_pan
	return wl, true
}

// Differential batch-boundary cases: exact glyph counts (0, 1, 84, 85, 86, 170, 171, 200)
// with overlapping premultiplied translucent colors and distinct glyph offsets around splits.
make_diff_count :: proc(name: string, count: int, clear: [4]f32) -> (wl: Workload, ok: bool) {
	wl.name = name
	wl.logical = {400, 200}
	wl.clear = clear
	wl.expect_ink = count > 0
	wl.is_timing = false

	face, gid_a, adv_a, rok1 := resolve_helvetica_glyph("A", 16)
	face_w, gid_w, adv_w, rok2 := resolve_helvetica_glyph("W", 16)
	if !rok1 || !rok2 {
		if rok1 {delete(face.postscript_name)}
		if rok2 {delete(face_w.postscript_name)}
		return {}, false
	}
	delete(face_w.postscript_name)

	faces := make([]rl.Face, 1)
	faces[0] = face
	append(&wl.owned_fc, faces)

	colors := [4]rl.Color {
		{0.90, 0.10, 0.10, 0.45},
		{0.10, 0.75, 0.20, 0.55},
		{0.10, 0.20, 0.90, 0.65},
		{0.80, 0.55, 0.05, 0.75},
	}

	rows := make([]rl.Row, 1)
	pieces := make([]rl.Piece, count)
	glyphs := make([]rl.Glyph, count)
	append(&wl.owned_rows, rows)
	append(&wl.owned_pcs, pieces)
	append(&wl.owned_gl, glyphs)

	for i in 0 ..< count {
		// Deliberately overlap glyphs in clusters and vary offsets across batch boundaries (84/85/86, 170/171).
		col := i % 35
		row := i / 35
		x := f32(8 + col * 7) + f32(i % 3) * 1.5
		y := f32(24 + row * 16) + f32(i % 2) * 2.0
		is_w := (i % 5 == 0) || (i == 84) || (i == 85) || (i == 169) || (i == 170)
		glyphs[i] = rl.Glyph {
			id      = gid_w if is_w else gid_a,
			face    = 0,
			pen     = rl.Point{x, 24 - y},
			advance = adv_w if is_w else adv_a,
		}
		pieces[i] = rl.Piece {
			pen    = rl.Point{x, 24 - y},
			style  = rl.Style{weight = 400, color = colors[i % len(colors)]},
			glyphs = glyphs[i:i + 1],
		}
	}
	rows[0] = rl.Row {
		height   = 180,
		baseline_offset = {0, 24},
		pieces   = pieces,
	}

	view := rl.View {
		inputs = rl.Inputs{viewport = rl.IRect{0, 0, 400, 200}, wrap_width = 400, wrap = false},
		faces  = faces,
		rows   = rows if count > 0 else nil,
	}
	params := default_params(view, wl.logical)
	wl.owned_pan = make([]Panel_Spec, 1)
	wl.owned_pan[0] = Panel_Spec{view = view, params = params}
	wl.panels = wl.owned_pan
	return wl, true
}

make_diff_neg_origin_frac :: proc() -> (wl: Workload, ok: bool) {
	wl.name = "diff_neg_origin_frac"
	wl.logical = {300, 140}
	wl.clear = CLEAR_SEMI
	wl.expect_ink = true
	wl.is_timing = false

	view, built := build_shaped_plan(
		&wl,
		rl.Content{text = "Negative origin 日本語 fractional clip test!\nSecond line 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ\nThird line overlaps bottom edge slightly."},
		rl.IRect{0, 0, 320, 160},
		16,
		22,
	)
	if !built {
		workload_destroy(&wl)
		return {}, false
	}
	params := default_params(view, wl.logical)
	params.origin = {-13.6, -7.4}
	params.bounds = gpu.Rect{0, 0, 300, 140}
	params.clip = gpu.Rect{4.3, 5.7, 275.2, 121.6}
	wl.owned_pan = make([]Panel_Spec, 1)
	wl.owned_pan[0] = Panel_Spec{view = view, params = params}
	wl.panels = wl.owned_pan
	return wl, true
}

make_diff_mixed_scripts_emoji :: proc() -> (wl: Workload, ok: bool) {
	wl.name = "diff_mixed_scripts_emoji"
	wl.logical = {460, 220}
	wl.clear = CLEAR_DEFAULT
	wl.expect_ink = true
	wl.is_timing = false

	body := "Latin & 日本語 & العربية & עברית & e\u0301 a\u0308 😀🚀🎨\nMixed sizes 12pt / 24pt with underline, strike, selection and mark!"
	spans := []r.Rich_Span {
		{from = 0, to = 18, color = r.Opt(r.Rgba){true, {0.1, 0.2, 0.7, 1.0}}, underline = r.Opt(bool){true, true}},
		{from = 20, to = 48, color = r.Opt(r.Rgba){true, {0.7, 0.1, 0.2, 0.85}}, strike = r.Opt(bool){true, true}},
		{from = 60, to = 82, font_size = r.Opt(f32){true, 22}, color = r.Opt(r.Rgba){true, {0.1, 0.5, 0.2, 1.0}}},
	}
	content := rl.Content {
		text      = body,
		selection = d.Selection{anchor = 5, head = 38},
		marked    = rl.Opt_Range{true, d.Range{60, 76}},
		spans     = spans,
	}
	view, built := build_shaped_plan(&wl, content, rl.IRect{40, 0, 420, 220}, 15, 24, true, .Block)
	if !built {
		workload_destroy(&wl)
		return {}, false
	}
	params := default_params(view, wl.logical)
	params.gutter = GUTTER_STYLE
	params.gutter.line_height = 24
	wl.owned_pan = make([]Panel_Spec, 1)
	wl.owned_pan[0] = Panel_Spec{view = view, params = params}
	wl.panels = wl.owned_pan
	return wl, true
}

make_diff_adjacent_panels_media :: proc(renderer: ^gpu.Renderer) -> (wl: Workload, ok: bool) {
	wl.name = "diff_adjacent_panels_media"
	wl.logical = {360, 120}
	wl.clear = CLEAR_DEFAULT
	wl.expect_ink = true
	wl.is_timing = false

	wl.media_ctx = new(Media_Ctx)
	wl.media_ctx.renderer = renderer

	view_left, ok1 := build_shaped_plan(&wl, rl.Content{text = "Left panel\n日本語とMedia\nLine 3"}, rl.IRect{0, 0, 180, 120}, 14, 20)
	if !ok1 {
		workload_destroy(&wl)
		return {}, false
	}
	raw_m := make([]rl.Media, 1)
	raw_m[0] = rl.Media{id = 42, rect = rl.IRect{10, -15, 70, 90}}
	pub_m := make([]rl.Media, 1)
	pub_m[0] = rl.Media{id = 42, rect = rl.IRect{10, 0, 70, 75}}
	append(&wl.owned_med, raw_m)
	append(&wl.owned_med, pub_m)
	view_left.raw_media = raw_m
	view_left.media = pub_m

	view_right, ok2 := build_shaped_plan(&wl, rl.Content{text = "Right panel\nAfter media callback\nABCD 1234"}, rl.IRect{0, 0, 180, 120}, 14, 20)
	if !ok2 {
		workload_destroy(&wl)
		return {}, false
	}

	p_left := default_params(view_left, wl.logical)
	p_left.bounds = gpu.Rect{0, 0, 180, 120}
	p_left.clip = p_left.bounds
	p_left.media = rp.Media_Provider{user = wl.media_ctx, draw = patterned_media_draw}

	p_right := default_params(view_right, wl.logical)
	p_right.origin = {180, 0}
	p_right.bounds = gpu.Rect{180, 0, 180, 120}
	p_right.clip = p_right.bounds

	wl.owned_pan = make([]Panel_Spec, 2)
	wl.owned_pan[0] = Panel_Spec{view = view_left, params = p_left}
	wl.owned_pan[1] = Panel_Spec{view = view_right, params = p_right}
	wl.panels = wl.owned_pan
	return wl, true
}

make_full_rows :: proc(name: string) -> (Workload, bool) {
	ROWS :: 2048
	LINE :: "0123456789012345678901234567890123456789"
	STRIDE :: len(LINE) + 1
	body, body_err := make([]u8, ROWS * STRIDE - 1)
	if body_err != nil {return {}, false}
	for i in 0 ..< ROWS {
		copy(body[i * STRIDE:], LINE)
		if i < ROWS - 1 {body[(i + 1) * STRIDE - 1] = '\n'}
	}
	wl := Workload{name = name, logical = {540, 32 * 22}, clear = CLEAR_DEFAULT, expect_ink = true, is_timing = true}
	if _, err := append(&wl.owned_text, string(body)); err != nil {
		delete(body)
		return {}, false
	}
	content := rl.Content{text = string(body)}
	strikes := [?]r.Rich_Span{
		{from = 0, to = 5, strike = {true, true}},
		{from = (ROWS - 1) * STRIDE, to = (ROWS - 1) * STRIDE + 5, strike = {true, true}},
	}
	if name == "full_rows_2048_strike" {content.spans = strikes[:]}
	view, built := build_shaped_plan(&wl, content, {40, 0, 500, 32 * 22}, 14, 22, false, .Bar, 1024 * 22)
	if !built || len(view.rows) != ROWS {
		workload_destroy(&wl)
		return {}, false
	}
	panels, panel_err := make([]Panel_Spec, 1)
	if panel_err != nil {
		workload_destroy(&wl)
		return {}, false
	}
	params := default_params(view, wl.logical)
	params.gutter = GUTTER_STYLE
	if name == "full_rows_2048_frac" {
		params.origin = {100.2, 33.2}
		wl.logical += {128, 64}
		params.bounds = {0, 0, wl.logical.x, wl.logical.y}
		params.clip = params.bounds
	}
	panels[0] = {view = view, params = params}
	wl.owned_pan = panels
	wl.panels = panels
	if name == "full_rows_2048_classes" {
		store, err := new(r.Rich_Store)
		if err != nil {
			workload_destroy(&wl)
			return {}, false
		}
		r.store_init(store)
		panels[0].class_store = store
		for index in 0 ..< 64 {
			start := uint(index * STRIDE)
			added, status := r.add_span(store, {from = start, to = start + 5, font_size = {true, 20}}, uint(len(body)))
			if !added || status != .None {
				workload_destroy(&wl)
				return {}, false
			}
		}
	}
	return wl, true
}

build_all_workloads :: proc(renderer: ^gpu.Renderer, include_diff, include_timing: bool) -> ([dynamic]Workload, bool) {
	list := make([dynamic]Workload)
	add :: proc(list: ^[dynamic]Workload, wl: Workload, ok: bool) -> bool {
		if !ok {
			return false
		}
		append(list, wl)
		return true
	}

	if !add(&list, make_r6_fixture()) {return list, false}
	if !add(&list, make_dense_ascii("dense_ascii", false, 32)) {return list, false}
	if !add(&list, make_dense_ascii("dense_ascii_frac_clip", true, 32)) {return list, false}
	if !add(&list, make_dense_ascii("vis_rows_32", false, 32)) {return list, false}
	if !add(&list, make_dense_ascii("vis_rows_32k", false, 32000)) {return list, false}
	if !add(&list, make_full_rows("full_rows_2048")) {return list, false}
	if include_timing {
		for name in ([?]string{"full_rows_2048_frac", "full_rows_2048_strike", "full_rows_2048_classes"}) {
			if !add(&list, make_full_rows(name)) {return list, false}
		}
	}
	if !add(&list, make_large_japanese()) {return list, false}
	if !add(&list, make_styled_ascii()) {return list, false}
	if !add(&list, make_mixed_fallback()) {return list, false}

	if include_diff {
		counts := [?]int{0, 1, 84, 85, 86, 170, 171, 200}
		for c in counts {
			nm_t := fmt.aprintf("diff_count_%d_trans", c)
			defer delete(nm_t)
			wl_t, ok_t := make_diff_count(strings.clone(nm_t), c, CLEAR_TRANSPARENT)
			if !ok_t {return list, false}
			append(&wl_t.owned_text, wl_t.name)
			append(&list, wl_t)

			nm_s := fmt.aprintf("diff_count_%d_semi", c)
			defer delete(nm_s)
			wl_s, ok_s := make_diff_count(strings.clone(nm_s), c, CLEAR_SEMI)
			if !ok_s {return list, false}
			append(&wl_s.owned_text, wl_s.name)
			append(&list, wl_s)
		}
		if !add(&list, make_diff_neg_origin_frac()) {return list, false}
		if !add(&list, make_diff_mixed_scripts_emoji()) {return list, false}
		if !add(&list, make_diff_adjacent_panels_media(renderer)) {return list, false}
	}
	return list, true
}

count_non_clear_bgra :: proc(bgra: []u8, clear: [4]f32) -> int {
	cr := u8(math.round(f64(clear[0]) * 255.0))
	cg := u8(math.round(f64(clear[1]) * 255.0))
	cb := u8(math.round(f64(clear[2]) * 255.0))
	ca := u8(math.round(f64(clear[3]) * 255.0))
	n := 0
	for i := 0; i + 3 < len(bgra); i += 4 {
		if bgra[i + 0] != cb || bgra[i + 1] != cg || bgra[i + 2] != cr || bgra[i + 3] != ca {
			n += 1
		}
	}
	return n
}

run_time_mode :: proc(rig: ^Rig, workloads: []Workload, filter_wl: string, filter_scale: int, warmup: int, samples: int) -> bool {
	scales := [2]f64{1, 2}
	buf := make([]Frame_Sample, samples)
	defer delete(buf)

	for &wl in workloads {
		if !wl.is_timing {
			continue
		}
		if filter_wl != "all" && wl.name != filter_wl {
			continue
		}
		for scale in scales {
			si := int(scale)
			if filter_scale != 0 && si != filter_scale {
				continue
			}

			// Fresh painter per workload/scale block so cold frame is genuinely cold.
			if !rig_init_painter(rig, rp.DEFAULT_LIMITS) {
				return false
			}
			target, tok := make_target(rig, wl.logical, scale)
			if !tok {
				_ = rig_destroy_painter(rig)
				return false
			}

			// Cold frame
			a0 := rig.track.total_allocation_count
			ab0 := rig.track.total_memory_allocated
			st0 := rp.painter_stats(&rig.painter)
			cold_sample: Frame_Sample
			if !run_frame(rig, target, wl.clear, wl.panels, &cold_sample, nil) {
				release_target(target)
				_ = rig_destroy_painter(rig)
				return false
			}
			st1 := rp.painter_stats(&rig.painter)
			cold_allocs := rig.track.total_allocation_count - a0
			cold_alloc_bytes := rig.track.total_memory_allocated - ab0
			cold_info := rp.painter_atlas_info(&rig.painter)

			// Warmup frames (untimed)
			for _ in 0 ..< warmup {
				if !run_frame(rig, target, wl.clear, wl.panels, nil, nil) {
					release_target(target)
					_ = rig_destroy_painter(rig)
					return false
				}
			}

			// Timed warm frames (no IO/readback/logging inside loop)
			wa0 := rig.track.total_allocation_count
			wab0 := rig.track.total_memory_allocated
			wst0 := rp.painter_stats(&rig.painter)
			for i in 0 ..< samples {
				if !run_frame(rig, target, wl.clear, wl.panels, &buf[i], nil) {
					release_target(target)
					_ = rig_destroy_painter(rig)
					return false
				}
			}
			wst1 := rp.painter_stats(&rig.painter)
			warm_allocs := rig.track.total_allocation_count - wa0
			warm_alloc_bytes := rig.track.total_memory_allocated - wab0
			warm_info := rp.painter_atlas_info(&rig.painter)

			release_target(target)
			if !rig_destroy_painter(rig) {
				return false
			}

			// Emit COLD summary line
			fmt.printf(
				"COLD\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n",
				wl.name,
				si,
				cold_sample.prepare_ns,
				cold_sample.encode_ns,
				cold_sample.frame_ns,
				cold_sample.gpu_ns,
				st1.sprite_draws - st0.sprite_draws,
				st1.quad_draws - st0.quad_draws,
				st1.batch_flushes - st0.batch_flushes,
				st1.page_switches - st0.page_switches,
				st1.scissor_sets - st0.scissor_sets,
				st1.glyph_hits - st0.glyph_hits,
				st1.glyph_misses - st0.glyph_misses,
				st1.uploads - st0.uploads,
				st1.upload_bytes - st0.upload_bytes,
				st1.page_creates - st0.page_creates,
				st1.page_resets - st0.page_resets,
				cold_info.pages,
				cold_info.bytes,
				cold_info.regions,
				cold_allocs,
				cold_alloc_bytes,
			)

			// Emit WARM_META summary line (per-frame averages for counts, totals for allocs/misses/uploads)
			fmt.printf(
				"WARM_META\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n",
				wl.name,
				si,
				samples,
				(wst1.sprite_draws - wst0.sprite_draws) / u64(samples),
				(wst1.quad_draws - wst0.quad_draws) / u64(samples),
				(wst1.batch_flushes - wst0.batch_flushes) / u64(samples),
				(wst1.page_switches - wst0.page_switches) / u64(samples),
				(wst1.scissor_sets - wst0.scissor_sets) / u64(samples),
				(wst1.glyph_hits - wst0.glyph_hits) / u64(samples),
				wst1.glyph_misses - wst0.glyph_misses,
				wst1.uploads - wst0.uploads,
				wst1.upload_bytes - wst0.upload_bytes,
				wst1.page_creates - wst0.page_creates,
				wst1.page_resets - wst0.page_resets,
				warm_info.pages,
				warm_info.bytes,
				warm_info.regions,
				warm_allocs,
				warm_alloc_bytes,
				target.pixels.x * target.pixels.y,
			)

			// Emit raw per-frame WARM sample lines
			for i in 0 ..< samples {
				fmt.printf(
					"SAMPLE\t%s\t%d\t%d\t%d\t%d\t%d\t%d\n",
					wl.name,
					si,
					i,
					buf[i].prepare_ns,
					buf[i].encode_ns,
					buf[i].frame_ns,
					buf[i].gpu_ns,
				)
			}
		}
	}
	return true
}

run_pixels_mode :: proc(rig: ^Rig, workloads: []Workload, filter_wl: string, filter_scale: int, out_dir: string) -> bool {
	scales := [2]f64{1, 2}
	cold_bgra := make([dynamic]u8)
	defer delete(cold_bgra)
	warm_bgra := make([dynamic]u8)
	defer delete(warm_bgra)

	for &wl in workloads {
		if filter_wl != "all" && wl.name != filter_wl {
			continue
		}
		for scale in scales {
			si := int(scale)
			if filter_scale != 0 && si != filter_scale {
				continue
			}

			if !rig_init_painter(rig, rp.DEFAULT_LIMITS) {
				return false
			}
			target, tok := make_target(rig, wl.logical, scale)
			if !tok {
				_ = rig_destroy_painter(rig)
				return false
			}

			st0 := rp.painter_stats(&rig.painter)
			if !run_frame(rig, target, wl.clear, wl.panels, nil, &cold_bgra) {
				release_target(target)
				_ = rig_destroy_painter(rig)
				return false
			}
			st1 := rp.painter_stats(&rig.painter)

			if !run_frame(rig, target, wl.clear, wl.panels, nil, &warm_bgra) {
				release_target(target)
				_ = rig_destroy_painter(rig)
				return false
			}
			st2 := rp.painter_stats(&rig.painter)

			release_target(target)
			if !rig_destroy_painter(rig) {
				return false
			}

			if len(cold_bgra) != len(warm_bgra) || string(cold_bgra[:]) != string(warm_bgra[:]) {
				fmt.eprintf("ERROR: cold != warm pixels for %s scale=%dx\n", wl.name, si)
				return false
			}

			ink := count_non_clear_bgra(cold_bgra[:], wl.clear)
			if wl.expect_ink && ink == 0 {
				fmt.eprintf("ERROR: expected positive ink for %s scale=%dx, got 0\n", wl.name, si)
				return false
			}
			if !wl.expect_ink && ink != 0 {
				fmt.eprintf("ERROR: expected 0 ink for empty fixture %s scale=%dx, got %d\n", wl.name, si, ink)
				return false
			}

			hash := fnv64(cold_bgra[:])
			if out_dir != "" {
				path := fmt.aprintf("%s/%s_%dx.bgra", out_dir, wl.name, si)
				defer delete(path)
				if werr := os.write_entire_file(path, cold_bgra[:]); werr != nil {
					fmt.eprintf("ERROR: write %s: %v\n", path, werr)
					return false
				}
			}

			fmt.printf(
				"PIXEL\t%s\t%d\t%d\t%d\t%d\t%016x\t%d\t%d\t%d\t%d\t%d\t%d\n",
				wl.name,
				si,
				target.pixels.x,
				target.pixels.y,
				ink,
				hash,
				st1.sprite_draws - st0.sprite_draws,
				st1.quad_draws - st0.quad_draws,
				st1.batch_flushes - st0.batch_flushes,
				st1.page_switches - st0.page_switches,
				st1.scissor_sets - st0.scissor_sets,
				st2.glyph_misses - st1.glyph_misses,
			)
		}
	}
	return true
}

run_info_mode :: proc(rig: ^Rig, workloads: []Workload) {
	NS.scoped_autoreleasepool()
	dev_name, st := gt.device_name(&rig.fixture)
	check_status(st)
	defer delete(dev_name)
	unified := gpu.unified_memory(gt.renderer(&rig.fixture))
	// Measure minimum non-zero monotonic tick step over 1000 iterations.
	min_dt := i64(max(i64))
	for _ in 0 ..< 1000 {
		t0 := time.tick_now()
		t1 := time.tick_now()
		dt := i64(time.tick_diff(t0, t1))
		if dt > 0 && dt < min_dt {
			min_dt = dt
		}
	}
	fmt.printf("INFO\tdevice\t%s\n", dev_name)
	fmt.printf("INFO\tunified_memory\t%v\n", unified)
	fmt.printf("INFO\ttick_min_nonzero_ns\t%d\n", min_dt)
	fmt.printf("INFO\tdefault_limits\tmax_frames=%d max_panels=%d max_cache_entries=%d max_cache_bytes=%d atlas_page_dim=%d max_atlas_pages=%d\n",
		rp.DEFAULT_LIMITS.max_frames,
		rp.DEFAULT_LIMITS.max_panels,
		rp.DEFAULT_LIMITS.max_cache_entries,
		rp.DEFAULT_LIMITS.max_cache_bytes,
		rp.DEFAULT_LIMITS.atlas_page_dim,
		rp.DEFAULT_LIMITS.max_atlas_pages,
	)
	for &wl in workloads {
		total_rows := 0
		total_glyphs := 0
		total_heights := 0
		total_bgs := 0
		for p in wl.panels {
			total_rows += len(p.view.rows)
			total_heights += rl.line_count(p.view)
			total_bgs += rl.background_count(p.view)
			for row in p.view.rows {
				for pc in row.pieces {
					total_glyphs += len(pc.glyphs)
				}
			}
		}
		fmt.printf(
			"WORKLOAD\t%s\ttiming=%v\tlogical=%.0fx%.0f\tpanels=%d\trows=%d\theights=%d\tglyphs=%d\tbgs=%d\n",
			wl.name,
			wl.is_timing,
			wl.logical.x,
			wl.logical.y,
			len(wl.panels),
			total_rows,
			total_heights,
			total_glyphs,
			total_bgs,
		)
	}
}

main :: proc() {
	mode := "time"
	filter_wl := "all"
	filter_scale := 0
	warmup := 30
	samples := 200
	retained_samples := 201
	out_dir := ""

	for arg in os.args[1:] {
		if strings.has_prefix(arg, "--mode=") {
			mode = arg[len("--mode="):]
		} else if strings.has_prefix(arg, "--workload=") {
			filter_wl = arg[len("--workload="):]
		} else if strings.has_prefix(arg, "--scale=") {
			v := arg[len("--scale="):]
			if v != "all" {
				if n, ok := strconv.parse_int(v); ok {
					filter_scale = n
				}
			}
		} else if strings.has_prefix(arg, "--warmup=") {
			if n, ok := strconv.parse_int(arg[len("--warmup="):]); ok && n >= 0 {
				warmup = n
			}
		} else if strings.has_prefix(arg, "--samples=") {
			if n, ok := strconv.parse_int(arg[len("--samples="):]); ok && n > 0 {
				samples = n
			}
		} else if strings.has_prefix(arg, "--retained-samples=") {
			if n, ok := strconv.parse_int(arg[len("--retained-samples="):]); ok && n > 0 {
				retained_samples = n
			}
		} else if strings.has_prefix(arg, "--out-dir=") {
			out_dir = arg[len("--out-dir="):]
		} else {
			fmt.eprintf("Unknown arg: %s\n", arg)
			os.exit(2)
		}
	}

	if mode == "edit" {
		if !run_edit_mode(filter_wl, warmup, samples, retained_samples) {
			os.exit(1)
		}
		return
	}

	rig: Rig
	if !rig_init_device(&rig) {
		os.exit(1)
	}
	defer rig_destroy_device(&rig)

	include_diff := mode == "pixels" || mode == "info"
	workloads, wok := build_all_workloads(gt.renderer(&rig.fixture), include_diff, mode == "time")
	defer {
		for &wl in workloads {
			workload_destroy(&wl)
		}
		delete(workloads)
	}
	if !wok {
		fmt.eprintln("ERROR: failed to build workloads")
		os.exit(1)
	}

	switch mode {
	case "info":
		run_info_mode(&rig, workloads[:])
	case "time":
		if !run_time_mode(&rig, workloads[:], filter_wl, filter_scale, warmup, samples) {
			os.exit(1)
		}
	case "pixels":
		if !run_pixels_mode(&rig, workloads[:], filter_wl, filter_scale, out_dir) {
			os.exit(1)
		}
	case:
		fmt.eprintf("Unknown mode: %s\n", mode)
		os.exit(2)
	}
}
