#+test
#+build darwin
package terminal_view

import "core:testing"
import "core:fmt"
import "base:runtime"
import text "../../../vendor/gekko/text"
import gt "../../../vendor/gekko/gputest"
import "core:strings"
import term ".."

@(test)
partial_strip_retirement :: proc(t: ^testing.T) {
	for close_early in ([2]bool{true, false}) {
		s: term.Session
		v: View
		if !testing.expect(t, term.session_init(&s, {cwd="/", home="/", generation=1}) == .None) {return}
		defer term.session_destroy(&s)
		if !testing.expect(t, view_init(&v, &s)) {return}
		defer view_destroy(&v)
		v.retire_cap = 1
		e := new(Row_Entry, v.allocator)
		v.cache[0] = e
		e.strips = make([]Strip, 3, v.allocator)
		e.sprite_ok = true
		e.scale = {2, 2}
		key := Strip_Coverage{20, {12, 46, 400, 200}, {424, 258}, {848,516}}
		e.coverage = key
		for &slot in e.strips {slot.sprite.ready = true}
		e.strips[0].empty_upload = true

		filler := e.strips[1].sprite
		testing.expect(t, retire_sprite(&v, &filler))
		testing.expect(t, !entry_retire_sprites(&v, e))
		testing.expect(t, e.sprite_ok && e.scale == [2]f64{2,2} && e.coverage == key)
		for slot in e.strips {testing.expect(t, slot.sprite.ready)}
		testing.expect(t, view_collect(&v, {settled = true}) == 1)
		testing.expect(t, !entry_destroy(&v, e, true))
		testing.expect(t, !e.sprite_ok && e.coverage == Strip_Coverage{} && e.scale == [2]f64{})
		testing.expect(t, e.strips[0].sprite.ready && !e.strips[1].sprite.ready && e.strips[2].sprite.ready)
		if close_early {continue}
		testing.expect(t, view_collect(&v, {settled = true}) == 1)
		testing.expect(t, entry_retire_sprites(&v, e))
		testing.expect(t, e.strips == nil && v.stats.sprites_retired == 3)
		testing.expect(t, view_collect(&v, {settled = true}) == 1)
	}
}

// Exercise one encode against a real attachment whose command buffer is
// discarded unsubmitted. The real command handle is passed: a nil handle
// makes composite preflight fail for every otherwise-complete frame, which
// would mask genuine build failures behind a permanent Encode rejection.
// Allocate the target outside the injected frame allocator.
encode_unsubmitted :: proc(t: ^testing.T, g: ^Rig) -> bool {
	return encode_with_command(t, g, true)
}

// Same rig, but deliberately passes a nil command handle: composite must
// reject permanently with Frame_Failure.Encode and submit nothing.
encode_nil_command :: proc(t: ^testing.T, g: ^Rig) -> bool {
	return encode_with_command(t, g, false)
}

@(private = "file")
encode_with_command :: proc(t: ^testing.T, g: ^Rig, real_cmd: bool) -> bool {
	tmp := context.temp_allocator
	context.temp_allocator = context.allocator
	size := [2]int{g.v.m.pixel_w, g.v.m.pixel_h}
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&g.gpu, &color, size, .Private), gt.Status.Ok) {return false}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	cmd: gt.Command
	if !testing.expect_value(t, gt.begin(&g.gpu, &cmd, &color, size), gt.Status.Ok) {return false}
	defer testing.expect_value(t, gt.discard(&cmd), gt.Status.Ok)
	pass, status := gt.pass(&cmd, .Clear)
	if !testing.expect_value(t, status, gt.Status.Ok) {return false}
	context.temp_allocator = tmp
	// Encode at the rig's current logical size (render sets it from its
	// lw/lh arguments), falling back to LW/LH before any resize.
	lw := g.v.m.width if g.v.m.width > 0 else LW
	lh := g.v.m.height if g.v.m.height > 0 else LH
	return view_encode(&g.v, gt.handle(&cmd) if real_cmd else nil, pass, lw, lh)
}

