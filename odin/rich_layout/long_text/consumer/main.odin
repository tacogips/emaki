#+build darwin
package main

// Large external consumer for 16,777,216-byte Deseret and Em-Dash paragraphs.
//
// Usage: consumer <deseret|em-dash> <decimal_prepared_bytes>
//
// Exercises:
// 1. Exact single-segment control-replacement path (LF -> U+200B == N bytes)
//    plus N+1 Overflow rejection before shaping.
// 2. Short reference shaping run (ordinary path) to independently obtain real
//    glyph IDs, face PostScript name and advances (no ASCII fallback).
// 3. Real rich_editor.Panel document path (paragraph 0 + trailing empty LF
//    paragraph 1) in BOTH unwrapped and wrapped modes across Start, Middle and
//    Tail views with distinct source-anchored colored spans and selection
//    lengths (without modifying the corpus bytes), rendered via production
//    encode_frame + rich_paint + Gekko Metal BGRA readback.
// 4. Independent scalar-count offset verification, hit testing, IME bounds,
//    terminal byte & trailing empty LF row verification, near-tail edit + undo.
// 5. Peak RSS (<= 4 GiB), Odin Tracking_Allocator leak check (leaks=0), and
//    structured telemetry output before emitting LONG_TEXT_OK.

import "core:fmt"
import "core:hash"
import "core:math"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:sys/posix"
import "core:time"
import NS "core:sys/darwin/Foundation"
import rl "../.."
import rc "../../../rich_commands"
import re "../../../rich_editor"
import rich "../../../rich"
import rp "../../../rich_paint"
import t "../../../typography"
import rf "../../../../tests/render_frame"
import gpu "../../../../vendor/gekko/gpu"
import gputest "../../../../vendor/gekko/gputest"
import gtext "../../../../vendor/gekko/text"
import window "../../../../vendor/gekko/window"

MAX_RSS_BYTES :: u64(4) * 1024 * 1024 * 1024 // 4 GiB acceptance budget
LOGICAL :: [2]f64{400, 240}
PANEL_BOX :: gpu.Rect{8, 8, 384, 224}

Corpus_Kind :: enum {
	Deseret,
	Em_Dash,
}

Witness :: struct {
	name:       string,
	byte_from:  uint,
	byte_to:    uint,
	u16_from:   uint,
	u16_to:     uint,
	fg:         rl.Color,
	hl:         rl.Color,
	kind:       int, // 0=red, 1=green, 2=purple
}

Metal_Rig :: struct {
	fixture: gputest.Fixture,
	tp:      gtext.Painter,
	painter: rp.Painter,
}

rig_init :: proc(r: ^Metal_Rig, a: mem.Allocator) -> bool {
	if gputest.init(&r.fixture) != .Ok {
		fmt.eprintln("FAIL: gputest.init failed")
		return false
	}
	if gtext.painter_init(&r.tp, gputest.renderer(&r.fixture)) != .None {
		_ = gputest.destroy(&r.fixture)
		fmt.eprintln("FAIL: gtext.painter_init failed")
		return false
	}
	if rp.painter_init(&r.painter, gputest.renderer(&r.fixture), &r.tp, a) != .None {
		gtext.painter_destroy(&r.tp)
		_ = gputest.destroy(&r.fixture)
		fmt.eprintln("FAIL: rp.painter_init failed")
		return false
	}
	return true
}

rig_destroy :: proc(r: ^Metal_Rig) -> bool {
	ok := rp.painter_destroy(&r.painter) == .None
	gtext.painter_destroy(&r.tp)
	if gputest.destroy(&r.fixture) != .Ok {
		ok = false
	}
	return ok
}

Shot :: struct {
	w, h: int,
	rgba: []u8,
}

