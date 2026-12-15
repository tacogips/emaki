// admission.odin: the pure arithmetic and limits behind every watcher decision.
//
// Every function here is a total, allocation free decision over unsigned values. Sums are never
// formed before they are known to fit: `used <= limit && n <= limit - used` replaces
// `used + n <= limit`. Watch.lean states each predicate over the natural numbers and proves the
// fixed-width form equivalent; tests compare production values against the Lean statements.
package emaki_diagram_watch

MAX_PATHS :: 16 // configured library paths
MAX_PATH_BYTES :: 1023 // UTF-8 bytes per path
MAX_FILE_BYTES :: u64(1 << 20) // 1 MiB per file
MAX_TOTAL_BYTES :: u64(4 << 20) // 4 MiB external payload per observation
QUOTA_BYTES :: u64(128 << 20) // all watch-owned allocations
POLL_INTERVAL_NS :: u64(250_000_000) // 250 ms
READ_CHUNK :: 64 << 10 // bytes per read call
MAX_READS_PER_FILE :: 64 // read calls per file per pass: data, short reads, EOF probe, EINTR
MAX_DIAG_BYTES :: 512 // one stored diagnostic, escaped path included

BLOCK_HEADER :: u64(16) // bytes of bookkeeping in front of every quota block
MAX_ALIGN :: u64(4096) // largest supported alignment

// n more units fit under `limit` when `used` are already in use. No sum is formed.
within :: proc "contextless" (used, limit, n: u64) -> bool {
	return used <= limit && n <= limit - used
}

// A signed on-disk size is admitted when it is nonnegative, within the per-file limit and fits the
// aggregate budget next to the `used` bytes of earlier files.
size_admit :: proc "contextless" (size: i64, used, per_file, total: u64) -> bool {
	if size < 0 {return false}
	n := u64(size)
	return n <= per_file && within(used, total, n)
}

// Checked successor: exact below the maximum, refused at the maximum.
succ :: proc "contextless" (x: u64) -> (u64, bool) {
	if x == max(u64) {return x, false}
	return x + 1, true
}

// A poll is due when at least `interval` has elapsed. Backward samples are never due.
// Equivalent to last + interval <= now over the integers, without wrapping.
elapsed_due :: proc "contextless" (last, now, interval: u64) -> bool {
	return now >= last && now - last >= interval
}

// The charge for one allocation of `size` bytes aligned to `align`: padding (the larger of the
// supported alignment and the block header) plus the payload. Both additions are checked, the
// result must be a representable allocator length, and alignment must be a positive power of
// two up to MAX_ALIGN. pad <= BLOCK_HEADER + (align - 1) always holds.
charge_for :: proc "contextless" (size: int, align: int) -> (charged: u64, pad: u64, ok: bool) {
	if size < 0 || align <= 0 {return 0, 0, false}
	a := u64(align)
	if a > MAX_ALIGN || a & (a - 1) != 0 {return 0, 0, false}
	p := a
	if p < BLOCK_HEADER {p = BLOCK_HEADER}
	s := u64(size)
	if !within(p, u64(max(int)), s) {return 0, 0, false}
	return p + s, p, true
}
