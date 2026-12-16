#+build darwin
#+test
package avfoundation

import "core:testing"

@(test)
test_opaque_avc :: proc(t: ^testing.T) {
	e := Opacity_Evidence{valid = true, media = 0x76696465, codec = 0x61766331}
	testing.expect(t, opaque_avc(e))
	e.depth_present, e.depth, e.contains_present = true, 24, true
	testing.expect(t, opaque_avc(e))
	for i in 0 ..< 7 {
		bad := e
		switch i {
		case 0: bad.valid = false
		case 1: bad.media = 0
		case 2: bad.codec = 0
		case 3: bad.has_alpha = true
		case 4: bad.alpha_mode = true
		case 5: bad.contains_alpha = true
		case 6: bad.depth = 32
		}
		testing.expect(t, !opaque_avc(bad))
	}
}
