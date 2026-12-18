package document_host

import "core:math"

// Pure geometry decisions shared by the host and the Lean proofs.

LATTICE :: 1024.0
LATTICE_LIMIT :: f64(1 << 52) // |x| bound keeping 1024*x exactly representable

// lattice_key converts a finite coordinate to the signed integer key floor(1024*x + 0.5).
lattice_key :: proc(x: f64) -> (key: i64, ok: bool) {
	if math.is_nan(x) || math.is_inf(x) || abs(x) >= LATTICE_LIMIT / LATTICE {
		return 0, false
	}
	// Adding 0.5 directly can round an already integral odd key up at large
	// magnitudes, where f64 spacing is 0.5. Split the integer and fraction
	// first so that representable lattice points remain unchanged.
	scaled := x * LATTICE
	base := math.floor(scaled)
	if scaled - base >= 0.5 {
		base += 1
	}
	return i64(base), true
}

Stop :: struct {
	byte:      uint,
	x:         f64,
	secondary: bool,
	ordinal:   u32,
}

// choose_stop picks the stop minimising (|key distance|, byte, secondary, ordinal).
choose_stop :: proc(stops: []Stop, probe: f64) -> (index: int, ok: bool) {
	pk, pok := lattice_key(probe)
	if !pok || len(stops) == 0 {
		return 0, false
	}
	best := -1
	best_d: i128
	for s, i in stops {
		k, kok := lattice_key(s.x)
		if !kok {
			return 0, false
		}
		d := i128(k) - i128(pk)
		if d < 0 {
			d = -d
		}
		if best < 0 || stop_less(d, s, best_d, stops[best]) {
			best, best_d = i, d
		}
	}
	return best, true
}

@(private)
stop_less :: proc(d: i128, s: Stop, bd: i128, b: Stop) -> bool {
	if d != bd {
		return d < bd
	}
	if s.byte != b.byte {
		return s.byte < b.byte
	}
	if s.secondary != b.secondary {
		return !s.secondary
	}
	return s.ordinal < b.ordinal
}

// fit_slot quantises one natural slot (w,h) to the available width. Dimensions are positive
// integers. Without fit the natural size is kept. Fit never enlarges.
fit_slot :: proc(w, h, avail: i64, fit: bool) -> (fw, fh: i64, ok: bool) {
	if w < 1 || h < 1 || avail < 1 {
		return 0, 0, false
	}
	fw = min(w, avail) if fit else w
	if fw == w {
		return w, h, true
	}
	q := i128(h) * i128(fw) / i128(w)
	fh = max(1, i64(q))
	return fw, fh, true
}

// stack_step adds one reserved height to the running stack offset with overflow detection.
stack_step :: proc(total, h: i64) -> (sum: i64, ok: bool) {
	if total < 0 || h < 1 || total > i64(max(i32)) - h {
		return 0, false
	}
	return total + h, true
}

Band :: struct {
	y: f64,
	h: f64,
}

// row_window returns [first, last) of rows of ordered, disjoint, positive bands whose bottom
// exceeds clip_top and whose top is below clip_bottom. An empty clip selects nothing.
row_window :: proc(bands: []Band, clip_top, clip_bottom: f64) -> (first, last: int) {
	return row_window_yh(bands, clip_top, clip_bottom)
}

// The same interval applies to any ordered rows with f64 y and h fields.
row_window_yh :: proc(bands: []$T, clip_top, clip_bottom: f64) -> (first, last: int) {
	if !(clip_top < clip_bottom) {
		return 0, 0
	}
	lo, hi := 0, len(bands)
	for lo < hi { // first band with bottom > clip_top
		mid := lo + (hi - lo) / 2
		if bands[mid].y + bands[mid].h > clip_top {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	first = lo
	hi = len(bands)
	for lo < hi { // first band with top >= clip_bottom
		mid := lo + (hi - lo) / 2
		if bands[mid].y >= clip_bottom {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return first, max(lo, first)
}

Box :: struct {
	x0, y0, x1, y1: i64,
}

// visible_intersection is the positive-area intersection or ok=false.
visible_intersection :: proc(b, clip: Box) -> (r: Box, ok: bool) {
	r = Box{max(b.x0, clip.x0), max(b.y0, clip.y0), min(b.x1, clip.x1), min(b.y1, clip.y1)}
	return r, r.x0 < r.x1 && r.y0 < r.y1
}

// Identity of one published pair and of a candidate ticket.
Identity :: struct {
	lifetime:      u64,
	source_epoch:  u64,
	generation:    u64,
	geometry:      u64,
	text_revision: u64,
	serial:        u64,
}

// admit accepts a candidate only when it equals the current identity and is the newest unused
// ticket. A retired, duplicate or older ticket can never replace a newer stamp.
admit :: proc(current, candidate: Identity, latest_serial: u64, used: bool) -> bool {
	return !used && candidate == current && candidate.serial == latest_serial && candidate.serial != 0
}
