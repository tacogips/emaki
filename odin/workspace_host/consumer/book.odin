#+build darwin
package main

import "core:fmt"
import "core:strings"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import dh "emaki:document_host"
import cv "emaki:catalog_view"
import pc "emaki:pdf_cache"
import win "../../../vendor/gekko/window"

book_tick :: proc(ws: ^host.Workspace, app: ^sw.App, now: u64) -> bool {
	s := (^Smoke)(ws.cfg.user)
	h,w := &app.host,app.win
	if s.start == 0 {s.start = now+1}
	p := &ws.book.pages
	if now > s.start+15000 || ws.failed || h.failed {
		fmt.eprintfln("PDF stopped at %d, %v uploads=%d",s.stage,ws.first_err,pc.cache_uploads(&p.cache))
		win.request_close(w)
		return false
	}
	if !h.active {host.workspace_focus(w,app,true);return true}
	if h.lc.ack < h.lc.demand || sw.lc_occupied(&h.lc) != 0 || !h.hits_ok || h.anim || h.sched.has || h.cnt.completions < 1 || host.book_busy(&ws.book) {return true}
	a,b := ws.boxes[5],ws.boxes[6]
	info,e := cv.snapshot(p.catalog)
	visible := e == .None && a.placement.visible && b.placement.visible &&
	         a.body.x == b.body.x && a.body.y < b.body.y && info.source_id == p.reader.source_id &&
	         p.reader.count == 5 && pc.cache_uploads(&p.cache) >= 2
	valid := visible
	if s.stage == 5 || s.stage == 17 || s.stage == 18 || s.stage == 20 || s.stage == 21 {valid = e == .None && !p.reader.visible && !info.visible}
	fmt.eprintfln("PDF stage=%d page=%d focus=%v/%v uploads=%d valid=%v",s.stage,p.reader.cur,a.focused,b.focused,pc.cache_uploads(&p.cache),valid)
	click :: proc(w: ^win.Window,x,y:f64) -> bool {
		return win.send_synthetic_mouse(w,.Down,x,y) && win.send_synthetic_mouse(w,.Up,x,y)
	}
	x,y := a.body.x,a.body.y
	if valid {
		switch s.stage {
		case 0: valid = win.send_synthetic_key(w,.Down,26,"7",1<<20)
		case 1: valid = b.focused && sw.host_key(h,{code=124},now)
		case 2: valid = info.focus == 1 && sw.host_key(h,{code=36},now)
		case 3: valid = a.focused && p.reader.cur == 1 && sw.host_key(h,{code=125},now)
		case 4: valid = p.reader.cur == 2 && host.focus_title(ws,"Code",now) == .None
		case 5: valid = win.send_synthetic_key(w,.Down,22,"6",1<<20)
		case 6:
			valid = a.focused && p.reader.cur == 2 && p.reader.visible && info.visible &&
			        host.focus_title(ws,"Catalog",now) == .None
		case 7:
			valid = false
			for cell in info.cells {
				if !cell.ok || cell.page != 0 {continue}
				cx := info.pane.x+(cell.rect.left+cell.rect.right)*0.5
				cy := info.pane.y+(cell.rect.top+cell.rect.bottom)*0.5
				valid = win.send_synthetic_mouse(w,.Down,cx,cy) && h.child_cap.active &&
				        win.send_synthetic_mouse(w,.Up,cx,cy) && !h.child_cap.active
				break
			}
		case 8:
			valid = a.focused && p.reader.cur == 0 &&
			        sw.host_wheel(h,{pos={a.body.x+40,a.body.y+40},dy=-64,precise=true},now)
		case 9:
			valid = a.focused && p.reader.scroll_y > 0 &&
			        sw.host_wheel(h,{pos={x+40,y+40},dy=64,precise=true},now)
		case 10:
			// A press released on another button must not commit either tool.
			valid = p.reader.scroll_y == 0 && win.send_synthetic_mouse(w,.Down,x+164,y-12) &&
			        h.child_cap.active && win.send_synthetic_mouse(w,.Up,x+228,y-12) &&
			        !h.child_cap.active && p.reader.tool == .Browse && click(w,x+164,y-12)
		case 11:
			valid = p.reader.tool == .Text_Drag &&
			        win.send_synthetic_mouse(w,.Down,x+4,y+82) && h.child_cap.active &&
			        win.send_synthetic_mouse(w,.Drag,x+195,y+106) &&
			        win.send_synthetic_mouse(w,.Up,x+195,y+106) && !h.child_cap.active
		case 12:
			sel := &ws.book.selection.selection
			s.board.expected = sel.text
			valid = strings.contains(sel.text,"Alpha") && len(sel.rects)>0 && len(p.reader.highlights) == 1 &&
			        send_equivalent(ws,8,"c") && s.board.matched && s.board.writes == 1
			s.board.expected = ""
		case 13: valid = click(w,x+228,y-12)
		case 14:
			valid = p.reader.tool == .Lasso && ws.book.selection.kind == .None &&
			        win.send_synthetic_mouse(w,.Down,x+4,y+82) && h.child_cap.active &&
			        win.send_synthetic_mouse(w,.Drag,x+200,y+82) &&
			        win.send_synthetic_mouse(w,.Drag,x+200,y+108) &&
			        win.send_synthetic_mouse(w,.Drag,x+4,y+108) &&
			        win.send_synthetic_mouse(w,.Up,x+4,y+82) && !h.child_cap.active
		case 15:
			valid = strings.contains(ws.book.selection.selection.text,"Alpha") && click(w,x+106,y-12)
		case 16:
			valid = p.reader.tool == .Browse && ws.book.selection.kind == .None &&
			             len(p.reader.highlights) == 0 && s.board.writes == 1 &&
			             host.focus_title(ws,"Document",now) == .None
		case 17,18,20,21:
			doc := ws.boxes[1]
			slots,ok := dh.media_slots(&doc.doc_host)
			valid = doc.focused && ok && len(slots) == 3 && len(doc.doc_pages) == 1
			if !valid {break}
			selection := doc.doc_pages[0].index
			fmt.eprintfln("Range stage=%d selection=%d",s.stage,selection)
			if s.stage == 17 || s.stage == 20 {
				button := 186 if s.stage == 17 else 28
				valid = selection == (0 if s.stage == 17 else 1) &&
				        click(w,doc.body.x+f64(button),doc.body.y+slots[1].y+16) && !h.child_cap.active
			} else if s.stage == 18 {
				valid = selection == 1 && host.focus_title(ws,"Reader",now) == .None
			} else {
				s.complete = selection == 0 && p.reader.cur == 0
			}
		case 19:
			doc := ws.boxes[1]
			valid = a.focused && doc.tier == .Offscreen && doc.embeds[0] == nil && doc.embeds[1] == nil &&
			        host.focus_title(ws,"Document",now) == .None
		}
	}
	if !valid {fmt.eprintfln("PDF failed action=%d tool=%v selection=%v",s.stage,p.reader.tool,ws.book.selection.kind)}
	if !valid || s.stage == 21 {win.request_close(w);return false}
	s.stage += 1
	return true
}
