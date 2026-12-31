#+build darwin
package emaki_strip_window

// GPU encoding of one composed slot list into a borrowed command buffer and pass: clear the
// attachment once, open one encoder with the actual viewport, emit maximal runs of quads,
// text sprites and custom operations in strict paint order, and end encoding on every path.
// The same procedure serves the window draw hook and the offscreen readback tests. Gekko
// (or the test) alone commits, presents and releases the command buffer.

import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"

// Emits one list into an active encoder over `attachment`. Bindings and clip are restored
// between runs: every emitter rebinds its pipeline, and the full viewport and scissor are
// reinstated after each custom operation.
host_encode_list :: proc(
	l: ^Draw_List,
	r: ^gm.Renderer,
	tp: ^gtext.Painter,
	enc: ^gm.Encoder,
	attachment: ^gm.Texture,
	target: paths.Target,
	culprit: ^Pane_Id = nil,
) -> bool {
	n := len(l.items)
	i := 0
	for i < n {
		kind := l.items[i].kind
		j := i
		for j < n && l.items[j].kind == kind {
			j += 1
		}
		first := l.items[i].index
		last := l.items[j - 1].index + 1
		switch kind {
		case .Quad:
			gm.emit_quads(r, enc, target.logical, target.pixels, l.quads[first:last], nil)
		case .Text:
			if gtext.emit_draws(tp, enc, attachment, target.logical, l.draws[first:last]) != .None {
				return false
			}
		case .Custom:
			for k in first ..< last {
				rec := l.customs[k]
				if !rec.op.encode(rec.op.user, enc, attachment, target) {
					if culprit != nil {culprit^ = rec.owner}
					return false
				}
				gm.restore_full(enc, target.pixels)
			}
		}
		i = j
	}
	return true
}

// Clears the pass attachment to the strip background and encodes slot `idx`.
host_encode_slot :: proc(
	h: ^Host,
	idx: int,
	r: ^gm.Renderer,
	tp: ^gtext.Painter,
	cmd: ^gm.Command,
	pass: ^gm.Pass,
	target: paths.Target,
) -> bool {
	if cmd == nil || pass == nil || r == nil || tp == nil {
		return false
	}
	tex := gm.color_target(pass)
	enc := gm.begin_clear(r, cmd, pass, target.pixels, {
		f64(BG_COLOR[0]), f64(BG_COLOR[1]), f64(BG_COLOR[2]), f64(BG_COLOR[3]),
	})
	if enc == nil {
		return false
	}
	defer gm.end_overlay(enc)
	gm.restore_full(enc, target.pixels)
	return host_encode_list(&h.slots[idx].list, r, tp, enc, tex, target, &h.culprit)
}
