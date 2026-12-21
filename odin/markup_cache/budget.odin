package markup_cache

// Pure admission and eviction arithmetic for the ready FIFO. Every function is
// total: an inconsistent input fails closed (reject) and no intermediate can
// overflow because each subtraction is guarded by a prior comparison.

MAX_ENTRIES :: 32
MAX_ENTRY_BYTES :: 8 * 1024 * 1024
MAX_TOTAL_BYTES :: 16 * 1024 * 1024

Limits :: struct {
	count, entry, total: int,
}

PRODUCTION_LIMITS :: Limits {
	count = MAX_ENTRIES,
	entry = MAX_ENTRY_BYTES,
	total = MAX_TOTAL_BYTES,
}

Plan :: struct {
	ok:    bool, // false: reject, queue unchanged
	drops: int, // number of head entries to evict first
}

@(private)
limits_ok :: proc "contextless" (l: Limits) -> bool {
	return l.count > 0 && l.count <= MAX_ENTRIES && l.entry >= 0 && l.entry <= l.total
}

// charges is the FIFO head first. used must equal the exact sum of charges.
// An entry larger than the per-entry limit (or any negative charge) is
// rejected without eviction; otherwise the shortest prefix is dropped that
// leaves room for both the count and the byte budget.
plan_admit :: proc "contextless" (l: Limits, charges: []int, used, charge: int) -> Plan {
	if !limits_ok(l) || charge < 0 || charge > l.entry || used < 0 || used > l.total || len(charges) > l.count {
		return {}
	}
	n := len(charges)
	sum := 0
	for c in charges {
		if c < 0 || c > l.entry || c > used - sum {
			return {} // negative charge or sum exceeding the recorded total
		}
		sum += c
	}
	if sum != used {
		return {}
	}
	bytes := used
	drops := 0
	for n - drops >= l.count || charge > l.total - bytes {
		if drops >= n {
			return {}
		}
		head := charges[drops]
		if head < 0 || head > bytes {
			return {}
		}
		bytes -= head
		drops += 1
	}
	return {ok = true, drops = drops}
}

// Sum of the exact PNG lengths of validated pages; false when it exceeds limit.
@(private)
charge_of :: proc "contextless" (lens: []int, limit: int) -> (sum: int, ok: bool) {
	if limit < 0 {
		return 0, false
	}
	for n in lens {
		if n < 0 || n > limit - sum {
			return 0, false
		}
		sum += n
	}
	return sum, true
}
