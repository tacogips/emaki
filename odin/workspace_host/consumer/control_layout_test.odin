#+test
#+build darwin
package main

import "core:fmt"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import controls "emaki:controls"
import ink "emaki:controls/inkcheck"
import demo "./demo"
import pdf "emaki:pdf_source"
import strip "emaki:strip"
import host "emaki:workspace_host"
import actions "emaki:rich_tools"
import sw "emaki:strip_window"
import vim "emaki:vim_status"
import widgets "emaki:widgets"

control_image :: proc(s: ^Stage, px: []u8) -> ink.Image {
	return {px,s.m.pixel_w,s.m.pixel_h,s.m.pixel_w*4,false}
}

workspace_control_pixels :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	doc, doc_err, resource := demo.open()
	if !testing.expect(t, doc_err == .None && resource == .None) do return
	defer pdf.close(&doc)
	base, err := pane_inputs({vim=true},nil)
	if !testing.expect(t,err==.None) do return
	specs: [host.MAX_PANES]host.Pane_Spec
	copy(specs[:],base[:])
	specs[1].doc_text = "# Page range\n\n![[demo.pdf#pages=2-3]]"
	specs[5] = {kind=.Stream,title="Stream"}
	specs[6] = {kind=.Reader,title="Reader"}
	specs[7] = {kind=.Catalog,title="Catalog"}
	specs[8] = {kind=.Scans,title="Scans"}
	for &spec in specs do spec.width = strip.fixed_width(460)
	s, ok := stage_open(t, specs[:], scale, interactive_config("Code","",&doc,pdf.page_source(doc)))
	if !ok do return
	defer stage_close(t, s)
	for spec,index in specs {
		b := stage_focus(t, s, index)
		px := stage_frame(t, s)
		if !testing.expect(t, len(px) > 0) do return
		defer delete(px)
		img := control_image(s, px)
		rows: [96]ink.Row
		count := 0
		add :: proc(rows: []ink.Row, n: ^int, img: ink.Image, window, label: string, scale: int,
		            rect: controls.Rect, back, fg: [4]f32, align: controls.Align, pad := 0, capitals := false) {
			box := ink.bounds(rect,scale)
			rows[n^] = {window=window,control=label,scale=scale,box=box,
				found=ink.measure(img,box,ink.rgb(back),ink.rgb(fg)),align=align,pad=pad*scale,capitals=capitals}
			n^ += 1
		}

		chrome := b.chrome
		add(rows[:],&count,img,spec.title,"column header",scale,
			{chrome.x,0,chrome.w,controls.COMPACT_ROW_H},sw.HEADER_FOCUS_COLOR,sw.TITLE_COLOR,.Start,8)
		boxes := host.chrome_boxes(b)
		title := boxes.title
		add(rows[:],&count,img,spec.title,"pane title",scale,
			{title.x,title.y,title.w,title.h},host.CHROME_FOCUS,host.CHROME_BG,.Start)
		button := host.lasso_button(b)
		if button.w > 0 {
			add(rows[:],&count,img,spec.title,"Lasso",scale,
				{button.x,button.y,button.w,button.h},host.TOOL_BG,host.CHROME_TEXT,.Center,8,true)
		}
		if boxes.has_tools {
			book := host.book_of(b)
			for label,i in host.BOOK_TOOL_LABELS {
				r := boxes.tools[i]
				active := int(book.pages.reader.tool)==i
				add(rows[:],&count,img,spec.title,label,scale,
					{r.x,r.y,r.w,r.h},host.TOOL_SELECTED if active else host.TOOL_BG,host.CHROME_TEXT,.Center,8)
			}
		}
		if b.kind == .Code {
			r := b.status_rect
			theme := vim.default_theme()
			add(rows[:],&count,img,spec.title,"Vim status",scale,
				{r.x,r.y+1,r.w,r.h-1},theme.background,theme.badge_text,.Start,8)
			// The strip paints focus borders after the pane. Measure the status
			// ink inside that border, keeping its original box for the rests.
			status := &rows[count-1]
			scan := ink.bounds({r.x+2,r.y+1,r.w-4,r.h-3},scale)
			status.found = ink.measure(img,scan,ink.rgb(theme.background),ink.rgb(theme.badge_text))
			testing.expect(t,len(b.rows)>0)
			if len(b.rows)>0 {
				row := b.rows[0]
				add(rows[:],&count,img,spec.title,"line number",scale,
					{b.body.x,b.body.y+f64(row.top),host.CODE_GUTTER,f64(row.height)},host.CODE_BG,host.HINT_TEXT,.End,8)
				number := &rows[count-1]
				number_scan := number.box
				number_scan[0] += 2*scale
				number.found = ink.measure(img,number_scan,ink.rgb(host.CODE_BG),ink.rgb(host.HINT_TEXT))
			}
		}
		if b.kind == .Document {
			testing.expect(t,len(b.doc_pages)>0,"range fixture has multiple pages")
			for choice in b.doc_pages {
				r, visible := host.range_bar(b,choice.key.id)
				if !visible do continue
				arrow := controls.PAGE_ARROW_W
				add(rows[:],&count,img,spec.title,"previous page",scale,
					{r.x,r.y,arrow,r.h},{0.29,0.31,0.34,1},host.CHROME_TEXT,.Center)
				add(rows[:],&count,img,spec.title,"page number",scale,
					{r.x+arrow,r.y,r.w-2*arrow,r.h},host.CHROME_BG,host.CHROME_TEXT,.Center)
				add(rows[:],&count,img,spec.title,"next page",scale,
					{r.x+r.w-arrow,r.y,arrow,r.h},{0.20,0.37,0.57,1},host.CHROME_TEXT,.Center)
			}
		}
		if b.kind == .Rich && b.kit != nil {
			testing.expect_value(t,b.panel.vp.bounds.x,b.chrome.x+controls.EDGE)
			testing.expect_value(t,b.panel.vp.bounds.x+b.panel.vp.bounds.width,b.chrome.x+b.chrome.w-controls.EDGE)
			state := actions.state(&b.kit.tools)
			for i in 0 ..< widgets.box_count(state) {
				item, valid := widgets.box(state,i)
				if !valid || !item.visible do continue
				r := item.rect
				ink_color := host.HINT_TEXT if item.disabled else host.CHROME_TEXT
				back := host.CHROME_BG if item.disabled else host.TOOL_BG
				add(rows[:],&count,img,spec.title,actions.label(actions.Action(item.action)),scale,
					{f64(r.left),f64(r.top),f64(r.width),f64(r.height)},back,ink_color,.Center,8)
			}
		}
		for i in 0 ..< b.tools.count {
			cell := host.canvas_tool_cell(b,i)
			if cell.w <= 0 do continue
			label, chip := host.canvas_tool_label(b,i)
			enabled, active := host.canvas_tool_state(b,i)
			back := host.TOOL_SELECTED if active else host.TOOL_BG
			color := host.CHROME_TEXT if enabled else host.HINT_TEXT
			add(rows[:],&count,img,spec.title,label,scale,{cell.x,cell.y,cell.w,cell.h},back,color,.Center,8)
			if chip {
				// The left swatch is part of the group, so measure both inks
				// against the same painted cell.
				row := &rows[count-1]
				for x in row.box[0]+row.pad ..< row.found.ink[0] {
					at := ((row.box[1]+row.box[3])/2*img.width+x)*4
					base := ink.rgb(back)
					pixel := [3]u8{px[at+2],px[at+1],px[at]}
					if pixel == base do continue
					row.found.ink[0] = x
					break
				}
			}
		}
		path: [4096]u8
		dir := ink.picture_dir(path[:])
		if len(dir) > 0 {
			name := fmt.tprintf("workspace-%v-%dx",spec.kind,scale)
			testing.expect(t, ink.report(dir,name,img,rows[:count]))
		}
		for row in rows[:count] {
			pass, why := ink.verdict(row)
			testing.expectf(t, pass, "%s / %s: %s %v %v",row.window,row.control,why,row.box,row.found.ink)
		}
	}
}