render_readback :: proc(r: ^Metal_Rig, p: ^re.Panel, a: mem.Allocator) -> (img: Shot, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	capture: rf.Frame
	pixels := [2]int{int(LOGICAL.x), int(LOGICAL.y)}
	if rf.begin(&capture, &r.fixture, pixels) != .Ok {
		fmt.eprintln("FAIL: render_frame.begin failed")
		return {}, false
	}
	defer rf.release(&capture)

	frame, gen, err := re.encode_frame(p, &r.painter, capture.cmd, capture.pass, LOGICAL, {})
	if err != .None {
		fmt.eprintfln("FAIL: encode_frame failed: %v", err)
		return {}, false
	}
	token, serr := rp.submit(&r.painter, frame)
	if serr != .None {
		_ = rp.abort(&r.painter, frame)
		fmt.eprintfln("FAIL: rp.submit failed: %v", serr)
		return {}, false
	}
	fin_ok := rf.finish(&capture, true) == .Ok
	comp_ok := rp.complete(&r.painter, token) == .None
	if !fin_ok || !comp_ok {
		_ = re.frame_finished(p, gen, false)
		fmt.eprintln("FAIL: GPU finish/complete failed")
		return {}, false
	}
	if re.frame_finished(p, gen, true) != .None {
		fmt.eprintln("FAIL: re.frame_finished failed")
		return {}, false
	}
	bgra, read_st := gputest.take_bgra(&capture.work, a)
	if read_st != .Ok {
		fmt.eprintln("FAIL: gputest.take_bgra failed")
		return {}, false
	}
	for i := 0; i < len(bgra); i += 4 {
		bgra[i], bgra[i + 2] = bgra[i + 2], bgra[i]
	}
	return Shot{w = capture.size.x, h = capture.size.y, rgba = bgra}, true
}

pixel_at :: proc(s: Shot, x, y: int) -> [4]int {
	o := 4 * (y * s.w + x)
	return {int(s.rgba[o]), int(s.rgba[o + 1]), int(s.rgba[o + 2]), int(s.rgba[o + 3])}
}

count_witness_pixels :: proc(s: Shot, rect: rl.Rect, kind: int) -> int {
	x0 := max(0, int(math.floor(f64(rect.x))) - 2)
	y0 := max(0, int(math.floor(f64(rect.y))) - 2)
	x1 := min(s.w, int(math.ceil(f64(rect.x + rect.w))) + 2)
	y1 := min(s.h, int(math.ceil(f64(rect.y + rect.h))) + 2)
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			px := pixel_at(s, x, y)
			switch kind {
			case 0: // red-tinted witness
				if px[0] - px[1] > 20 && px[0] > 100 {
					n += 1
				}
			case 1: // green-tinted witness
				if px[1] - px[0] > 18 && px[1] > 100 {
					n += 1
				}
			case 2: // purple/magenta-tinted witness
				if px[0] - px[1] > 15 && px[2] - px[1] > 15 {
					n += 1
				}
			}
		}
	}
	return n
}

count_unselected_dark_ink :: proc(s: Shot, panel_box: gpu.Rect, excl: rl.Rect) -> int {
	x0 := max(0, int(math.floor(panel_box.x)))
	y0 := max(0, int(math.floor(panel_box.y)))
	x1 := min(s.w, int(math.ceil(panel_box.x + panel_box.width)))
	y1 := min(s.h, int(math.ceil(panel_box.y + panel_box.height)))
	ex0 := int(math.floor(f64(excl.x))) - 1
	ey0 := int(math.floor(f64(excl.y))) - 1
	ex1 := int(math.ceil(f64(excl.x + excl.w))) + 1
	ey1 := int(math.ceil(f64(excl.y + excl.h))) + 1
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			if x >= ex0 && x < ex1 && y >= ey0 && y < ey1 {
				continue
			}
			px := pixel_at(s, x, y)
			// Neutral dark ink (non-background, low saturation).
			if px[0] < 160 && px[1] < 160 && px[2] < 160 && abs(px[0] - px[2]) < 30 {
				n += 1
			}
		}
	}
	return n
}

