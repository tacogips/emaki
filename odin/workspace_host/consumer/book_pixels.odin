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

book_offscreen :: proc(specs: []host.Pane_Spec, title: string, doc: ^pdf.Source) -> bool {
	for scale in 1..=2 {
		ws: host.Workspace
		if host.init(&ws,consumer_config(title,"",doc,{}),specs) != .None {return false}
		ok := offscreen_case(&ws,980,scale)
		if host.destroy(&ws) != .None || !ok {return false}
	}
	return true
}

book_pixels :: proc(ws: ^host.Workspace, f: ^gt.Fixture, m: win.Metrics, now0 := u64(1), seq0 := u32(0)) -> bool {
	h := &ws.app.host
	now,seq := now0,seq0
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
			if !book_body_pixels(b,pixels,m,page) {return false}
		}
	}
	for title in ([3]string{"Document","Rich","Document-end"}) {
		if title == "Document-end" {
			if !sw.host_wheel(h,{pos={48,160},dy=-2000,precise=true},now) {return false}
		} else if host.focus_title(ws,title,now) != .None {return false}
		for j in 0..<100 {
			now += 150
			seq += 1
			sw.host_damage(h)
			px,ok := capture(ws,f,m,seq,now)
			defer delete(px)
			if !ok || ws.failed || h.failed {fmt.eprintln("failed embed",title,j);return false}
			if px == nil {if j == 99 {return false};continue}
			if len(px) != m.pixel_w*m.pixel_h*4 {return false}
			if dir := os.get_env_alloc("WORKSPACE_PDF_EVIDENCE",context.temp_allocator); dir != "" {
				name := fmt.tprintf("%s/%s-%dx.bgra",dir,title,scale)
				if os.write_entire_file(name,px) != nil {return false}
			}
			if !embed_pixels(px,m,title) {return false}
			if title == "Document" && !turn_pages(ws,f,m,&seq,&now) {return false}
			break
		}
	}
	return h.lc.created == h.lc.released
}

// The requested page or thumbnails inside one published Reader or Catalog body.
book_body_pixels :: proc(b: ^host.Pane_Box, pixels: []u8, m: win.Metrics, page: u32) -> bool {
	scale := int(m.scale)
	r := b.body_clip
	x0,y0 := int(r.x+3)*scale,int(r.y+3)*scale
	x1,y1 := int(r.x+r.w-3)*scale,int(r.y+r.h-3)*scale
	if x0 < 0 || y0 < 0 || x1 > m.pixel_w || y1 > m.pixel_h || len(pixels) != m.pixel_w*m.pixel_h*4 {return false}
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
	if b.kind == .Reader && page == 0 {return ink >= 200*sq && red+blue <= 20*sq}
	minimum := 5000 if b.kind == .Reader else 250
	return red >= minimum*sq && blue >= minimum*sq
}

// Probe the actual text inside each paper rectangle. White paper alone,
// the editor label and the unavailable-page background cannot substitute.
embed_pixels :: proc(px: []u8, m: win.Metrics, title: string) -> bool {
	s := int(m.scale)
	if m.width != 980 || m.height != 640 {return false}
	for rect,i in ([7][4]int{{20,190,470,340},{20,485,470,634},{510,90,970,495},{520,580,950,625},{20,230,470,525},{12,145,465,178},{12,575,465,627}}) {
		if (title == "Document-end") != (i >= 4) {continue}
		ink,white,missing := 0,0,0
		for y in rect[1]*s..<rect[3]*s {
			for x in rect[0]*s..<rect[2]*s {
				k := (y*m.pixel_w+x)*4
				b,g,r := px[k],px[k+1],px[k+2]
				if max(r,g,b) < 135 {ink += 1}
				if min(r,g,b) > 251 {white += 1}
				if r > 225 && r < 242 && g > 205 && g < 220 && b > 195 && b < 211 {missing += 1}
			}
		}
		fmt.eprintfln("Embed %s scale=%d region=%d ink=%d white=%d missing=%d",title,s,i,ink,white,missing)
		if i < 3 && (ink < 50*s*s || white < 30000*s*s) {return false}
		if (i == 3 || i == 4) && missing < 15000*s*s {return false}
		// The invalid crop and the fenced directive stay readable text.
		if i >= 5 && (ink < 120*s*s || missing+white > 100*s*s) {return false}
	}
	return true
}

// Input coordinates come from the stock 980x640 scene, independent of the
// hit-test helper. The two pages have different text and orientation.
turn_pages :: proc(ws: ^host.Workspace, f: ^gt.Fixture, m: win.Metrics, seq: ^u32, now: ^u64) -> bool {
	h := &ws.app.host
	b := ws.boxes[1]
	if len(b.doc_pages) != 1 || b.doc_pages[0].index != 0 {return false}
	for event,i in ([5][3]int{{28,28,0},{186,28,0},{186,186,1},{186,186,1},{28,28,0}}) {
		_ = host.route_pointer(ws,{phase=.Down,button=.Left,pos={f64(event[0]),492},token=h.next_token,click_count=1},now^)
		h.next_token += 1
		if !h.child_cap.active {fmt.eprintln("embed capture failed",i);return false}
		_ = host.route_pointer(ws,{phase=.Up,button=.Left,pos={f64(event[1]),492}},now^)
		if h.child_cap.active || b.doc_pages[0].index != u32(event[2]) {fmt.eprintln("embed release failed",i);return false}
		now^ += 100
		seq^ += 1
		sw.host_damage(h)
		px,ok := capture(ws,f,m,seq^,now^)
		defer delete(px)
		if !ok || len(px) != m.pixel_w*m.pixel_h*4 {return false}
		if !range_pixels(px,m,event[2]) {return false}
		if i == 2 {
			if dir := os.get_env_alloc("WORKSPACE_PDF_EVIDENCE",context.temp_allocator); dir != "" {
				name := fmt.tprintf("%s/Document-next-%dx.bgra",dir,int(m.scale))
				if os.write_entire_file(name,px) != nil {return false}
			}
			// Scroll the toolbar away and back. No edit or navigation
			// event should be needed to restore the selected page.
			for dy in ([2]f64{-780,780}) {
				if !sw.host_wheel(h,{pos={48,160},dy=dy,precise=true},now^) {return false}
				now^ += 100
				seq^ += 1
				scrolled,drawn := capture(ws,f,m,seq^,now^)
				defer delete(scrolled)
				if !drawn || len(scrolled) != len(px) || b.doc_pages[0].index != 1 {return false}
				if dy > 0 && !range_pixels(scrolled,m,1) {return false}
			}
		}
	}
	return true
}

// Below the toolbar the rotated English column and the three horizontal
// glyphs should be mutually exclusive. An old cached texture, blank paper
// or the original punctuation-only CID mapping cannot satisfy both probes.
range_pixels :: proc(px: []u8, m: win.Metrics, index: int) -> bool {
	s := int(m.scale)
	for span,i in ([4][2]int{{132,142},{143,154},{155,167},{410,470}}) {
		ink := 0
		for y in 510*s..<600*s {
			for x in span.x*s..<span.y*s {
				k := (y*m.pixel_w+x)*4
				if max(px[k],px[k+1],px[k+2]) < 150 {ink += 1}
			}
		}
		expected := (i == 3) == (index == 0)
		threshold := 150 if i == 3 else 16
		if (expected && ink < threshold*s*s) || (!expected && ink != 0) {
			fmt.eprintln("unexpected PDF glyph region",index,i,ink,s)
			return false
		}
	}
	return true
}