@(test) control_pixels_at_1x :: proc(t: ^testing.T) {workspace_control_pixels(t,1)}
@(test) control_pixels_at_2x :: proc(t: ^testing.T) {workspace_control_pixels(t,2)}

@(test)
chrome_shortens :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for sample,index in ([2]string{"W", "長"}) {
		title := strings.repeat(sample, 80, context.temp_allocator)
		spec := [?]host.Pane_Spec{{kind=.Code,title=title,width=strip.fixed_width(200),code_text="body",language=.PlainText}}
		s, ok := stage_open(t, spec[:], 2, min_pane_width = 200)
		if !ok do return
		defer stage_close(t, s)
		b := stage_focus(t, s, 0)
		px := stage_frame(t, s)
		if !testing.expect(t, len(px) > 0) do return
		defer delete(px)
		testing.expect_value(t,b.chrome.w,200)
		box := host.chrome_boxes(b).title
		shortened := false
		for entry in s.app.host.cache.entries {
			if len(entry.text) > 0 && strings.has_suffix(entry.text, "…") && strings.has_prefix(entry.text, sample[:1]) {
				shortened = true
			}
		}
		testing.expect(t, shortened, "the cache holds the fitted title ending in an ellipsis")
		button := host.lasso_button_frame(b)
		testing.expect(t, box.x == b.chrome.x+controls.EDGE && box.x+box.w < button.x)
		img := control_image(s,px)
		outer := ink.bounds({b.chrome.x,b.chrome.y,button.x-b.chrome.x,b.chrome.h},2)
		scan := outer
		scan[0] += 4
		rows := [?]ink.Row{{window="workspace narrow",control="pane title",scale=2,box=outer,
			found=ink.measure(img,scan,ink.rgb(host.CHROME_FOCUS),ink.rgb(host.CHROME_BG)),align=.Start,pad=16}}
		pass,why := ink.verdict(rows[0])
		testing.expectf(t,pass,"shortened title: %s %v",why,ink.rests(rows[0]))
		path: [4096]u8
		if dir := ink.picture_dir(path[:]); len(dir)>0 {
			testing.expect(t,ink.report(dir,fmt.tprintf("workspace-narrow-%d-2x",index),img,rows[:]))
		}
	}
}

