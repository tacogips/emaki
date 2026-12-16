#+build darwin
package terminal_view

import "core:math"
import "../../hop"
import text "../../../vendor/gekko/text"

@(private)
Badge_Box :: struct {
	left, top, w, h: int,
}

@(private)
Hop_Cells :: struct {
	scale: [2]f64,
	w, h: int,
	boxes: [len(hop.DEFAULT_KEYS)]Badge_Box,
}

// Measure once per effective scale, including captures before Metal is attached.
@(private)
hop_measure :: proc(v: ^View) -> bool {
	if v.hop_cells.scale == v.scale && v.hop_cells.w > 0 {
		return true
	}
	cells := Hop_Cells{scale = v.scale}
	ink, _, pad, size := slot_style(.Hop)
	keys := hop.DEFAULT_KEYS
	for i in 0 ..< len(keys) {
		ln: text.Line
		if text.line_init(&ln, keys[i:i+1], FONT_FAMILY, size, v.allocator) != .None {
			return false
		}
		defer text.line_destroy(&ln)
		bm: text.Bitmap
		defer text.bitmap_destroy(&bm)
		if text.rasterize(&bm, &ln, ink, v.scale, v.allocator) != .None {
			return false
		}
		box, ok := badge_bounds(&bm, &ln, pad, v.scale)
		if !ok {
			return false
		}
		cells.boxes[i] = box
		cells.w = max(cells.w, box.w)
		cells.h = max(cells.h, box.h)
	}
	v.hop_cells = cells
	return true
}

// Half-open pixel bounds. Convert the already quantized target x exactly as
// the encoder will. Reject a partial pixel at either edge of the clip.
@(private)
hop_place :: proc(v: ^View, c: Content, row: uint, x: f32, digits: int) -> (p: [2]int, ok: bool) {
	if digits < 1 || digits > 3 || row < v.first || row >= v.end || !finite(f64(x)) {
		return {}, false
	}
	s := v.scale
	w, h := digits * v.hop_cells.w, v.hop_cells.h
	px := math.floor((c.x + f64(x) - v.scroll_x) * s.x + 0.5)
	py := math.floor((c.y + (f64(row) + 0.5) * v.row_h - v.scroll_y) * s.y - f64(h) / 2 + 0.5)
	if px < c.x*s.x || py < c.y*s.y || px + f64(w) > (c.x+c.w)*s.x || py + f64(h) > (c.y+c.h)*s.y {
		return {}, false
	}
	return {int(px), int(py)}, true
}

// The scanner visits nondecreasing y. One W-wide bucket can contain at
// most one live left edge. Only adjacent buckets can overlap, even for
// reversed text. Expired entries are overwritten without a row sweep.
@(private)
hop_claim :: proc(buckets: [][2]int, p: [2]int, width, height: int) -> bool {
	k := p.x / width
	for i in max(0,k-1) ..< min(len(buckets),k+2) {
		prev := buckets[i]
		if prev.y > p.y && abs(prev.x - p.x) < width {
			return false
		}
	}
	buckets[k] = {p.x, p.y + height}
	return true
}

// Resolve each distinct digit at most once per preparation. These pointers
// never survive a trim. Narrowing only removes targets and shortens boxes
// at a fixed left edge, so the scan's disjointness invariant is preserved.
@(private)
Hop_Digits :: [128]^Label

@(private)
hop_prepare :: proc(v: ^View, c: Content, digits: ^Hop_Digits) -> bool {
	keys := hop.DEFAULT_KEYS
	seen: [128]bool
	n := hop.session_count(&v.hop)
	if n == 0 || n > hop.MAX_TARGETS || v.hop_cells.scale != v.scale {
		return false
	}
	for i in 0 ..< n {
		t, ok := hop.session_target(&v.hop, i)
		suffix := hop.session_suffix(&v.hop, i)
		if !ok {
			return false
		}
		if _, fits := hop_place(v, c, t.row, t.x, len(suffix)); !fits {
			return false
		}
		for r in suffix {
			if r < 'a' || r > 'z' {
				return false
			}
			if seen[r] {
				continue
			}
			seen[r] = true
			idx := 0
			for idx < len(keys) && keys[idx] != u8(r) {
				idx += 1
			}
			if idx == len(keys) {
				return false
			}
			if .Painter in v.up {
				l := view_label(v, keys[idx:idx+1], .Hop)
				if l == nil || !l.ok || l.scale != v.scale {
					return false
				}
				s := &l.sprite
				if !s.ready || s.texture == nil || s.scale != v.scale ||
				   (Badge_Box{s.left, s.top, s.width, s.height}) != v.hop_cells.boxes[idx] {
					return false
				}
				digits[r] = l
			}
		}
	}
	return true
}