@(test)
oversized_prompt_scroll :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	v := &g.v
	term.session_insert_text(&g.s, strings.repeat("日本語Abc", 750, context.temp_allocator))
	v.reveal_x = true
	for scale in ([4]f64{1, 1.25, 1.5, 2}) {
		width :: 4301
		if _, ok := render(t, &g, width, 180, scale); !ok {return}
		e := v.cache[view_rows(v)-1]
		if !testing.expect(t, e != nil && len(e.strips) >= 2 && e.sprite.texture == nil) {return}
		if !testing.expect(t, v.scroll_x > 0 && e.coverage.scroll_x == v.scroll_x) {return}
		for slot in e.strips {
			testing.expect(t, slot.sprite.texture != nil && slot.to-slot.from <= STRIP_BYTE_LIMIT)
		}
		before := v.stats
		if _, ok := render(t, &g, width, 180, scale); !ok {return}
		testing.expect(t, v.stats.row_upload_attempts == before.row_upload_attempts)
		v.scroll_x, v.reveal_x = 0, false
		if _, ok := render(t, &g, width, 180, scale); !ok {return}
		testing.expect(t, e.coverage.scroll_x == 0 && e.strips[0].from == 0)
		testing.expect(t, v.stats.row_upload_attempts > before.row_upload_attempts)
		v.reveal_x = true
	}
}

@(test)
strip_seam_matches_single_sprite :: proc(t: ^testing.T) {
	for scale in ([4]f64{1, 1.25, 1.5, 2}) {
		g: Rig
		line := strings.repeat("█", 635, context.temp_allocator)
		out := strings.concatenate({"\x1b[1;3;31m",line,"\x1b[0m\n"}, context.temp_allocator)
		if !rig_open(t, &g, 0, out) {return}
		defer rig_close(t, &g)
		width :: 4313
		full, ok := render(t, &g, width, 200, scale)
		if !ok {return}
		p, present := locate(&g, line)
		if !testing.expect(t, present && p.e.sprite.texture != nil) {return}
		e := p.e
		if !testing.expect(t, entry_retire_sprites(&g.v, e)) {return}
		e.slice_scale = g.v.scale
		split, drawn := render(t, &g, width, 200, scale)
		if !drawn || !testing.expect(t, len(e.strips) >= 2) {return}
		seam := int(e.strips[1].clip.x*g.v.scale.x + 0.5)
		ink, mismatch, peak := 0, 0, 0
		for y in int(HEADER_H*scale)..<full.h {
			for x in seam-16..<seam+16 {
				c := pixel(full,x,y)
				if c[0] > c[1]+40 {ink += 1}
				actual := pixel(split,x,y)
				if c != actual {mismatch += 1}
				for channel in 0..<3 {peak = max(peak, abs(c[channel]-actual[channel]))}
			}
		}
		testing.expectf(t, ink > 24 && mismatch == 0, "scale=%v ink=%d mismatch=%d peak=%d pen=%v", scale, ink, mismatch, peak, e.strips[1].pen_x*g.v.scale.x)
	}
}

@(private = "file")
After_Upload :: struct {
	v: ^View,
	before: u64,
	backing: runtime.Allocator,
	hit: bool,
}

@(private = "file")
fail_after_upload :: proc(
	data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
	old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	f := (^After_Upload)(data)
	if size > 0 && f.v.stats.sprites_made > f.before && !f.hit {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			f.hit = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
strip_candidate_rollback :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	v := &g.v
	term.session_insert_text(&g.s, strings.repeat("q", 3000, context.temp_allocator))
	if _, ok := render(t, &g, 4800, 192, 1); !ok {return}
	e := v.cache[view_rows(v)-1]
	if !testing.expect(t, e != nil && len(e.strips) == 2) {return}
	target := e.coverage
	if !testing.expect(t, entry_retire_sprites(v,e)) {return}
	view_collect(v, {settled = true})
	f := After_Upload{v, v.stats.sprites_made, v.allocator, false}
	v.allocator = {procedure = fail_after_upload, data = &f}
	ok := entry_ensure_sprites(v, e, target)
	v.allocator = f.backing
	testing.expect(t, !ok && f.hit && v.failure == .Allocation)
	testing.expect(t, v.stats.sprites_made == f.before+1 && len(v.retired) == 0)
	testing.expect(t, e.strips == nil && !e.sprite_ok && e.slice_scale == v.scale)
	if _, success := render(t, &g, 4800, 192, 1); !success {return}
	testing.expect(t, e.sprite_ok && len(e.strips) == 2 && v.stats.sprites_made == f.before+3)
}

@(test)
strip_rtl_anchor :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	str := strings.repeat("שלום", 950, context.temp_allocator)
	full: text.Line
	if !testing.expect(t, text.line_init(&full, str, FONT_FAMILY, FONT_SIZE) == .None) {return}
	defer text.line_destroy(&full)
	g.v.scale = {1, 1}
	e := Row_Entry{line = full}
	e.layout.disp = make([dynamic]u8, 0, len(str))
	defer delete(e.layout.disp)
	append(&e.layout.disp, ..transmute([]u8)str)
	slot: Strip
	defer destroy_image(&g.v, &slot.sprite)
	if !testing.expect(t, build_strip(&g.v, &e, &slot, -4000, 0, 4096)) {return}
	testing.expect(t, slot.sprite.texture != nil && slot.from > 0 && slot.to < len(str))
	tmp: text.Line
	if !testing.expect(t, text.line_init(&tmp, str[slot.from:slot.to], FONT_FAMILY, FONT_SIZE) == .None) {return}
	defer text.line_destroy(&tmp)
	origin, _ := text.caret_at(&tmp, 0)
	reference, _ := text.caret_at(&full, slot.from)
	testing.expect(t, origin.x > 0 && abs(slot.pen_x + origin.x - (reference.x - 4000)) <= 0.5)
}

