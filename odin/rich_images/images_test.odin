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
	alias,aw,ah := reuse(&s,id)
	testing.expect(t,alias == 2 && w == aw && h == ah && s.bytes == 8)
	for i in 2..<MAX_IMAGES {
		next,_,_ := reuse(&s,u64(i))
		testing.expect(t,next == u64(i+1) && s.sources[i] == 0)
	}
	rejected,_,_ := reuse(&s,1)
	testing.expect(t,rejected == 0 && s.bytes == 8)
	clear(&s)
	testing.expect(t,s.count == 0 && s.bytes == 0)
}

@(test)
letterbox :: proc(t: ^testing.T) {
	wide := fit({10,10,180,32},64,32)
	testing.expect(t,wide.x == 68 && wide.y == 10 && wide.width == 64 && wide.height == 32)
	narrow := fit({2,4,32,50},64,32)
	testing.expect(t,narrow.x == 2 && narrow.y == 21 && narrow.width == 32 && narrow.height == 16)
}

@(test)
retain_only_inactive_victims :: proc(t: ^testing.T) {
	raw := [4]byte{255,0,0,255}
	data := f.png(1,1,6,raw[:])
	defer delete(data)
	s: Set
	defer destroy(&s)
	for i in 1..=MAX_IMAGES {
		id,_,_ := add(&s,data,u64(i))
		testing.expect_value(t,id,u64(i))
	}
	begin_view(&s)
	first,_,_ := cached(&s,1)
	new_id,_,_ := add(&s,data,100)
	testing.expect(t,first == 1 && new_id == 2 && s.bytes == 4*MAX_IMAGES)
	miss,_,_ := cached(&s,2)
	alias,_,_ := cached(&s,1)
	testing.expect(t,miss == 0 && alias == 3 && s.sources[0] == s.sources[2])
	clear(&s)
	empty,_,_ := cached(&s,1)
	testing.expect(t,empty == 0 && s.bytes == 0 && s.count == 0)
}

@(test)
reserve_preserves_pinned_pixels :: proc(t: ^testing.T) {
	s: Set
	defer destroy(&s)
	for &item,i in s.items[:16] {
		item = {key=u64(i+1),width=1024,height=1024,active=i < 15}
	}
	s.bytes = MAX_BYTES
	testing.expect_value(t,reserve(&s),15)
	testing.expect_value(t,s.bytes,u64(60<<20))
	for item in s.items[:15] {testing.expect(t,item.active && item.width == 1024)}
}
