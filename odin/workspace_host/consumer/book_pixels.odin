#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:time"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import pdf "emaki:pdf_source"
import rd "emaki:pdf_reader"
import gt "../../../vendor/gekko/gputest"
import win "../../../vendor/gekko/window"

book_offscreen :: proc(specs: []host.Pane_Spec, doc: pdf.Source) -> bool {
	for scale in 1..=2 {
		ws: host.Workspace
		if host.init(&ws,{requested_title="Reader",book=pdf.page_source(doc)},specs) != .None {return false}
		ok := offscreen_case(&ws,980,scale)
		if host.destroy(&ws) != .None || !ok {return false}
	}
	return true
}

book_pixels :: proc(ws: ^host.Workspace, f: ^gt.Fixture, m: win.Metrics) -> bool {
	h := &ws.app.host
	now,seq := u64(1),u32(0)
	scale := int(m.scale)
	if host.focus_title(ws,"Reader",now) != .None {return false}
	for page in ([2]u32{0,3}) {
		if !rd.reader_go_to_page(&ws.book.pages.reader,page) {return false}
		sw.host_damage(h)
		pixels: []u8
		for _ in 0..<100 {
			now += 100
			seq += 1
			px,ok := capture(ws,f,m,seq,now)
			if !ok {return false}
			// The next frame must include the work just requested, even
			// when the worker finishes between capture and this poll.
			if px != nil && !host.book_busy(&ws.book) {pixels = px;break}
			delete(px)
			for _ in 0..<2000 {
				if !host.book_busy(&ws.book) {break}
				host.book_service(ws)
				time.sleep(time.Millisecond)
			}
			sw.host_damage(h)
		}
		defer delete(pixels)
		if len(pixels) != m.pixel_w*m.pixel_h*4 || ws.failed || h.failed {return false}
		if dir := os.get_env_alloc("WORKSPACE_PDF_EVIDENCE",context.temp_allocator); dir != "" {
			name := fmt.tprintf("%s/pdf-%dx-%d.bgra",dir,scale,page)
			if os.write_entire_file(name,pixels) != nil {return false}
		}
		for b in ws.boxes[5:7] {
			r := b.body_clip
			x0,y0 := int(r.x+3)*scale,int(r.y+3)*scale
			x1,y1 := int(r.x+r.w-3)*scale,int(r.y+r.h-3)*scale
			if x0 < 0 || y0 < 0 || x1 > m.pixel_w || y1 > m.pixel_h {return false}
			ink,white,red,blue := 0,0,0,0
			for y in y0..<y1 {
				for x in x0..<x1 {
					i := (y*m.pixel_w+x)*4
					if pixels[i+3] != 255 {return false}
					if pixels[i+1] < 48 {ink += 1}
					if pixels[i+2] > 165 && pixels[i] < 100 {red += 1}
					if pixels[i] > 165 && pixels[i+2] < 100 {blue += 1}
					if pixels[i+1] > 240 {white += 1}
				}
			}
			fmt.eprintfln("PDF %v page=%d scale=%d bounds=%v ink=%d white=%d red=%d blue=%d",b.kind,page,scale,r,ink,white,red,blue)
			sq := scale*scale
			if white < 500*sq {return false}
			// Page one has black text only. Page four has three checkerboards.
			// The catalog must keep the same color thumbnail on both visits.
			if b.kind == .Reader && page == 0 {
				if ink < 200*sq || red+blue > 20*sq {return false}
			} else {
				minimum := 5000 if b.kind == .Reader else 250
				if red < minimum*sq || blue < minimum*sq {return false}
			}
		}
	}
	return h.lc.created == h.lc.released
}
