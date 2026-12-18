package rich_layout

// Portable range arithmetic, checked conversions, work budgets and diagnostic
// records for bounded long-paragraph layout. Mirrors the executable contract in
// odin/rich_layout/long_text/proofs/LongText.lean without platform imports.

import "core:math"

LONG_MAX_TEXT_BYTES :: uint(1 << 24) // 16,777,216 prepared UTF-8 bytes
LONG_REQUEST_MAX_BYTES :: uint(16_384)
LONG_REQUEST_MAX_UNITS :: uint(16_384)
LONG_TARGET_PAYLOAD_BYTES :: uint(4_096) // adaptive step inside 8 KiB target / 16 KiB ceiling
LONG_SUGGEST_WINDOW_BYTES :: uint(1_024) // measured CPU minimum for CoreText suggest
LONG_HALO_INITIAL :: uint(64)            // starts within "up to 256 bytes", verified at 256 -> 1024 -> 4096

LONG_HALO_STAGES :: [3]uint{256, 1024, 4096}

LONG_MAX_GLYPHS_PER_REQUEST :: 65_536
LONG_MAX_RETAINED_FACES :: 256
LONG_MAX_DECODED_CORES :: 128
LONG_MAX_RETAINED_GLYPHS :: 262_144
LONG_MAX_RETAINED_POSITIONS :: 524_288
LONG_MAX_MATERIALIZED_ROWS :: 4_096
LONG_MAX_REQUESTS_PER_BATCH :: 8
LONG_MAX_PROBES_PER_SEAM :: 6

// Exact byte/UTF-16 pair in one coordinate system (LongText.Offset).
Long_Offset :: struct {
	bytes: uint,
	units: uint,
}

// Recorded cut decision for independent verification against Lean vectors.
Long_Cut_Decision :: struct {
	start:          uint,
	limit:          uint,
	end:            uint,
	cap:            uint,
	halo_left:      uint,
	halo_right:     uint,
	source_from:    uint,
	source_to:      uint,
	prepared_bytes: uint,
	prepared_units: uint,
}

// Fault injection mode for testing atomicity, native errors and cancellation.
Long_Fault_Kind :: enum u8 {
	None,
	Native_At_Request,
	Cancel_Before_Swap,
	Fail_Second_Pass,
}

// Optional long-text tuning and instrumentation. The zero value selects all
// production limits with instrumentation and fault injection disabled.
Long_Text_Config :: struct {
	force_long:         bool, // force long path even below ordinary threshold
	max_request_bytes:  uint, // 0 => LONG_REQUEST_MAX_BYTES
	max_request_units:  uint, // 0 => LONG_REQUEST_MAX_UNITS
	target_payload:     uint, // 0 => LONG_TARGET_PAYLOAD_BYTES
	halo_override:      uint, // 0 => default halo stages (256 -> 1024 -> 4096)
	max_decoded_cores:  int,  // 0 => LONG_MAX_DECODED_CORES
	max_retained_glyphs: int, // 0 => LONG_MAX_RETAINED_GLYPHS
	max_retained_pos:   int,  // 0 => LONG_MAX_RETAINED_POSITIONS
	max_mat_rows:       int,  // 0 => LONG_MAX_MATERIALIZED_ROWS
	single_core_page:   int,  // >0 => materialize only core (single_core_page - 1) for Quint replay
	record_cuts:        bool, // capture Long_Cut_Decision entries in workspace diagnostics
	fault:              Long_Fault_Kind,
	fault_at:           u64, // 1-based request ordinal for Native_At_Request
}

// Measured telemetry and error detail from the most recent long-text build.
Long_Text_Stats :: struct {
	long_segments:       u64,
	cold_index_builds:   u64,
	warm_index_hits:     u64,
	shaping_requests:    u64,
	seam_probes:         u64,
	max_request_bytes:   uint,
	max_request_units:   uint,
	decoded_cores:       int,
	retained_glyphs:     int,
	retained_positions:  int,
	materialized_rows:   int,
	peak_cf_live:        u64,
	oversized_range:     R,
	resident_lo:         uint, // prepared bytes of resident start (for replay / telemetry)
	resident_hi:         uint, // prepared bytes of resident end
	resident_unit_lo:    uint,
	resident_unit_hi:    uint,
	resident_page:       int,
}

// Resolved effective limits from a Long_Text_Config.
@(private)
Long_Limits :: struct {
	max_request_bytes:   uint,
	max_request_units:   uint,
	target_payload:      uint,
	max_decoded_cores:   int,
	max_retained_glyphs: int,
	max_retained_pos:    int,
	max_mat_rows:        int,
}

