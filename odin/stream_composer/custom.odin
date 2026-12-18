#+build darwin
package stream_composer

import "core:math"
import "core:strings"
import eh "../element_host"
import gpu "../../vendor/gekko/gpu"
import re "../rich_editor"
import rich "../rich"
import rp "../rich_paint"

// Per-bundle custom-element reporting and drawing for Rich mode. The host is
// opened while the bundle is staged, reported at revision 1 from the painted
// content before encoding, and released after the bundle's last use. Media
// slots for Image, Video and Canvas forward unchanged to Options.media;
// Custom slots resolve through element_host.render_element and Options.custom.

@(private)
custom_configured :: proc(s: ^Owner) -> bool {
	return s.options.mode == .Rich && s.options.registry != nil && s.options.custom != nil
}

@(private)
host_error :: proc(e: eh.Error) -> Error {
	#partial switch e {
	case .None: return .None
	case .Out_Of_Memory: return .Allocation
	case .Overflow: return .Overflow
	case .Busy,.Stale,.Hidden,.Missing,.Callback,.Invalid,.Duplicate_Id: return .Paint
	}
	return .Native
}

@(private)
free_report :: proc(s: ^Owner,keys: []eh.Key) {
	for k in keys {
		delete(k.kind,s.a)
		delete(k.payload,s.a)
	}
	delete(keys,s.a)
}

@(private)
report_equal :: proc(a,b: []eh.Key) -> bool {
	if len(a) != len(b) {return false}
	for x,i in a {
		y := b[i]
		if x.id != y.id || x.kind != y.kind || x.payload != y.payload {return false}
	}
	return true
}

// Reconcile the bundle's reported keys with the current custom elements in
// document order. A failed staging or report retains the prior report and
// aborts preparation; a successful report installs the staged copy at once.
@(private)
report_custom :: proc(s: ^Owner,b: ^Bundle) -> Error {
	elements := re.state(&b.panel).content.elements
	n := 0
	for e in elements {if _,is_custom := e.media.(rich.Custom); is_custom {n += 1}}
	staged,me := make([]eh.Key,n,s.a)
	if me != nil {return .Allocation}
	filled := 0
	transferred := false
	defer if !transferred {
		for k in staged[:filled] {
			delete(k.kind,s.a)
			delete(k.payload,s.a)
		}
		delete(staged,s.a)
	}
	for e in elements {
		c,is_custom := e.media.(rich.Custom)
		if !is_custom {continue}
		kind,ke := strings.clone(c.kind,s.a)
		if ke != nil {return .Allocation}
		payload,pe := strings.clone(c.payload,s.a)
		if pe != nil {delete(kind,s.a);return .Allocation}
		staged[filled] = {e.id,kind,payload}
		filled += 1
	}
	if b.reported && report_equal(staged,b.report) {
		free_report(s,staged)
		transferred = true
		return set_bundle_visible(s,b,true)
	}
	if err := eh.report(s.options.registry,b.host,1,staged); err != .None {
		return host_error(err)
	}
	// Install immediately; later drawing failure keeps this report.
	if b.report != nil {free_report(s,b.report)}
	b.report,b.reported,filled = staged,true,n
	transferred = true
	return set_bundle_visible(s,b,true)
}

// Track visibility apart from reporting so a failed show retries on the next
// encode and a hidden/suspended pane hides mounted elements.
@(private)
set_bundle_visible :: proc(s: ^Owner,b: ^Bundle,want: bool) -> Error {
	if b == nil || !b.host_open || b.visible == want {return .None}
	if err := eh.set_visible(s.options.registry,b.host,1,want); err != .None {
		return host_error(err)
	}
	b.visible = want
	return .None
}

@(private)
custom_media_draw :: proc(user: rawptr,enc: ^gpu.Encoder,req: ^rp.Media_Request) -> bool {
	s := (^Owner)(user)
	if s == nil || req == nil || !custom_configured(s) {return false}
	b := s.input
	if b == nil || !b.host_open {return false}
	found := false
	is_custom := false
	key := eh.Key{}
	for e in re.state(&b.panel).content.elements {
		if e.id == req.id {
			found = true
			if c,ok := e.media.(rich.Custom); ok {
				is_custom = true
				key = {e.id,c.kind,c.payload}
			}
			break
		}
	}
	if !found {return false}
	if !is_custom {
		draw := s.options.media.draw
		return draw == nil || draw(s.options.media.user,enc,req)
	}
	for v in ([2]f64{req.slot.width,req.slot.height}) {
		if !finite_point(v) || v <= 0 {return false}
	}
	for v in req.scale {
		if !finite_point(v) || v <= 0 {return false}
	}
	wf := math.ceil(req.slot.width*req.scale.x)
	hf := math.ceil(req.slot.height*req.scale.y)
	if !finite_point(wf) || !finite_point(hf) || wf < 1 || hf < 1 ||
	   wf > f64(max(u32)) || hf > f64(max(u32)) {return false}
	result,err := eh.render_element(s.options.registry,{b.host,1,key},
		{width=u32(wf),height=u32(hf),allocator=s.a})
	defer eh.result_destroy(&result)
	if err != .None && !(err == .Missing && result.tag == .Placeholder) {return false}
	return s.options.custom(s.options.user,enc,req,result)
}