@(test)
strip_vectors :: proc(t: ^testing.T) {
	for a in ([4]int{0,1,37,268427263}) {
		for n in ([8]int{0,1,4095,4096,4097,8191,8192,8193}) {
			b := strip_end(a,a+n)
			testing.expect(t, a <= b && b <= a+n && b-a <= 4096)
			if #config(STRIP_VECTORS, false) {fmt.printfln("strip edge %d %d %d",a,n,b)}
		}
	}
	for limit in 1..=4 {
		for held in 0..=limit {
			for count in 0..=5 {
				v := View{allocator=context.allocator,retire_cap=limit}
				v.retired = make([dynamic]Retired)
				defer delete(v.retired)
				for _ in 0..<held {append(&v.retired,Retired{sprite={ready=true,width=9}})}
				e := Row_Entry{sprite_ok=true}
				e.strips = make([]Strip,count)
				for &slot,i in e.strips {slot.sprite = {ready=true,width=i+1}}
				ok := entry_retire_sprites(&v,&e)
				pins, live := 0, 0
				for r in v.retired {pins = pins*10+r.sprite.width}
				for slot in e.strips {
					if slot.sprite.ready {live = live*10+slot.sprite.width}
				}
				testing.expect(t, ok == (live == 0))
				if #config(STRIP_VECTORS,false) {
					fmt.printfln("strip pins %d %d %d %d %d",limit,held,count,pins,live)
				}
				release_strips(&v,e.strips)
				view_collect(&v,{settled=true})
			}
		}
	}
	geometry_vectors(t)
}

