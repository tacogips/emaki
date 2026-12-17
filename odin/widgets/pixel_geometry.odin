package widgets

// Convert an exact 1/64-point edge to the first pixel whose center is on
// or beyond it. Inputs must satisfy the layout contract: |tick| <= 2^23,
// scale is 1 or 2, and extent is in 1..16384.
@(private)
edge_to_pixel :: proc(tick: i64, scale, extent: int) -> int {
	// ceil((scale*tick - 32)/64) = floor((scale*tick + 31)/64).
	// Arithmetic right shift implements floor division for negative values.
	edge := (i64(scale)*tick + 31) >> 6
	return int(clamp(edge, 0, i64(extent)))
}
