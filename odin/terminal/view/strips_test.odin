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

// Exercise preflight with a real attachment but no command to submit.
// Allocate the target outside the injected frame allocator.
encode_unsubmitted :: proc(t: ^testing.T, g: ^Rig) -> bool {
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
	return view_encode(&g.v, nil, pass, LW, LH)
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