generate_corpus :: proc(kind: Corpus_Kind, target_prep: uint, a: mem.Allocator) -> (text: string, n_rep: uint, ok: bool) {
	if target_prep < 64 {
		return "", 0, false
	}
	switch kind {
	case .Deseret:
		if (target_prep - 4) % 4 != 0 {
			return "", 0, false
		}
		n_rep = (target_prep - 4) / 4
		src_len := n_rep * 4 + 2 // repeated U+10400 + 'a' + '\n'
		buf, err := make([]u8, int(src_len), a)
		if err != nil {
			return "", 0, false
		}
		at := 0
		for _ in 0 ..< n_rep {
			buf[at] = 0xF0
			buf[at + 1] = 0x90
			buf[at + 2] = 0x90
			buf[at + 3] = 0x80
			at += 4
		}
		buf[at] = 'a'
		buf[at + 1] = '\n'
		return string(buf), n_rep, true
	case .Em_Dash:
		if (target_prep - 7) % 3 != 0 {
			return "", 0, false
		}
		n_rep = (target_prep - 7) / 3
		src_len := 4 + n_rep * 3 + 1 // one U+10400 + repeated U+2014 + '\n'
		buf, err := make([]u8, int(src_len), a)
		if err != nil {
			return "", 0, false
		}
		buf[0], buf[1], buf[2], buf[3] = 0xF0, 0x90, 0x90, 0x80
		at := 4
		for _ in 0 ..< n_rep {
			buf[at] = 0xE2
			buf[at + 1] = 0x80
			buf[at + 2] = 0x94
			at += 3
		}
		buf[at] = '\n'
		return string(buf), n_rep, true
	}
	return "", 0, false
}

scalar_to_offsets :: proc(kind: Corpus_Kind, rep_idx: uint) -> (byte_off: uint, u16_off: uint) {
	switch kind {
	case .Deseret:
		return rep_idx * 4, rep_idx * 2
	case .Em_Dash:
		// rep_idx is 0-based index into repeated U+2014 (after leading U+10400).
		return 4 + rep_idx * 3, 2 + rep_idx
	}
	return 0, 0
}

peak_rss_bytes :: proc() -> u64 {
	ru: posix.rusage
	if posix.getrusage(.SELF, &ru) == .OK {
		return u64(ru.ru_maxrss)
	}
	return 0
}

