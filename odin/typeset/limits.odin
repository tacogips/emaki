#+private
package typeset

// Material bounds of the typesetting provider and the checked unsigned 64-bit
// helpers that enforce them. Every helper is pure, allocation free and mirrored
// by a Lean definition in proofs/Verified.lean. proofs/Oracle.lean generates
// boundary vectors that oracle_test.odin compares with these procedures.

MAX_NEST :: 64
MAX_NODES :: 65536
MAX_EMIT :: 1 << 20
MAX_NUMBER :: 4096
MAX_PERCENT :: 100
MAX_VERTICES :: 32
MAX_LABEL :: 256
MAX_TEXT_RUN :: 65536
MARGIN_PT :: 14
TEXT_PT :: 14
FIXED_WIDTH_PT :: 480
FIXED_HEIGHT_PT :: 720
AUTO_BODY_BYTES :: 3000
AUTO_BODY_LINES :: 60
MAX_AXIS_PT :: 4096
PIXELS_PER_PT :: 2
PPI :: 144

MAX_PAGES :: 32
MAX_PAGE_DIM :: 8192
MAX_PIXELS :: 16_000_000
MAX_PNG_TOTAL :: 64 * 1024 * 1024
MAX_DECODE_RGBA :: 64_000_000
MAX_FILTER_BYTES :: 8192
MAX_PROVIDER_ALLOC :: 160 * 1024 * 1024
DEFAULT_DEADLINE_MS :: 10_000

// Conservative layout constants in points, used only for admission.
GLYPH_ADVANCE_PT :: 20
LINE_HEIGHT_PT :: 28
BLOCK_GAP_PT :: 20
HEADING_LINE_PT :: 40

// remaining capacity admission: used must already be within cap.
fits :: proc "contextless" (used, cap, amount: u64) -> bool {
	return used <= cap && amount <= cap - used
}

// checked product, guarded by division, never wraps.
mul_capped :: proc "contextless" (a, b, cap: u64) -> (product: u64, ok: bool) {
	if a == 0 || b == 0 {
		return 0, true
	}
	if a > cap / b {
		return 0, false
	}
	return a * b, true
}

// Two output pixels per point on an axis of at most MAX_AXIS_PT.
scale_px :: proc "contextless" (pt: u64) -> (px: u64, ok: bool) {
	if pt > MAX_AXIS_PT {
		return 0, false
	}
	return pt * PIXELS_PER_PT, true
}

dims_ok :: proc "contextless" (w, h: u64) -> bool {
	return w >= 1 && w <= MAX_PAGE_DIM && h >= 1 && h <= MAX_PAGE_DIM
}

// Scanline size of the decoded stream for one page: rows of one filter byte
// plus width * channels samples. The raw buffer is the exact inflated length.
raw_size :: proc "contextless" (w, h, channels: u64) -> (n: u64, ok: bool) {
	if !dims_ok(w, h) || channels < 1 || channels > 4 || h > MAX_FILTER_BYTES {
		return 0, false
	}
	row, rok := mul_capped(w, channels, MAX_DECODE_RGBA)
	if !rok {
		return 0, false
	}
	body, bok := mul_capped(row, h, MAX_DECODE_RGBA)
	if !bok || !fits(body, MAX_DECODE_RGBA + MAX_FILTER_BYTES, h) {
		return 0, false
	}
	return body + h, true
}

// The scanline filter bound of one page: the filter bytes cannot exceed the
// height, which is at most MAX_FILTER_BYTES.
filter_bytes :: proc "contextless" (h: u64) -> u64 {
	return h
}

// Charge against the provider allocation budget.
alloc_admit :: proc "contextless" (live, request: u64) -> bool {
	return fits(live, MAX_PROVIDER_ALLOC, request)
}

// Whether an actual axis in pixels is consistent with the guarded layout. A
// fixed axis must match exactly. An auto axis must not exceed the estimate.
axis_matches :: proc "contextless" (fixed: bool, expected_pt, actual_px: u64) -> bool {
	px, ok := scale_px(expected_pt)
	if !ok {
		return false
	}
	if fixed {
		return actual_px == px
	}
	return actual_px >= 1 && actual_px <= px + PIXELS_PER_PT
}

// Width left for item text beside its reserved gutter.
usable_width :: proc "contextless" (content, gutter: u64) -> (u64, bool) {
	if gutter >= content {
		return 0, false
	}
	return content - gutter, true
}

// Lines charged for an unwrapped width, at least one.
wrap_lines :: proc "contextless" (width, avail: u64) -> (u64, bool) {
	if avail == 0 {
		return 0, false
	}
	if width == 0 {
		return 1, true
	}
	return (width - 1) / avail + 1, true
}

// Source of a number of bytes for the translated body size policy.
use_fixed_height :: proc "contextless" (body_bytes, body_lines: u64) -> bool {
	return body_bytes > AUTO_BODY_BYTES || body_lines > AUTO_BODY_LINES
}

@(private)
page_set :: proc "contextless" (pages, totals: []u64) -> (total: u64, ok: bool) {
	if len(totals) == 0 do return 0, false
	total = totals[0]
	if total < 1 || total > MAX_PAGES || len(pages) != len(totals) || u64(len(pages)) != total {
		return total, false
	}
	seen: [MAX_PAGES + 1]bool
	for page, i in pages {
		if totals[i] != total || page < 1 || page > total || seen[page] {
			return total, false
		}
		seen[page] = true
	}
	return total, true
}

@(private)
rerun_admitted :: proc "contextless" (old, allowed: u64) -> bool {
	return allowed > 0 && old <= (allowed - 1) / 2
}

@(private)
allowance :: proc "contextless" (deadline, limit, spent: u64) -> u64 {
	if spent >= limit do return 0
	return min(deadline, limit - spent)
}
