#+build darwin
package main

import "core:fmt"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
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
	if s.stage == 5 {valid = e == .None && !p.reader.visible && !info.visible}
	fmt.eprintfln("PDF stage=%d page=%d focus=%v/%v uploads=%d valid=%v",s.stage,p.reader.cur,a.focused,b.focused,pc.cache_uploads(&p.cache),valid)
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
				x := info.pane.x+(cell.rect.left+cell.rect.right)*0.5
				y := info.pane.y+(cell.rect.top+cell.rect.bottom)*0.5
				valid = win.send_synthetic_mouse(w,.Down,x,y) && h.child_cap.active &&
				        win.send_synthetic_mouse(w,.Up,x,y) && !h.child_cap.active
				break
			}
		case 8:
			valid = a.focused && p.reader.cur == 0 &&
			        sw.host_wheel(h,{pos={a.body.x+40,a.body.y+40},dy=-64,precise=true},now)
		case 9: s.complete = a.focused && p.reader.scroll_y > 0
		}
	}
	if !valid || s.stage == 9 {win.request_close(w);return false}
	s.stage += 1
	return true
}