run_consumer :: proc(corpus_name: string, kind: Corpus_Kind, target_prep: uint, a: mem.Allocator) -> bool {
	NS.scoped_autoreleasepool()
	t_start := time.now()

	corpus, n_rep, gen_ok := generate_corpus(kind, target_prep, a)
	if !gen_ok {
		fmt.eprintln("FAIL: invalid corpus parameters")
		return false
	}
	defer delete(corpus, a)

	if uint(len(corpus)) != target_prep - 2 {
		fmt.eprintfln("FAIL: source len %d != %d", len(corpus), target_prep - 2)
		return false
	}

	// 1. Short reference run (ordinary path) to obtain independent real glyph ID & face.
	ref_glyph_id: u16
	ref_face: string
	defer if len(ref_face) > 0 { delete(ref_face, a) }
	{
		rw: rl.Workspace
		rp_plan: rl.Plan
		if rl.workspace_init(&rw, a) != .None {
			fmt.eprintln("FAIL: ref workspace_init")
			return false
		}
		defer rl.workspace_destroy(&rw)
		defer rl.plan_destroy(&rp_plan)
		ref_text := "\U00010400\U00010400\U00010400\U00010400\U00010400\U00010400a" if kind == .Deseret else "\U00010400————————————"
		ref_opts := rl.Options{
			inputs     = rl.Inputs{viewport = {0, 0, 400, 120}, wrap = false, wrap_width = 400},
			font       = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
			foreground = {0, 0, 0, 1},
		}
		if rl.build(&rp_plan, &rw, rl.Content{text = ref_text}, ref_opts) != .None {
			fmt.eprintln("FAIL: short reference build failed")
			return false
		}
		rv := rl.view(&rp_plan)
		found_ref := false
		zero_four := rl.R{0, 4}
		for pc in rv.rows[0].pieces {
			for g in pc.glyphs {
				if (kind == .Deseret && g.bytes == zero_four) || (kind == .Em_Dash && g.bytes.from >= 4) {
					ref_glyph_id = g.id
					fname := rv.faces[g.face].postscript_name
					fbuf, _ := make([]u8, len(fname), a)
					copy(fbuf, fname)
					ref_face = string(fbuf)
					found_ref = true
					break
				}
			}
			if found_ref {
				break
			}
		}
		if !found_ref || ref_glyph_id == 0 {
			fmt.eprintln("FAIL: short reference glyph missing or .notdef")
			return false
		}
		fmt.printfln("REFERENCE corpus=%s glyph_id=%d face=%s", corpus_name, ref_glyph_id, ref_face)
	}

	// 2. Exact single-segment control-replacement probe (prepared == target_prep) + N+1 rejection.
	{
		pw: rl.Workspace
		pp: rl.Plan
		if rl.workspace_init(&pw, a) != .None {
			fmt.eprintln("FAIL: probe workspace_init")
			return false
		}
		defer rl.workspace_destroy(&pw)
		defer rl.plan_destroy(&pp)
		probe_opts := rl.Options{
			inputs     = rl.Inputs{viewport = {0, 0, 384, 224}, wrap = false, wrap_width = 384},
			font       = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
			foreground = {0, 0, 0, 1},
		}
		t0 := time.now()
		prep_len, pstats, perr := rl.probe_single_segment(&pp, &pw, corpus, probe_opts)
		probe_ms := time.duration_milliseconds(time.since(t0))
		if perr != .None || prep_len != target_prep {
			fmt.eprintfln("FAIL: single-segment probe err=%v prep=%d want=%d", perr, prep_len, target_prep)
			return false
		}
		if pstats.max_request_bytes > rl.LONG_REQUEST_MAX_BYTES || pstats.max_request_units > rl.LONG_REQUEST_MAX_UNITS {
			fmt.eprintfln("FAIL: probe exceeded request ceiling bytes=%d units=%d", pstats.max_request_bytes, pstats.max_request_units)
			return false
		}
		if pstats.retained_glyphs > rl.LONG_MAX_RETAINED_GLYPHS || pstats.retained_positions > rl.LONG_MAX_RETAINED_POSITIONS {
			fmt.eprintfln("FAIL: probe exceeded retention budget glyphs=%d pos=%d", pstats.retained_glyphs, pstats.retained_positions)
			return false
		}
		fmt.printfln("SINGLE_SEGMENT corpus=%s prepared=%d ms=%.1f reqs=%d max_req_bytes=%d max_req_units=%d retained_glyphs=%d retained_pos=%d peak_cf=%d",
			corpus_name, prep_len, probe_ms, pstats.shaping_requests, pstats.max_request_bytes, pstats.max_request_units,
			pstats.retained_glyphs, pstats.retained_positions, pstats.peak_cf_live)

		// N+1 overflow rejection before any shaping (when exercising the inclusive byte limit).
		if target_prep == rl.LONG_MAX_TEXT_BYTES {
			over_buf, oerr := make([]u8, len(corpus) + 1, a)
			if oerr != nil {
				fmt.eprintln("FAIL: OOM allocating N+1 probe")
				return false
			}
			defer delete(over_buf, a)
			copy(over_buf[:len(corpus) - 1], corpus[:len(corpus) - 1])
			over_buf[len(corpus) - 1] = 'a'
			over_buf[len(corpus)] = '\n'
			over_prep, over_stats, ov_err := rl.probe_single_segment(&pp, &pw, string(over_buf), probe_opts)
			if ov_err != .Overflow || over_prep != target_prep + 1 || over_stats.shaping_requests != 0 {
				fmt.eprintfln("FAIL: N+1 overflow check err=%v prep=%d reqs=%d", ov_err, over_prep, over_stats.shaping_requests)
				return false
			}
		}
	}

	// 3. Build 3 distinct source-anchored witness spans without modifying corpus text.
	// Align em-dash indices to multiples of 3 so SFNS 3-em-dash ligatures align cleanly.
	mid_i := (n_rep / 2 / 3) * 3
	tail_i := ((n_rep - 12) / 3) * 3
	start_i := uint(3)

	b0_from, u0_from := scalar_to_offsets(kind, start_i)
	b0_to, u0_to := scalar_to_offsets(kind, start_i + 3)
	b1_from, u1_from := scalar_to_offsets(kind, mid_i)
	b1_to, u1_to := scalar_to_offsets(kind, mid_i + 6)
	b2_from, u2_from := scalar_to_offsets(kind, tail_i)
	b2_to, u2_to := scalar_to_offsets(kind, tail_i + 9)

	witnesses := [3]Witness{
		{"start", b0_from, b0_to, u0_from, u0_to, {0.88, 0.08, 0.08, 1}, {0.95, 0.25, 0.25, 0.45}, 0},
		{"middle", b1_from, b1_to, u1_from, u1_to, {0.06, 0.65, 0.16, 1}, {0.20, 0.85, 0.30, 0.45}, 1},
		{"tail", b2_from, b2_to, u2_from, u2_to, {0.72, 0.08, 0.78, 1}, {0.80, 0.28, 0.86, 0.45}, 2},
	}

	store: rich.Rich_Store
	rich.store_init(&store, a)
	defer rich.store_destroy(&store)
	for wt in witnesses {
		added, serr := rich.add_span(&store, rich.Rich_Span{
			from      = wt.byte_from,
			to        = wt.byte_to,
			color     = {true, wt.fg},
			highlight = {true, wt.hl},
		}, uint(len(corpus)))
		if serr != .None || !added {
			fmt.eprintfln("FAIL: add_span %s failed: %v", wt.name, serr)
			return false
		}
	}

	rig: Metal_Rig
	if !rig_init(&rig, a) {
		return false
	}
	defer {
		if !rig_destroy(&rig) {
			fmt.eprintln("FAIL: rig_destroy failed")
		}
	}

	// Exercise BOTH unwrapped (wrap=false) and wrapped (wrap=true) modes through real rich_editor.Panel!
	for wrap_mode in ([?]bool{false, true}) {
		mode_name := "wrapped" if wrap_mode else "unwrapped"
		style := re.Style{
			font        = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
			wrap        = wrap_mode,
			cursor      = .Bar,
			foreground  = {0.05, 0.05, 0.05, 1},
			caret       = {0, 0, 0, 1},
			composition = {0, 0, 1, 1},
		}
		panel, perr_new := new(re.Panel, a)
		if perr_new != nil {
			fmt.eprintfln("FAIL: %s new(Panel) OOM", mode_name)
			return false
		}
		defer free(panel, a)
		if err := re.init(panel, corpus, &store, style, a); err != .None {
			fmt.eprintfln("FAIL: %s re.init err=%v", mode_name, err)
			return false
		}
		defer _ = re.destroy(panel)

		vp := re.Viewport{
			bounds  = PANEL_BOX,
			clip    = PANEL_BOX,
			metrics = window.Metrics{width = LOGICAL.x, height = LOGICAL.y, scale = 1, pixel_w = int(LOGICAL.x), pixel_h = int(LOGICAL.y), revision = 1},
			focused = true,
		}
		if cfg := re.configure(panel, vp, style); cfg.err != .None {
			fmt.eprintfln("FAIL: %s re.configure err=%v", mode_name, cfg.err)
			return false
		}

		// Cold layout.
		t_cold := time.now()
		if err := re.layout(panel); err != .None {
			fmt.eprintfln("FAIL: %s cold layout err=%v", mode_name, err)
			return false
		}
		cold_ms := time.duration_milliseconds(time.since(t_cold))
		cstats := re.long_stats(panel)
		if cstats.max_request_bytes > rl.LONG_REQUEST_MAX_BYTES || cstats.max_request_units > rl.LONG_REQUEST_MAX_UNITS {
			fmt.eprintfln("FAIL: %s cold max_req exceeded: %d / %d", mode_name, cstats.max_request_bytes, cstats.max_request_units)
			return false
		}
		bytes_per_sec := f64(target_prep) / max(cold_ms / 1000.0, 0.001)
		fmt.printfln("COLD mode=%s corpus=%s ms=%.1f bytes_per_s=%.0f reqs=%d max_req_b=%d max_req_u=%d mat_rows=%d glyphs=%d pos=%d peak_cf=%d",
			mode_name, corpus_name, cold_ms, bytes_per_sec, cstats.shaping_requests, cstats.max_request_bytes, cstats.max_request_units,
			cstats.materialized_rows, cstats.retained_glyphs, cstats.retained_positions, cstats.peak_cf_live)

		frame_hashes: [3]u64
		sel_widths: [3]f32

		for wt, wi in witnesses {
			// Select witness range and reveal via real rich_editor dispatch + layout.
			t_warm := time.now()
			sres := re.dispatch(panel, re.Event{
				kind   = .Select,
				target = rc.Optional_Range{true, rc.UTF16_Range{wt.u16_from, wt.u16_to}},
			})
			if sres.err != .None {
				fmt.eprintfln("FAIL: %s %s select err=%v", mode_name, wt.name, sres.err)
				return false
			}
			if lerr := re.layout(panel); lerr != .None {
				fmt.eprintfln("FAIL: %s %s warm layout err=%v", mode_name, wt.name, lerr)
				return false
			}
			warm_ms := time.duration_milliseconds(time.since(t_warm))
			wstats := re.long_stats(panel)
			if wstats.cold_index_builds != 0 || wstats.warm_index_hits == 0 {
				fmt.eprintfln("FAIL: %s %s expected warm index hit, got cold=%d warm=%d", mode_name, wt.name, wstats.cold_index_builds, wstats.warm_index_hits)
				return false
			}
			if wstats.max_request_bytes > rl.LONG_REQUEST_MAX_BYTES || wstats.retained_glyphs > rl.LONG_MAX_RETAINED_GLYPHS {
				fmt.eprintfln("FAIL: %s %s budget exceeded", mode_name, wt.name)
				return false
			}

			// Verify resident glyph spans, expected real glyph ID, and IME/hit queries.
			view, vok := re.view(panel)
			if !vok || len(view.rows) == 0 {
				fmt.eprintfln("FAIL: %s %s view missing or empty", mode_name, wt.name)
				return false
			}
			saw_witness_glyph := false
			saw_ref_id := false
			for row in view.rows {
				for pc in row.pieces {
					for g in pc.glyphs {
						if g.bytes.from >= wt.byte_from && g.bytes.to <= wt.byte_to {
							saw_witness_glyph = true
							if g.id == ref_glyph_id && view.faces[g.face].postscript_name == ref_face {
								saw_ref_id = true
							}
						}
					}
				}
			}
			if !saw_witness_glyph || !saw_ref_id {
				fmt.eprintfln("FAIL: %s %s witness glyph missing (saw=%v ref=%v)", mode_name, wt.name, saw_witness_glyph, saw_ref_id)
				return false
			}

			// Independent IME bounds & hit test.
			bounds, bok := re.bounds_for_range(panel, rc.UTF16_Range{wt.u16_from, wt.u16_to})
			if !bok || bounds.w <= 0 || bounds.h <= 0 {
				fmt.eprintfln("FAIL: %s %s bounds_for_range failed", mode_name, wt.name)
				return false
			}
			sel_widths[wi] = bounds.w
			hit_u16, hok := re.character_index(panel, rl.Point{bounds.x + bounds.w * 0.5, bounds.y + bounds.h * 0.5})
			if !hok || hit_u16 < wt.u16_from || hit_u16 > wt.u16_to {
				fmt.eprintfln("FAIL: %s %s character_index=%d outside [%d, %d]", mode_name, wt.name, hit_u16, wt.u16_from, wt.u16_to)
				return false
			}

			// Render via real Metal pipeline and read back BGRA pixels.
			img, rok := render_readback(&rig, panel, a)
			if !rok {
				return false
			}
			defer delete(img.rgba, a)

			wit_px := count_witness_pixels(img, bounds, wt.kind)
			dark_px := count_unselected_dark_ink(img, PANEL_BOX, bounds)
			if wit_px < 10 {
				fmt.eprintfln("FAIL: %s %s witness pixels too few: %d in rect %v", mode_name, wt.name, wit_px, bounds)
				return false
			}
			if dark_px < 10 {
				fmt.eprintfln("FAIL: %s %s neighboring unselected dark ink missing: %d", mode_name, wt.name, dark_px)
				return false
			}
			frame_hashes[wi] = hash.fnv64a(img.rgba)

			fmt.printfln("VIEW mode=%s view=%s ms=%.2f bounds_w=%.1f wit_px=%d dark_px=%d hit_u16=%d hash=%x",
				mode_name, wt.name, warm_ms, bounds.w, wit_px, dark_px, hit_u16, frame_hashes[wi])
		}

		// Verify all 3 rendered frames are distinct and selection lengths grow.
		if frame_hashes[0] == frame_hashes[1] || frame_hashes[1] == frame_hashes[2] || frame_hashes[0] == frame_hashes[2] {
			fmt.eprintfln("FAIL: %s rendered views not distinct: %v", mode_name, frame_hashes)
			return false
		}
		if !(sel_widths[0] < sel_widths[1] && sel_widths[1] < sel_widths[2]) {
			fmt.eprintfln("FAIL: %s selection widths did not grow: %v", mode_name, sel_widths)
			return false
		}

		// Verify terminal ownership of paragraph 0 end AND trailing empty LF paragraph 1!
		para0_end_byte := uint(len(corpus) - 1) // right before '\n'
		doc_end_u16 := re.length_utf16(panel)
		if sres := re.dispatch(panel, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{doc_end_u16, doc_end_u16}}}); sres.err != .None {
			fmt.eprintfln("FAIL: %s select doc end err=%v", mode_name, sres.err)
			return false
		}
		if err := re.layout(panel); err != .None {
			fmt.eprintfln("FAIL: %s layout doc end err=%v", mode_name, err)
			return false
		}
		tv, tvok := re.view(panel)
		if !tvok || len(tv.heights) != 2 {
			fmt.eprintfln("FAIL: %s expected 2 paragraphs (para0 + empty LF para1), got %d", mode_name, len(tv.heights))
			return false
		}
		found_empty_para1 := false
		end_range := rl.R{uint(len(corpus)), uint(len(corpus))}
		for row in tv.rows {
			if row.visual.line == 1 && row.visual.bytes == end_range {
				found_empty_para1 = true
			}
		}
		if !found_empty_para1 {
			fmt.eprintfln("FAIL: %s trailing empty LF paragraph 1 row missing", mode_name)
			return false
		}

		// Near-tail edit and undo restore (on unwrapped mode after tail view).
		if !wrap_mode {
			t_edit := time.now()
			// Replace last scalar of paragraph 0 (1 scalar before '\n') with 'Z', then undo!
			edit_u16_end := doc_end_u16 - 1
			edit_u16_start := edit_u16_end - 1
			if sres := re.dispatch(panel, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{edit_u16_start, edit_u16_end}}}); sres.err != .None {
				fmt.eprintfln("FAIL: near-tail select err=%v", sres.err)
				return false
			}
			if ires := re.dispatch(panel, re.Event{kind = .Insert, text = "Z"}); ires.err != .None || !ires.changed {
				fmt.eprintfln("FAIL: near-tail insert err=%v", ires.err)
				return false
			}
			if lerr := re.layout(panel); lerr != .None {
				fmt.eprintfln("FAIL: near-tail layout err=%v", lerr)
				return false
			}
			edit_ms := time.duration_milliseconds(time.since(t_edit))
			ev, evok := re.view(panel)
			if !evok || ev.text[len(ev.text) - 2] != 'Z' {
				fmt.eprintln("FAIL: near-tail edited byte 'Z' missing")
				return false
			}
			// Restore original scalar (via undo when within document history budget,
			// otherwise via direct near-tail replacement edit).
			restored_via_undo := false
			if re.state(panel).history.undo > 0 {
				if ures := re.dispatch(panel, re.Event{kind = .Key, key = "z", mods = {.Command}}); ures.err != .None || !ures.changed {
					fmt.eprintfln("FAIL: near-tail undo err=%v changed=%v", ures.err, ures.changed)
					return false
				}
				restored_via_undo = true
			} else {
				orig_scalar := "a" if kind == .Deseret else "\u2014"
				if sres := re.dispatch(panel, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{edit_u16_start, edit_u16_start + 1}}}); sres.err != .None {
					fmt.eprintfln("FAIL: near-tail restore select err=%v", sres.err)
					return false
				}
				if ires := re.dispatch(panel, re.Event{kind = .Insert, text = orig_scalar}); ires.err != .None || !ires.changed {
					fmt.eprintfln("FAIL: near-tail restore insert err=%v", ires.err)
					return false
				}
			}
			if lerr := re.layout(panel); lerr != .None {
				fmt.eprintfln("FAIL: near-tail restore layout err=%v", lerr)
				return false
			}
			rv2, rv2ok := re.view(panel)
			if !rv2ok || uint(len(rv2.text)) != uint(len(corpus)) || rv2.text[para0_end_byte] != '\n' || rv2.text[len(rv2.text) - 2] != corpus[len(corpus) - 2] {
				fmt.eprintln("FAIL: near-tail restore did not restore original corpus")
				return false
			}
			fmt.printfln("NEAR_TAIL_EDIT corpus=%s ms=%.1f restored=true undo=%v", corpus_name, edit_ms, restored_via_undo)
		}
	}

	rss := peak_rss_bytes()
	total_ms := time.duration_milliseconds(time.since(t_start))
	fmt.printfln("SUMMARY corpus=%s total_ms=%.1f peak_rss_mib=%.1f", corpus_name, total_ms, f64(rss) / (1024.0 * 1024.0))
	if rss > MAX_RSS_BYTES {
		fmt.eprintfln("FAIL: peak RSS %d exceeded 4 GiB budget %d", rss, MAX_RSS_BYTES)
		return false
	}
	return true
}

