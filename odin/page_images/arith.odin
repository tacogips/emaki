package page_images

// arith.odin: pure, allocation-free decisions shared by production code, the Lean oracle
// comparison and the replay runner. Every proc here has a counterpart in
// proofs/Verified.lean with the same case analysis. All procs are package-private; the
// limits below are public documentation of the contract.
//
// Fixed widths: displayed and target axes are u32, products are widened to u64 before any
// multiplication by an element size. Limits are inclusive.

import "base:intrinsics"

MAX_PAGES :: 65_536
MAX_PATH_BYTES :: 4096
MAX_PATHS_TOTAL :: 16 << 20
MAX_ENCODED_PAGE :: 64 << 20
MAX_ENCODED_TOTAL :: 512 << 20
MAX_SRC_AXIS :: 32_768
MAX_SRC_PIXELS :: 64 << 20
MAX_TGT_AXIS :: 16_384
MAX_TGT_PIXELS :: 16 << 20
MAX_JSON_BYTES :: 16 << 20
MAX_DEPTH :: 64
MAX_BLOCKS :: 65_536
MAX_WORDS :: 262_144
MAX_STRING_BYTES :: 16 << 20

// Outcome of the render entry checks, in precedence order.
@(private)
Entry_Tag :: enum u8 {
	Ok,
	Cancelled,
	Page_Out_Of_Range,
	Zero_Axis,
	Overflow,
}

// Target size admission: zero axis first, then any limit. The product is formed in u64.
@(private)
target_admit :: proc "contextless" (w, h: u32) -> Entry_Tag {
	if w == 0 || h == 0 {
		return .Zero_Axis
	}
	if w > MAX_TGT_AXIS || h > MAX_TGT_AXIS {
		return .Overflow
	}
	if u64(w) * u64(h) > MAX_TGT_PIXELS {
		return .Overflow
	}
	return .Ok
}

// First failing check wins: cancellation, page range, then target admission.
@(private)
render_entry :: proc "contextless" (cancelled, page_ok: bool, w, h: u32) -> Entry_Tag {
	if cancelled {
		return .Cancelled
	}
	if !page_ok {
		return .Page_Out_Of_Range
	}
	return target_admit(w, h)
}

// Number of RGBA bytes of an admitted target.
@(private)
target_bytes :: proc "contextless" (w, h: u32) -> u64 {
	return 4 * u64(w) * u64(h)
}

// Byte offset of the first channel of pixel (x, y), or ok = false outside the bitmap.
@(private)
pixel_offset :: proc "contextless" (w, h, x, y: u32) -> (off: u64, ok: bool) {
	if x >= w || y >= h {
		return 0, false
	}
	return 4 * (u64(y) * u64(w) + u64(x)), true
}

// Source image admission for a decoded property pair (signed, as read from CFNumber).
@(private)
source_admit :: proc "contextless" (w, h: i64) -> bool {
	if w <= 0 || h <= 0 || w > MAX_SRC_AXIS || h > MAX_SRC_AXIS {
		return false
	}
	return u64(w) * u64(h) <= MAX_SRC_PIXELS
}

// used + add <= limit without overflow or underflow. A used value above the limit is
// already a violation.
@(private)
capacity_ok :: proc "contextless" (used, add, limit: u64) -> bool {
	if used > limit {
		return false
	}
	return add <= limit - used
}

// Smallest proportional edge that is sufficient for both capped target axes.
// Requires positive displayed axes (the caller has admitted them).
@(private)
thumbnail_edge :: proc "contextless" (d, e, w, h: u32) -> u64 {
	dd, ee := u64(d), u64(e)
	m := max(dd, ee)
	req_w := (u64(min(w, d)) * m + dd - 1) / dd
	req_h := (u64(min(h, e)) * m + ee - 1) / ee
	return clamp(max(req_w, req_h), 1, m)
}

// One step of word placement. hit is an absolute index from find_bytes (negative = miss).
// Accepts only a nonempty word that starts at or after the cursor and ends within the text.
@(private)
word_step :: proc "contextless" (text_len, cursor: uint, hit: int, wlen: uint) -> (start, end, next: uint, ok: bool) {
	if hit < 0 || wlen == 0 || cursor > text_len || wlen > text_len {
		return 0, 0, cursor, false
	}
	s := uint(hit)
	if s < cursor || s > text_len - wlen {
		return 0, 0, cursor, false
	}
	return s, s + wlen, s + wlen, true
}

// Reference count decisions. A zero count is a retired object that must never be revived.
@(private)
retain_decision :: proc "contextless" (old: u64) -> (nv: u64, ok: bool) {
	if old == 0 || old == max(u64) {
		return old, false
	}
	return old + 1, true
}

@(private)
drop_decision :: proc "contextless" (old: u64) -> (nv: u64, last: bool, ok: bool) {
	if old == 0 {
		return 0, false, false
	}
	return old - 1, old == 1, true
}

// Atomic counterparts used by snapshots.
@(private)
refs_retain :: proc "contextless" (p: ^u64) -> bool {
	for {
		old := intrinsics.atomic_load_explicit(p, .Acquire)
		nv, ok := retain_decision(old)
		if !ok {
			return false
		}
		if _, swapped := intrinsics.atomic_compare_exchange_weak_explicit(p, old, nv, .Acq_Rel, .Relaxed); swapped {
			return true
		}
	}
}

// Drop one reference; true only for the caller that surrendered the last one.
@(private)
refs_drop :: proc "contextless" (p: ^u64) -> bool {
	for {
		old := intrinsics.atomic_load_explicit(p, .Acquire)
		nv, last, ok := drop_decision(old)
		if !ok {
			return false
		}
		if _, swapped := intrinsics.atomic_compare_exchange_weak_explicit(p, old, nv, .Acq_Rel, .Relaxed); swapped {
			return last
		}
	}
}

// Wrapping FNV-1a over each path's bytes followed by one zero byte.
@(private)
path_key :: proc(paths: []string) -> u64 {
	id := u64(0xcbf29ce484222325)
	for p in paths {
		for i in 0 ..< len(p) {
			id = (id ~ u64(p[i])) * 0x100000001b3
		}
		id = (id ~ 0) * 0x100000001b3
	}
	return id
}

// Checks of the dimensions ImageIO returned for a thumbnail request.
@(private)
thumbnail_dims_ok :: proc "contextless" (tw, th: u64, d, e, w, h: u32, edge: u64) -> bool {
	need_w := u64(min(w, d))
	need_h := u64(min(h, e))
	if tw < need_w || th < need_h || tw > u64(d) || th > u64(e) || tw > edge || th > edge {
		return false
	}
	if tw * th > MAX_SRC_PIXELS {
		return false
	}
	m := u64(max(d, e))
	if edge == m {
		return tw == u64(d) && th == u64(e)
	}
	return true
}
