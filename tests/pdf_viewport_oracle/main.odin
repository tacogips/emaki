package main

import "core:fmt"
import "core:os"
import v "../../odin/pdf_viewport"
import reader "../../odin/pdf_reader"
import hm "../../odin/heightmap"
import val "../port_values"

check :: val.check

read32 :: proc(s: ^val.Stream) -> u32 {
	return u32(val.take(s))
}

read_float :: proc(s: ^val.Stream) -> f32 {
	return transmute(f32)read32(s)
}

check_window :: proc(s: ^val.Stream, w: v.PageWindow, ok: bool) {
	check(s, ok)
	if ok {
		check(s, w.first)
		check(s, w.last)
	} else {
		assert(w == v.PageWindow{})
	}
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	s := val.Stream{data = data}
	m: hm.Heightmap
	hm.init(&m, 731.25)
	defer hm.destroy(&m)
	hm.set_line_count(&m, 137)
	hm.set_blocks(&m, {{1,2.5,8,true,1200.25},{33,0,16,true,403.5},{136,16,0,false,0}})
	keys := [?]string{"pageup","pagedown","up","down","space","Space","","日本"}
	for i in 0..<8192 {
		s.index = i
		w := read_float(&s)
		h := read_float(&s)
		scale := read_float(&s)
		dpi := read_float(&s)
		scroll := read_float(&s)
		delta := read_float(&s)
		zoom := read32(&s)
		page := read32(&s)
		count := read32(&s)
		start := read32(&s)
		end := read32(&s)
		check(&s, v.clamp_zoom(zoom))
		check(&s, v.fit_width_zoom(w))
		check(&s, v.page_lod_width(w,scale))
		check(&s, v.retina_page_width_px(w,h,scale))
		check(&s, v.effective_render_dpi(dpi,zoom,scale))
		first, limit := reader.visible_pages(&m,scroll,h)
		check(&s,first)
		check(&s,limit)
		polygon := reader.drag_rect_polygon({u16(page),u16(start)},{u16(zoom),u16(end)})
		for point in polygon {
			check(&s,point.x)
			check(&s,point.y)
		}
		visible := [?]u32{page,start,end,page}
		keep, found := v.keep_window(visible[:i%5],count)
		check_window(&s,keep,found)
		retain, present := v.last_rendered_retain_window(keep,found)
		check_window(&s,retain,present)
		lo, hi := v.scroll_limits(&m,start,end,h)
		check(&s,lo)
		check(&s,hi)
		check(&s,v.scrolled(scroll,delta,lo,hi))
		check(&s,v.clamp_scroll_x(delta,w,h))
		key := keys[i%8]
		d, has_delta := v.key_scroll_delta(key,(i/8)%2 == 0,h)
		check(&s,has_delta)
		if has_delta {check(&s,d)}
		target, jump := v.key_page(key,page,count)
		check(&s,jump)
		if jump {check(&s,target)}
		bar, ok := v.scrollbar_geometry(scroll,lo,hi,h)
		check(&s,ok)
		if ok {
			check(&s,bar.thumb_top)
			check(&s,bar.thumb_height)
		}
	}
	assert(len(s.data) == 0)
	fmt.println("Matched 8192 Rust viewport, reader range, selection polygon, prefetch, DPI, keyboard and scrollbar cases")
}