@(private)
resolve_long_limits :: proc(cfg: Long_Text_Config) -> Long_Limits {
	req_bytes := cfg.max_request_bytes if cfg.max_request_bytes > 0 else LONG_REQUEST_MAX_BYTES
	req_units := cfg.max_request_units if cfg.max_request_units > 0 else LONG_REQUEST_MAX_UNITS
	target := cfg.target_payload if cfg.target_payload > 0 else LONG_TARGET_PAYLOAD_BYTES
	if target > req_bytes {
		target = req_bytes
	}
	return Long_Limits {
		max_request_bytes   = req_bytes,
		max_request_units   = req_units,
		target_payload      = target,
		max_decoded_cores   = cfg.max_decoded_cores if cfg.max_decoded_cores > 0 else LONG_MAX_DECODED_CORES,
		max_retained_glyphs = cfg.max_retained_glyphs if cfg.max_retained_glyphs > 0 else LONG_MAX_RETAINED_GLYPHS,
		max_retained_pos    = cfg.max_retained_pos if cfg.max_retained_pos > 0 else LONG_MAX_RETAINED_POSITIONS,
		max_mat_rows        = cfg.max_mat_rows if cfg.max_mat_rows > 0 else LONG_MAX_MATERIALIZED_ROWS,
	}
}

@(private)
effective_scroll_y :: proc(inputs: Inputs) -> f64 {
	if inputs.has_scroll_y64 {
		return inputs.scroll_y_f64
	}
	return f64(inputs.scroll_y)
}

@(private)
finite64 :: proc(x: f64) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

@(private)
add_checked_u64 :: proc(a, b: u64) -> (u64, bool) {
	if b > max(u64) - a {
		return 0, false
	}
	return a + b, true
}

@(private)
mul_checked_u64 :: proc(a, b: u64) -> (u64, bool) {
	if a != 0 && b > max(u64) / a {
		return 0, false
	}
	return a * b, true
}

@(private)
to_int_checked :: proc(v: uint) -> (int, bool) {
	if v > uint(max(int)) {
		return 0, false
	}
	return int(v), true
}

// ---------------------------------------------------------------------------
// Verified contract functions (LongText.lean)

// long_text_snap mirrors LongText.snap on sorted ascending allowed prefixes
// (with 0 sentinel): greatest x in stops with x <= limit, or 0 if none.
long_text_snap :: proc(limit: uint, stops: []uint) -> uint {
	if len(stops) == 0 {
		return 0
	}
	idx := count_le(stops, limit)
	if idx == 0 {
		return 0
	}
	return stops[idx - 1]
}

// long_text_finish mirrors LongText.finish: snap(min(last, start + cap), stops).
long_text_finish :: proc(stops: []uint, cap, start, last: uint) -> uint {
	sum, ok := add_checked(start, cap)
	limit := last
	if ok && sum < last {
		limit = sum
	}
	return long_text_snap(limit, stops)
}

// long_text_windows mirrors LongText.windows: partitions [start, total) into
// consecutive half-open spans of length <= cap whose endpoints lie in `stops`.
// Returns (.Oversized_Cluster, start) when no admitted successor fits in cap.
long_text_windows :: proc(
	stops: []uint,
	cap, total, start: uint,
	a: A,
) -> (
	spans: []R,
	fail_at: uint,
	err: Error,
) {
	if start > total {
		return nil, start, .Invalid_Data
	}
	if start == total {
		return nil, 0, .None
	}
	if cap == 0 {
		return nil, start, .Oversized_Cluster
	}
	out, merr := make([dynamic]R, 0, 16, a)
	if merr != nil {
		return nil, 0, .Out_Of_Memory
	}
	defer delete(out)

	cur := start
	for cur < total {
		next := long_text_finish(stops, cap, cur, total)
		if !(cur < next && next <= total) {
			return nil, cur, .Oversized_Cluster
		}
		if !push(&out, R{cur, next}) {
			return nil, 0, .Out_Of_Memory
		}
		cur = next
	}
	exact, ok := exact_copy(out[:], a)
	if !ok {
		return nil, 0, .Out_Of_Memory
	}
	return exact, 0, .None
}

// long_text_relative mirrors LongText.relative with checked subtraction.
long_text_relative :: proc(base, p: Long_Offset) -> (Long_Offset, bool) {
	if p.bytes < base.bytes || p.units < base.units {
		return {}, false
	}
	return Long_Offset{p.bytes - base.bytes, p.units - base.units}, true
}

// long_text_absolute mirrors LongText.absolute with checked addition.
long_text_absolute :: proc(base, p: Long_Offset) -> (Long_Offset, bool) {
	b, bok := add_checked(base.bytes, p.bytes)
	u, uok := add_checked(base.units, p.units)
	if !bok || !uok {
		return {}, false
	}
	return Long_Offset{b, u}, true
}

// long_text_unique_projection_valid verifies the strictly co-ordered premise of
// LongText.uniqueProjection across paired prefix tables.
long_text_unique_projection_valid :: proc(bytes, units: []uint) -> bool {
	if len(bytes) != len(units) || len(bytes) == 0 {
		return false
	}
	if bytes[0] != 0 || units[0] != 0 {
		return false
	}
	for i in 1 ..< len(bytes) {
		if !(bytes[i] > bytes[i - 1] && units[i] > units[i - 1]) {
			return false
		}
	}
	return true
}