// V6: a 64 KiB ASCII command exceeds the whole-row bitmap width even though
// little is visible. One rig shapes the line once and renders at both scales;
// first/middle/last samples keep ink and caret advances under scroll, the
// document is unchanged, and shorter text recovers a single sprite.
@(test)
oversized_ascii_command_64k :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	v := &g.v
	cmd := strings.concatenate({
		strings.repeat("A", 32000, context.temp_allocator),
		strings.repeat("B", 16000, context.temp_allocator),
		strings.repeat("C", 65536 - 32000 - 16000, context.temp_allocator),
	}, context.temp_allocator)
	p := term.session_prompt_start(&g.s)
	_, rerr := term.session_replace(&g.s, p, term.session_len(&g.s), cmd)
	testing.expect_value(t, rerr, term.Error.None)
	testing.expect_value(t, len(term.session_input(&g.s)), 65536)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	e0 := v.cache[view_rows(v)-1]
	if !testing.expect(t, e0 != nil) {return}
	samples := [3]uint{p, p + 32000, p + 65534}
	want_x: [3]f64
	for abs, si in samples {
		want_x[si] = caret_x(e0, int(abs - e0.from))
	}
	c, _ := view_content(v)
	// Baseline at scroll 0: the transcript row above the prompt has ink.
	for scale in ([2]f64{1, 2}) {
		v.scroll_x = 0
		base_img, bok := render(t, &g, LW, LH, scale)
		if testing.expect(t, bok) {
			pr := view_rows(v) - 1
			atop := c.y + f64(pr - 1) * v.row_h - v.scroll_y
			testing.expectf(t, count(base_img, box_of(c.x, atop, c.w, v.row_h - ROW_GAP, scale), bright) > 5, "64k baseline above-row ink scale=%v", scale)
		}
		e := v.cache[view_rows(v)-1]
		if !testing.expectf(t, e != nil && len(e.strips) >= 1 && e.sprite.texture == nil, "64k command sliced at scale %v (strips=%d)", scale, len(e.strips)) {return}
		for slot in e.strips {
			testing.expect(t, slot.sprite.texture != nil && slot.to - slot.from <= STRIP_BYTE_LIMIT)
		}
		for abs, si in samples {
			v.scroll_x = want_x[si] - c.x
			img, ok := render(t, &g, LW, LH, scale)
			if !testing.expect(t, ok) {return}
			e2 := v.cache[view_rows(v)-1]
			testing.expectf(t, caret_x(e2, int(abs - e2.from)) == want_x[si], "sample %d advance moved at scale %v", si, scale)
			prompt_row := view_rows(v) - 1
			top := c.y + f64(prompt_row) * v.row_h - v.scroll_y
			b := box_of(c.x, top, c.w, v.row_h - ROW_GAP, scale)
			testing.expectf(t, count(img, b, bright) > 10, "sample %d ink visible at scale %v", si, scale)
			testing.expect_value(t, outside_content(img, scale), 0)
			// Surrounding row (the "second" transcript row above the prompt):
			// ink when its x-range overlaps the viewport, nothing when the
			// short row is scrolled off-screen (no leak, no phantom ink).
			{
				ea := view_row_entry(v, prompt_row - 1)
				testing.expectf(t, ea != nil, "sample %d surrounding row is available at scale %v", si, scale)
				above_top := c.y + f64(prompt_row - 1) * v.row_h - v.scroll_y
				ab := box_of(c.x, above_top, c.w, v.row_h - ROW_GAP, scale)
				if ea != nil {
					ax0 := caret_x(ea, 0)
					ax1 := caret_x(ea, len(ea.src))
					overlap := ax1 > v.scroll_x && ax0 < v.scroll_x + c.w
					n := count(img, ab, bright)
					testing.expectf(t, overlap && n > 5 || !overlap && n == 0, "sample %d surrounding-row overlap=%v ink=%d scale=%v scroll_x=%v row_x=[%v,%v]", si, overlap, n, scale, v.scroll_x, ax0, ax1)
				}
			}
			// Hit alignment: the shaped line maps the sample caret exactly
			// back to the sample display byte, and a point 40% into the glyph
			// cell still hits the same glyph.
			{
				disp := src_to_disp(&e2.layout, int(abs - e2.from))
				hit, herr := text.hit_test(&e2.line, want_x[si])
				testing.expectf(t, herr == .None && hit.byte_offset == disp, "sample %d hit_test scale=%v hit=%d want=%d err=%v", si, scale, hit.byte_offset, disp, herr)
				hit2, herr2 := text.hit_test(&e2.line, want_x[si] + 0.4 * v.char_w)
				testing.expectf(t, herr2 == .None && hit2.byte_offset == disp, "sample %d hit_test in-glyph scale=%v hit=%d want=%d err=%v", si, scale, hit2.byte_offset, disp, herr2)
			}
		}
		testing.expect_value(t, len(term.session_input(&g.s)), 65536)
	}
	// Recovery on shorter text: replace the tail, one whole sprite again.
	v.scroll_x = 0
	_, rerr = term.session_replace(&g.s, p, p + 65536, "short")
	testing.expect_value(t, rerr, term.Error.None)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	e3 := v.cache[view_rows(v)-1]
	testing.expect(t, e3 != nil && e3.sprite.texture != nil && len(e3.strips) == 0, "short text recovers whole sprite")
}

// One extended grapheme cluster of `marks` variation selectors on a base
// letter: 1 + 3*marks document bytes in a single caret-stop interval with
// ~1 cell of advance. Full-line shaping cost is quadratic in caret stops
// (one CTLineGetOffsetForStringIndex walk per stop in vendor Gekko), so a
// plain 174k-glyph row cannot shape inside the verify gate's time budget;
// cluster bulk keeps the byte length, decoded row, slicing and hull paths
// fully real while the stop count stays in the thousands (measured in
// implementation.md).
vs16_cluster :: proc(marks: int) -> string {
	return strings.concatenate({"a", strings.repeat("\uFE0F", marks, context.temp_allocator)}, context.temp_allocator)
}

