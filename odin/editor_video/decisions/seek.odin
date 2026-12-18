package editor_video_decisions

import "core:math"

// Convert a quantized track position to milliseconds. Units above the right
// endpoint saturate; the wide product prevents overflow at max(u64).
SEEK_UNITS :: 1_000_000

// The caller supplies the position on the full, unclipped track. Reject
// non-finite inputs before converting to an integer; finite values saturate.
seek_units :: proc(fraction: f64) -> (u32, bool) {
	if math.is_nan(fraction) || math.is_inf(fraction) {return 0, false}
	if fraction <= 0 {return 0, true}
	if fraction >= 1 {return SEEK_UNITS, true}
	return u32(math.floor(fraction * f64(SEEK_UNITS) + 0.5)), true
}

seek_ms :: proc(duration_ms: u64, units: u32) -> u64 {
	clamped := min(units, u32(SEEK_UNITS))
	return u64(u128(duration_ms) * u128(clamped) / SEEK_UNITS)
}
