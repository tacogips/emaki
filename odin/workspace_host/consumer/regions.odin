#+build darwin
package main

import ed "emaki:editor"

import "core:fmt"
import host "emaki:workspace_host"

// Independent of the placement and clip produced by the host. The fixture
// has half-width columns with a 320 pt minimum, two 24 pt headers, and
// a 25 pt Vim status line. Focus advances from left to right.
Region_Frame :: struct {
	px: []u8,
	width, scale, left, span: int,
}

region_frame :: proc(px: []u8, width, scale, index: int) -> Region_Frame {
	span := max(width/2,320)
	return {px,width,scale,0 if index == 0 else width-span,span}
}

rgb_at :: proc(f: Region_Frame, x,y: int) -> [3]int {
	i := (y*f.width*f.scale+x)*4
	return {int(f.px[i+2]),int(f.px[i+1]),int(f.px[i])}
}

matches :: proc(f: Region_Frame, x,y,w,h: int, color: [3]int, tolerance := 4) -> int {
	n := 0
	for j in y*f.scale..<(y+h)*f.scale {
		for i in (f.left+x)*f.scale..<(f.left+x+w)*f.scale {
			p := rgb_at(f,i,j)
			if abs(p.r-color.r) <= tolerance && abs(p.g-color.g) <= tolerance && abs(p.b-color.b) <= tolerance {n += 1}
		}
	}
	return n
}

// The tool band of the Draw and Diagram panes at the two column widths of the fixture,
// from the measured label widths.
band :: proc(kind: host.Kind, span: int) -> int {
	#partial switch kind {
	case .Draw: return 76 if span == 320 else 52 if span == 490 else 0
	case .Diagram: return 124 if span == 320 else 76 if span == 490 else 0
	}
	return 0
}

diagram_regions :: proc(f: Region_Frame) -> bool {
	// FLOWCHART spans x=40..790 and y=30..270, with 24 pt side padding.
	// Check contrasting background, Start outline and fill, then the connector.
	z := f64(f.span-48)/750
	mid := int(344+f64(band(.Diagram,f.span))/2-75*z)
	if matches(f,17,mid-3,4,6,{250,250,252},1) != 24*f.scale*f.scale {return false}
	for y in (mid-3)*f.scale..<(mid+3)*f.scale {
		// The centered stroke covers pixels on both sides of the edge.
		x := (f.left+24)*f.scale
		if min(rgb_at(f,x-1,y).g,rgb_at(f,x,y).g) >= 225 {return false}
	}
	if matches(f,24+int(30*z),mid-5,8,10,{255,255,255},1) < 60*f.scale*f.scale {return false}
	x0 := (f.left+24+int(150*z))*f.scale
	x1 := (f.left+24+int(190*z))*f.scale
	for x in x0..<x1 {
		line := false
		for y in (mid-2)*f.scale..<(mid+3)*f.scale {
			if rgb_at(f,x,y).g < 190 {line = true}
		}
		if !line {return false}
	}
	return true
}

frame_guards :: proc(f: Region_Frame) -> bool {
	sq := f.scale*f.scale
	// Body paint must leave the focused header and bottom border untouched.
	if matches(f,6,3,8,1,{43,77,133}) != 8*sq ||
	   matches(f,f.span-24,26,12,2,{92,173,255}) != 24*sq ||
	   matches(f,10,639,f.span-20,1,{92,173,255}) != (f.span-20)*sq {return false}
	if f.left != 0 && matches(f,-30,26,12,2,{33,38,51}) != 24*sq {return false}
	return true
}

// Sample the caret's last device column just before the first line's text.
// The bar is black and stops before the two columns of its former position.
rich_caret :: proc(f: Region_Frame) -> bool {
	for y in 48*f.scale..<68*f.scale {
		p := rgb_at(f,(f.left+8)*f.scale-1,y)
		if max(p.r,p.g,p.b) > 5 {return false}
	}
	for x in (f.left+8)*f.scale..<(f.left+10)*f.scale {
		continuous := true
		for y in 48*f.scale..<68*f.scale {
			p := rgb_at(f,x,y)
			if max(p.r,p.g,p.b) > 5 {continuous = false; break}
		}
		if continuous {return false}
	}
	return true
}

check_regions :: proc(b: ^host.Pane_Box, f: Region_Frame) -> bool {
	r := b.body_clip
	vim := b.kind == .Code && ed.engine_vim_enabled(&b.eng)
	bottom := 615 if vim else 640
	above := band(b.kind,f.span)
	if r.x != f64(f.left) || r.y != f64(48+above) || r.w != f64(f.span) || r.h != f64(bottom-48-above) {return false}
	sq := f.scale*f.scale
	if !frame_guards(f) {return false}
	fmt.eprintfln("checking %v at %d pt, %dx",b.kind,f.width,f.scale)
	switch b.kind {
	case .Reader, .Catalog, .Scans, .Stream: return false
	case .Code:
		if vim && (matches(f,4,617,120,20,{31,31,31}) < 900*sq ||
		           matches(f,4,617,120,20,{225,225,225},50) < 3*sq) {return false}
		if b.ws.specs[b.spec_index].code_text != SAMPLE {return true}
		return matches(f,3,48,230,65,{255,209,89},12) >= 8*sq &&
		       matches(f,3,48,280,65,{140,217,140},12) >= 5*sq
	case .Document:
		return matches(f,3,48,260,48,{140,77,20},20) >= 4*sq
	case .Rich:
		return rich_caret(f) && matches(f,3,48,160,65,{20,20,26},30) >= 12*sq
	case .Draw:
		return matches(f,5,50+band(.Draw,f.span),220,150,{136,192,208},10) >= 100*sq
	case .Diagram:
		return diagram_regions(f)
	}
	return false
}

// Compare only the edited area. An unrelated focus or header repaint
// cannot stand in for an insertion, selection, new stroke or camera move.
changed_region :: proc(f: Region_Frame, px: []u8, x,y,w,h,minimum: int) -> bool {
	if len(f.px) != len(px) {return false}
	after := f
	after.px = px
	n := 0
	for j in y*f.scale..<(y+h)*f.scale {
		for i in (f.left+x)*f.scale..<(f.left+x+w)*f.scale {
			d := rgb_at(f,i,j)-rgb_at(after,i,j)
			if abs(d.r)+abs(d.g)+abs(d.b) >= 52 {n += 1}
		}
	}
	return n >= minimum*f.scale*f.scale
}
