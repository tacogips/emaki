#+build darwin
package emaki_workspace_host

import controls "../controls"
import "core:fmt"
import "core:math"
import dec "./decision"
import dh "../document_host"
import eh "../element_host"
import pb "../pdf_bridge"
import rich "../rich"
import sw "../strip_window"

Page_Press :: struct {
	id: u64,
	direction: int,
}

// The read-only host owns these keys, which borrow its rich store. A transient
// hide drops textures, never the selection. A new pane starts from the first page.
document_pages :: proc(b: ^Pane_Box, h: ^dh.Host) -> (pages: [dynamic]pb.Media_Page, ok: bool) {
	elements,found := dh.rich_elements(h)
	if !found {return {},true}
	count := 0
	for el in elements {
		if custom,yes := el.media.(rich.Custom); yes && custom.kind == eh.PDF_BOOK_KIND {count += 1}
	}
	if count == 0 {return {},true}
	list,err := make([dynamic]pb.Media_Page,0,count,b.allocator)
	if err != nil {return {},false}
	for el in elements {
		custom,yes := el.media.(rich.Custom)
		if !yes || custom.kind != eh.PDF_BOOK_KIND {continue}
		key := eh.Key{id=el.id,kind=custom.kind,payload=custom.payload}
		span,status := eh.pdf_range(b.ws.cfg.embeds,key,b.allocator)
		if status == .Out_Of_Memory {delete(list);return {},false}
		if status != .None || span.end-span.start < 2 {continue}
		append(&list,pb.Media_Page{key=key,first=span.start,count=span.end-span.start})
	}
	return list,true
}

range_bar :: proc(b: ^Pane_Box, id: u64) -> (dec.Rect,bool) {
	if _,ok := dh.frame(&b.doc_host,b.doc_surface.stamp); !ok {return {},false}
	slots,ok := dh.media_slots(&b.doc_host)
	scroll,valid := dh.scroll_top(&b.doc_host)
	if !ok || !valid {return {},false}
	for slot in slots {
		if slot.id != id {continue}
		width := min(slot.w-8,188)
		if width < 104 || slot.h < 32 {return {},false}
		r := dec.Rect{b.body.x+DOC_PAD+4,b.body.y+math.ceil(slot.y-f64(scroll))+4,width,controls.COMPACT_ROW_H}
		return r,!dec.rect_empty(dec.rect_intersect(r,b.body_clip))
	}
	return {},false
}

draw_ranges :: proc(b: ^Pane_Box, c: ^sw.Canvas) -> bool {
	saved := c.clip
	defer c.clip = saved
	for choice in b.doc_pages {
		r,ok := range_bar(b,choice.key.id)
		if !ok {continue}
		c.clip = to_sw_rect(dec.rect_intersect(r,b.body_clip))
		if !sw.canvas_fill(c,to_sw_rect(r),CHROME_BG) {return false}
		buf: [48]u8
		label := fmt.bprintf(buf[:],"Page %d / %d",choice.first+choice.index+1,choice.first+choice.count)
		c.clip = to_sw_rect(dec.rect_intersect({r.x+controls.PAGE_ARROW_W,r.y,r.w-2*controls.PAGE_ARROW_W,r.h},b.body_clip))
		if c.clip.width > 0 {
			if _,drawn := sw.canvas_label(c, label, {r.x+controls.PAGE_ARROW_W,r.y,r.w-2*controls.PAGE_ARROW_W,r.h}, {}, 11, CHROME_TEXT); !drawn {return false}
		}
		for direction in ([2]int{-1,1}) {
			rect := dec.Rect{r.x if direction < 0 else r.x+r.w-controls.PAGE_ARROW_W,r.y,controls.PAGE_ARROW_W,r.h}
			visible := dec.rect_intersect(rect,b.body_clip)
			if dec.rect_empty(visible) {continue}
			c.clip = to_sw_rect(visible)
			color := [4]f32{0.20,0.37,0.57,1}
			if dec.turn_embed(choice.index,choice.count,direction,direction) == choice.index {color = {0.29,0.31,0.34,1}}
			if b.doc_press == (Page_Press{choice.key.id,direction}) {color = {0.10,0.21,0.35,1}}
			if !sw.canvas_fill(c,to_sw_rect(rect),color) {return false}
			if _,drawn := sw.canvas_label(c, "‹" if direction < 0 else "›", to_sw_rect(rect), {}, 18, CHROME_TEXT); !drawn {return false}
		}
	}
	return true
}

range_hit :: proc(b: ^Pane_Box, local: [2]f64) -> Page_Press {
	at := local + [2]f64{b.body.x,b.body.y}
	if !body_hit(b,at) {return {}}
	for choice in b.doc_pages {
		r,ok := range_bar(b,choice.key.id)
		if !ok || at.y < r.y || at.y >= r.y+r.h || at.x < r.x || at.x >= r.x+r.w {continue}
		if at.x < r.x+controls.PAGE_ARROW_W {return {choice.key.id,-1}}
		if at.x >= r.x+r.w-controls.PAGE_ARROW_W {return {choice.key.id,1}}
	}
	return {}
}

range_pointer :: proc(b: ^Pane_Box, phase: sw.Pointer_Phase, local: [2]f64) -> sw.Reply {
	switch phase {
	case .Down:
		hit := range_hit(b,local)
		if hit.direction == 0 {return {}}
		b.doc_press = hit
		return {handled=true,damage=true,capture=.Acquire}
	case .Move: return {handled=true}
	case .Up:
		down,up := b.doc_press,range_hit(b,local)
		b.doc_press = {}
		if down.id == up.id {
			for &choice in b.doc_pages {
				if choice.key.id == down.id {
					choice.index = dec.turn_embed(choice.index,choice.count,down.direction,up.direction)
				}
			}
		}
		return {handled=true,damage=true,capture=.Release}
	}
	return {}
}