@(test)
control_edges :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	spec := [?]host.Pane_Spec{{kind=.Draw,title="Draw",width=strip.fixed_width(440)}}
	s, ok := stage_open(t, spec[:], 2)
	if !ok do return
	defer stage_close(t, s)
	b := stage_focus(t, s, 0)
	testing.expect_value(t, host.chrome_boxes(b).title.x, b.chrome.x+controls.EDGE)
	testing.expect_value(t, host.canvas_tool_cell(b,0).x, b.body.x+controls.EDGE)
}

@(test)
control_hits :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	doc, open_err, resource := demo.open()
	if !testing.expect(t, open_err == .None && resource == .None) do return
	defer pdf.close(&doc)
	spec := [?]host.Pane_Spec{
		{kind=.Reader,title="Reader",width=strip.fixed_width(440)},
		{kind=.Catalog,title="Catalog",width=strip.fixed_width(440)},
	}
	s, ok := stage_open(t,spec[:],2,consumer_config("Reader","",&doc,{}))
	if !ok do return
	defer stage_close(t,s)
	b := stage_focus(t,s,0)
	for i in 0 ..< 3 {
		r := host.book_button(b,i)
		if !testing.expect(t, r.w > 0) do return
		box := ink.bounds({r.x,r.y,r.w,r.h},2)
		x0, x1 := (f64(box[0])+.5)/2, (f64(box[2])-.5)/2
		y0, y1 := (f64(box[1])+.5)/2, (f64(box[3])-.5)/2
		testing.expect_value(t, host.book_tool_at(b,{x0,y0}),i)
		testing.expect_value(t, host.book_tool_at(b,{x1,y1}),i)
		testing.expect_value(t, host.book_tool_at(b,{x0-.5,y0}),-1)
		testing.expect_value(t, host.book_tool_at(b,{x1+.5,y1}),-1)
	}
}
