#+build darwin
package paint

import atlas "../../gekko/atlas"

// Shelf is scratch state for one atlas preparation. A failed reservation does
// not change it, so the caller can abandon the idle slot transaction safely.
@(private)
Shelf :: struct { x, y, bottom: int }

@(private)
shelf_reserve :: proc(s: ^Shelf, width, height: int) -> (atlas.Region, bool) {
	PAGE :: 4096
	if s == nil || width <= 0 || height <= 0 || width > PAGE || height > PAGE { return {}, false }
	next := s^
	if width > PAGE-next.x {
		next.x = 0
		next.y = next.bottom
	}
	if height > PAGE-next.y { return {}, false }
	region := atlas.Region{next.x, next.y, width, height}
	next.x += width
	next.bottom = max(next.bottom, next.y+height)
	s^ = next
	return region, true
}