// V6: a 512 KiB no-LF output row with distinct colored CJK samples at the
// first, middle and last segments (bulk between them is grapheme-cluster
// material, see vs16_cluster). One rig shapes once and renders both scales;
// each sample scrolls into sliced strips with its own ink and unchanged
// advances, and a clear recovers short rows.
@(test)
oversized_output_512k_colored_samples :: proc(t: ^testing.T) {
	seg :: 2500          // CJK glyphs per colored sample segment (3 bytes each)
	cluster_bytes :: 1 + 20800 * 3 // one vs16_cluster(20800)
	cl := vs16_cluster(20800)
	out := strings.concatenate({
		"\x1b[31m", strings.repeat("日", seg, context.temp_allocator), cl, cl,
		"\x1b[32m", strings.repeat("本", seg, context.temp_allocator), cl, cl,
		"\x1b[34m", strings.repeat("語", seg, context.temp_allocator), cl, cl, cl, cl,
		"\x1b[0m\n",
	}, context.temp_allocator)
	// Decoded row: 3*seg*3 CJK bytes + 8 clusters, just under the 512 KiB
	// per-stream limit (raw input incl. escapes must stay below it too).
	testing.expect_value(t, len(out), 8 * cluster_bytes + 3 * seg * 3 + 20)
	testing.expect(t, len(out) < 512 * 1024 && len(out) > 500 * 1024)
	g: Rig
	if !rig_open(t, &g, 0, out) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	needles := [3]string{"日", "本", "語"}
	names := [3]string{"red", "green", "blue"}
	sample_abs: [3]uint
	geo0: Row_Geo
	for needle, si in needles {
		geo, found := locate(&g, needle)
		if !testing.expect(t, found, "512k sample located") {return}
		if si == 0 {geo0 = geo}
		sample_abs[si] = geo.off
	}
	e0 := geo0.e
	testing.expectf(t, len(e0.strips) >= 1 && e0.sprite.texture == nil, "512k row sliced strips=%d", len(e0.strips))
	for slot in e0.strips {
		testing.expect(t, slot.sprite.texture != nil && slot.to - slot.from <= STRIP_BYTE_LIMIT)
	}
	want_x: [3]f64
	for abs, si in sample_abs {
		want_x[si] = caret_x(e0, int(abs - e0.from))
	}
	c, _ := view_content(v)
	// Baseline at scroll 0: rows above and below the giant row both have ink.
	{
		v.scroll_x = 0
		base_img, bok := render(t, &g, LW, LH, 1)
		if testing.expect(t, bok, "512k baseline frame") {
			for srow in ([2]uint{geo0.e.row - 1, geo0.e.row + 1}) {
				stop := c.y + f64(srow) * v.row_h - v.scroll_y
				sb := box_of(c.x, stop, c.w, v.row_h - ROW_GAP, 1)
				testing.expectf(t, count(base_img, sb, bright) > 5, "512k baseline surrounding row %d ink scale=1 box=%v", srow, sb)
			}
		}
	}
	for scale in ([2]f64{1, 2}) {
		if _, ok := render(t, &g, LW, LH, scale); !ok {return}
		for abs, si in sample_abs {
			v.scroll_x = want_x[si] - c.x
			img, ok := render(t, &g, LW, LH, scale)
			if !testing.expect(t, ok) {return}
			geo, found := locate(&g, needles[si])
			if !testing.expect(t, found) {return}
			testing.expectf(t, caret_x(geo.e, int(abs - geo.e.from)) == want_x[si], "output sample %d advance moved scale=%v", si, scale)
			top := c.y + f64(geo.e.row) * v.row_h - v.scroll_y
			b := box_of(c.x, top, c.w, v.row_h - ROW_GAP, scale)
			reds := count(img, b, proc(p: [4]int) -> bool {return p[0] > p[1] + 40 && p[0] > p[2] + 40})
			// Palette green #a3be8c is only 27 above red (see sgr.odin).
			greens := count(img, b, proc(p: [4]int) -> bool {return p[1] > p[0] + 12 && p[1] > p[2] + 25})
			blues := count(img, b, proc(p: [4]int) -> bool {return p[2] > p[0] + 40 && p[2] > p[1] + 20})
			fmt.printf("oversized512 scale=%v sample=%s r=%d g=%d b=%d scroll_x=%v\n", scale, names[si], reds, greens, blues, v.scroll_x)
			switch names[si] {
			case "red":   testing.expectf(t, reds > 20, "red sample ink scale=%v", scale)
			case "green": testing.expectf(t, greens > 20, "green sample ink scale=%v", scale)
			case "blue":  testing.expectf(t, blues > 20, "blue sample ink scale=%v", scale)
			}
			testing.expect_value(t, outside_content(img, scale), 0)
			// Surrounding rows (banner above, prompt below): ink when their
			// x-range overlaps the viewport, nothing when scrolled off.
			for srow in ([2]uint{geo.e.row - 1, geo.e.row + 1}) {
				er := view_row_entry(v, srow)
				testing.expectf(t, er != nil, "512k sample %d surrounding row %d is available at scale %v", si, srow, scale)
				stop := c.y + f64(srow) * v.row_h - v.scroll_y
				sb := box_of(c.x, stop, c.w, v.row_h - ROW_GAP, scale)
				if er != nil {
					rx0 := caret_x(er, 0)
					rx1 := caret_x(er, len(er.src))
					overlap := rx1 > v.scroll_x && rx0 < v.scroll_x + c.w
					n := count(img, sb, bright)
					testing.expectf(t, overlap && n > 5 || !overlap && n == 0, "512k sample %d surrounding row %d overlap=%v ink=%d scale=%v scroll_x=%v row_x=[%v,%v]", si, srow, overlap, n, scale, v.scroll_x, rx0, rx1)
				}
			}
			// Hit alignment on the sliced line at the sample caret.
			{
				disp := src_to_disp(&geo.e.layout, int(abs - geo.e.from))
				hit, herr := text.hit_test(&geo.e.line, want_x[si])
				testing.expectf(t, herr == .None && hit.byte_offset == disp, "512k sample %d hit_test scale=%v hit=%d want=%d err=%v", si, scale, hit.byte_offset, disp, herr)
				hit2, herr2 := text.hit_test(&geo.e.line, want_x[si] + 0.4 * v.char_w)
				testing.expectf(t, herr2 == .None && hit2.byte_offset == disp, "512k sample %d hit_test in-glyph scale=%v hit=%d want=%d err=%v", si, scale, hit2.byte_offset, disp, herr2)
			}
		}
	}
	v.scroll_x = 0
	// Recovery: trimmed clear leaves one short prompt row.
	{
		pp := term.session_prompt_start(&g.s)
		_, _ = term.session_replace(&g.s, pp, term.session_len(&g.s), "clear")
	}
	// Exact `clear` is a core builtin: submit returns Cleared (no request
	// to complete) and the document is trimmed synchronously.
	req, st, _ := term.session_submit(&g.s, 7)
	testing.expect_value(t, st, term.Submit_Status.Cleared)
	term.request_destroy(&req)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	testing.expect(t, view_rows(v) <= 3, "clear recovered to a short document")
}

