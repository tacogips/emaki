#+build darwin
package rich_paint

// Pure shelf allocator of one square atlas page. It touches no Metal object, so the
// proofs (proofs/Paint.lean, "Atlas") and the tests drive exactly the production code.
//
// A page of `dim` x `dim` texels is cut into horizontal shelves stacked from the top:
// shelf k owns the band [y, y + h) and has filled the columns [0, x). A region is carved
// from the free end of one shelf (columns x .. x + w) or from a new shelf opened at
// `next_y`. Regions are never moved or freed individually; a page is emptied as a whole
// (shelf_reset), which is only legal while no pending frame pins it.
//
// Invariants (Paint.lean):
//   * every shelf lies inside the page: y + h <= next_y <= dim, x <= dim;
//   * shelves are stacked: shelf k + 1 starts where shelf k ends, the last ends at next_y;
//   * every returned region lies inside the page and inside the band of its shelf;
//   * a region never overlaps an earlier region of the same page.

SHELF_ALIGN :: 8

Shelf :: struct {
	y, h: i32, // band
	x:    i32, // columns [0, x) are taken
}

Atlas_Region :: struct {
	x, y, w, h: i32,
}

shelf_round :: proc "contextless" (h: i32) -> i32 {
	return (h + (SHELF_ALIGN - 1)) / SHELF_ALIGN * SHELF_ALIGN
}

// shelf_alloc places a w x h region on a `dim` x `dim` page. ok is false when the page has
// no room (nothing changes). Preference: the tightest existing shelf at most twice as
// tall as needed, else a new shelf, else any shelf that is tall enough.
shelf_alloc :: proc(shelves: ^[dynamic]Shelf, next_y: ^i32, dim, w, h: i32) -> (r: Atlas_Region, ok: bool, err: Error) {
	if w <= 0 || h <= 0 || w > dim || h > dim || dim <= 0 {
		return {}, false, .Bad_Input
	}
	rounded := shelf_round(h)
	best := -1
	for s, i in shelves {
		if s.h >= h && s.h <= 2 * rounded && dim - s.x >= w {
			if best < 0 || s.h < shelves[best].h {
				best = i
			}
		}
	}
	if best < 0 && next_y^ + rounded <= dim {
		if reserve(shelves, len(shelves) + 1) != nil {
			return {}, false, .Out_Of_Memory
		}
		append(shelves, Shelf{y = next_y^, h = rounded, x = 0})
		next_y^ += rounded
		best = len(shelves) - 1
	}
	if best < 0 {
		for s, i in shelves {
			if s.h >= h && dim - s.x >= w {
				if best < 0 || s.h < shelves[best].h {
					best = i
				}
			}
		}
	}
	if best < 0 {
		return {}, false, .None
	}
	s := &shelves[best]
	r = Atlas_Region{s.x, s.y, w, h}
	s.x += w
	return r, true, .None
}

// shelf_reset empties the page; capacity of the shelf list is kept.
shelf_reset :: proc(shelves: ^[dynamic]Shelf, next_y: ^i32) {
	clear(shelves)
	next_y^ = 0
}

// shelf_used_area returns the texels left of every shelf cursor (taken, including height
// slack inside a band) and the summed band heights (reserved rows). Used by the
// fragmentation counters: taken / (reserved * dim) is the filled share of the shelves.
shelf_used_area :: proc "contextless" (shelves: []Shelf) -> (taken: u64, reserved: u64) {
	for s in shelves {
		taken += u64(s.x) * u64(s.h)
		reserved += u64(s.h)
	}
	return
}

// shelf_ok checks the invariants above on a live shelf list.
shelf_ok :: proc "contextless" (shelves: []Shelf, next_y, dim: i32) -> bool {
	if next_y < 0 || next_y > dim {
		return false
	}
	y: i32 = 0
	for s in shelves {
		if s.y != y || s.h <= 0 || s.x < 0 || s.x > dim {
			return false
		}
		y += s.h
	}
	return y == next_y
}
