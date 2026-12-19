#+test
#+build darwin
package main

import "core:testing"

@(test)
all_panes :: proc(t: ^testing.T) {
	specs, err := pane_inputs({vim=true},nil)
	if !testing.expect(t, err == .None) {return}
	testing.expect(t,offscreen(specs[:]))
}

// A full-height break only one device pixel wide must invalidate the
// connector even if the rest of a high-contrast diagram remains visible.
@(test)
connector_gap :: proc(t: ^testing.T) {
	for scale in 1..=2 {
		px := make([]u8,520*640*scale*scale*4)
		defer delete(px)
		for &v in px {v = 255}
		f := region_frame(px,520,scale,4)
		for x in 275*scale..<297*scale {
			px[(316*scale*520*scale+x)*4+1] = 144
		}
		if !testing.expect(t,diagram_regions(f)) {return}
		px[(316*scale*520*scale+285*scale)*4+1] = 255
		testing.expect(t,!diagram_regions(f))
		testing.expect(t,!changed_region(f,px,12,240,296,210,1))
	}
}
