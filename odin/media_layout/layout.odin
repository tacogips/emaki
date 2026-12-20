package media_layout

import "core:math"

Rect :: struct {x,y,width,height: f64}

// Fit a logical media surface inside its reserved document slot. Reject
// unrepresentable dimensions before forwarding any geometry to a renderer.
contain :: proc(slot:Rect,width,height:u32) -> (Rect,bool) {
	if width == 0 || height == 0 || !(slot.width>0 && slot.height>0) ||
	   !finite(slot.width) || !finite(slot.height) ||
	   !finite(slot.x) || !finite(slot.y) {return {},false}
	scale := min(slot.width/f64(width),slot.height/f64(height))
	w,h := f64(width)*scale,f64(height)*scale
	x,y := slot.x+(slot.width-w)/2,slot.y+(slot.height-h)/2
	if w<=0 || h<=0 || !finite(x+w) || !finite(y+h) {return {},false}
	return {x,y,w,h},true
}

@(private)
finite :: proc(x:f64) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}