run_main :: proc() -> int {
	if len(os.args) != 3 {
		fmt.eprintfln("usage: %s <deseret|em-dash> <decimal_prepared_bytes>", os.args[0])
		return 2
	}
	corpus_name := os.args[1]
	kind: Corpus_Kind
	switch corpus_name {
	case "deseret":
		kind = .Deseret
	case "em-dash":
		kind = .Em_Dash
	case:
		fmt.eprintfln("unknown corpus: %s", corpus_name)
		return 2
	}
	target_u64, ok_n := strconv.parse_u64_of_base(os.args[2], 10)
	if !ok_n || target_u64 == 0 {
		fmt.eprintfln("invalid byte count: %s", os.args[2])
		return 2
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	ok := run_consumer(corpus_name, kind, uint(target_u64), tracked)
	leaks := len(track.allocation_map)
	bad_frees := len(track.bad_free_array)
	if leaks > 0 || bad_frees > 0 {
		fmt.eprintfln("FAIL: memory leaks=%d bad_frees=%d", leaks, bad_frees)
		shown := 0
		for _, entry in track.allocation_map {
			if shown < 10 {
				fmt.eprintfln("  leak %d bytes at %v", entry.size, entry.location)
				shown += 1
			}
		}
		return 3
	}
	if !ok {
		return 1
	}
	fmt.printfln("LONG_TEXT_OK corpus=%s native_bytes=%d views=3 leaks=0", corpus_name, target_u64)
	return 0
}

main :: proc() {
	os.exit(run_main())
}
