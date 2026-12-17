#+build darwin
#+test
package rich_images

import "core:testing"
import f "../page_images/fixtures"
import "../page_images"

@(test)
bounded_pixels :: proc(t: ^testing.T) {
	raw := [8]byte{255,0,0,255,0,255,0,255}
	data := f.png(2,1,6,raw[:])
	defer delete(data)
	_,short := page_images.thumbnail(data,1120,7)
	testing.expect(t,!short)
	s: Set
	defer destroy(&s)
	id,w,h := add(&s,data)
	testing.expect(t,id == 1 && w == 2 && h == 1 && s.bytes == 8)
	bad,_,_ := add(&s,data[:8])
	testing.expect(t,bad == 0 && s.count == 1)
	clear(&s)
	testing.expect(t,s.count == 0 && s.bytes == 0)
}
