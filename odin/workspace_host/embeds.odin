#+build darwin
package emaki_workspace_host

import pb "../pdf_bridge"
import rich "../rich"
import rl "../rich_layout"
import rp "../rich_paint"
import re "../rich_editor"
import gpu "../../vendor/gekko/gpu"

// A bridge follows a physical ticket slot. Other in-flight draws retain
// their own texture cache even when edits remove the referenced element.
embed_media :: proc(b: ^Pane_Box, phys: int, elements: []rich.Rich_Element, view: rl.View, bounds, clip: gpu.Rect) -> (rp.Media_Provider,bool) {
	if len(elements) == 0 && b.embeds[phys] == nil {return {},true}
	if b.embeds[phys] == nil {
		bridge, err := new(pb.Bridge,b.allocator)
		if err != nil || bridge == nil {return {},false}
		if pb.init_media(bridge,b.renderer,b.ws.cfg.embeds,b.allocator,pb.DEFAULT_LIMITS) != .None {
			free(bridge,b.allocator)
			return {},false
		}
		b.embeds[phys] = bridge
	}
	media, status := pb.begin_media(b.embeds[phys],1,elements,view,bounds,clip,b.placement.logical,b.placement.pixels,{user=b,draw=embed_missing},b.doc_pages[:])
	return media,status == .None
}

// user is the pane box, or nil where only the plain quad is wanted.
embed_missing :: proc(user: rawptr, enc: ^gpu.Encoder, request: ^rp.Media_Draw) -> bool {
	quad := gpu.Quad{bounds=request.slot,clip=request.clip,rgba={0.92,0.84,0.80,1}}
	gpu.emit_quads(request.renderer,enc,request.logical,request.pixels,[]gpu.Quad{quad},nil)
	if b := (^Pane_Box)(user); b != nil && b.kit != nil {
		_ = re.label_media(&b.panel,"PDF page unavailable",enc,request)
	}
	return true
}

// Hidden panes can still have an outstanding GPU read. The last retiring
// ticket performs the deferred release if visibility has not changed again.
embed_drop :: proc(b: ^Pane_Box, phys: int) {
	if bridge := b.embeds[phys]; bridge != nil {
		if pb.destroy(bridge) != .None {fail(b.ws,.Component);return}
		free(bridge,b.allocator)
		b.embeds[phys] = nil
	}
}
