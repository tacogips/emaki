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
			px[(378*scale*520*scale+x)*4+1] = 144
		}
		for y in 375*scale..<381*scale {
			for x in 217*scale..<221*scale {
				o := (y*520*scale+x)*4
				px[o],px[o+1],px[o+2] = 252,250,250
			}
		}
		testing.expect(t,!diagram_regions(f),"connector alone cannot establish a Start shape")
		for y in 375*scale..<381*scale {
			px[(y*520*scale+224*scale)*4+1] = 200
		}
		if !testing.expect(t,diagram_regions(f)) {return}
		px[(378*scale*520*scale+285*scale)*4+1] = 255
		testing.expect(t,!diagram_regions(f))
		testing.expect(t,!changed_region(f,px,12,302,296,210,1))
	}
}

@(test)
rich_caret_requires_continuous_ink :: proc(t: ^testing.T) {
	for scale in 1..=2 {
		px := make([]u8,520*640*scale*scale*4)
		defer delete(px)
		f := region_frame(px,520,scale,2)
		for &v in px {v = 20}
		testing.expect(t,!rich_caret(f))
		for y in 48*scale..<68*scale {
			o := (y*520*scale+(f.left+8)*scale-1)*4
			px[o],px[o+1],px[o+2] = 0,0,0
		}
		testing.expect(t,rich_caret(f))
		for y in 48*scale..<68*scale {
			o := (y*520*scale+(f.left+8)*scale)*4
			px[o],px[o+1],px[o+2] = 0,0,0
		}
		testing.expect(t,!rich_caret(f))
		for y in 48*scale..<68*scale {
			o := (y*520*scale+(f.left+8)*scale)*4
			px[o],px[o+1],px[o+2] = 20,20,20
		}
		px[(55*scale*520*scale+(f.left+8)*scale-1)*4+1] = 20
		testing.expect(t,!rich_caret(f))
	}
}

@(test)
diagram_fit_rejects_wrong_camera :: proc(t: ^testing.T) {
	// With both axes at the margin the drawing is exactly 1:1.
	testing.expect(t,matches_fit({1600,600,10000},798,288))
	testing.expect(t,!matches_fit({1601,600,10000},798,288))
	testing.expect(t,!matches_fit({1600,599,10000},798,288))
	testing.expect(t,!matches_fit({1600,600,9999},798,288))
	testing.expect(t,!matches_fit({1600,600,10001},798,288))
	// Half scale, constrained by width and height respectively.
	testing.expect(t,matches_fit({-800,-13800,5000},423,288))
	testing.expect(t,matches_fit({-38300,-1800,5000},798,168))
	testing.expect(t,!matches_fit({-800,-13800,5000},798,168))
	testing.expect(t,!matches_fit({0,0,500},48,48))
}

@(test)
embedded_reader_and_catalog :: proc(t: ^testing.T) {
	testing.expect_value(t, run([]string{"--offscreen","--focus","Reader"}), 0)
}