// V6: styled CJK + combining + joining crop compared against the interior of
// the single-sprite reference at the same viewport (exact seam equality).
@(test)
strip_styled_unicode_seam_matches_single_sprite :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		g: Rig
		line := strings.repeat("日e\u0301مرحبا", 60, context.temp_allocator)
		out := strings.concatenate({"\x1b[1;3;31m", line, "\x1b[0m\n"}, context.temp_allocator)
		if !rig_open(t, &g, 0, out) {return}
		defer rig_close(t, &g)
		width :: 4301
		full, ok := render(t, &g, width, 200, scale)
		if !ok {return}
		p, present := locate(&g, line)
		if !testing.expect(t, present && p.e.sprite.texture != nil) {return}
		e := p.e
		if !testing.expect(t, entry_retire_sprites(&g.v, e)) {return}
		e.slice_scale = g.v.scale
		split, drawn := render(t, &g, width, 200, scale)
		if !drawn || !testing.expectf(t, len(e.strips) >= 2, "styled row sliced scale=%v strips=%d", scale, len(e.strips)) {return}
		seam := int(e.strips[1].clip.x * g.v.scale.x + 0.5)
		ink, mismatch := 0, 0
		for y in int(HEADER_H * scale) ..< full.h {
			for x in seam - 16 ..< seam + 16 {
				if not_bg(pixel(full, x, y)) {ink += 1}
				if pixel(full, x, y) != pixel(split, x, y) {mismatch += 1}
			}
		}
		testing.expectf(t, ink > 24 && mismatch == 0, "styled seam scale=%v ink=%d mismatch=%d", scale, ink, mismatch)
	}
}
