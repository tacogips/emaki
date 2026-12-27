#+build darwin
package main

// Sample storage and statistics of one measured case. Everything here runs outside timing,
// and any refused allocation fails the run before a number is printed or written.

import "core:math"
import "core:slice"

percentile :: proc(sorted: []f64, q: f64) -> f64 {
	if len(sorted) == 0 {return math.nan_f64()}
	i := int(math.ceil(q * f64(len(sorted)))) - 1
	return sorted[clamp(i, 0, len(sorted) - 1)]
}

// A sorted copy of vals, owned by the caller.
sorted_copy :: proc(vals: []f64, allocator := context.allocator) -> (cp: []f64, ok: bool) {
	out, err := make([]f64, len(vals), allocator)
	if err != nil || len(out) != len(vals) {return nil, false}
	copy(out, vals)
	slice.sort(out)
	return out, true
}

// An empty group is legitimate and has no median (NaN). ok is false only when the copy failed.
median_of :: proc(vals: []f64, allocator := context.allocator) -> (median: f64, ok: bool) {
	if len(vals) == 0 {return math.nan_f64(), true}
	cp := sorted_copy(vals, allocator) or_return
	defer delete(cp, allocator)
	n := len(cp)
	if n % 2 == 1 {return cp[n / 2], true}
	return 0.5 * (cp[n / 2 - 1] + cp[n / 2]), true
}

p95_of :: proc(vals: []f64, allocator := context.allocator) -> (p95: f64, ok: bool) {
	if len(vals) == 0 {return math.nan_f64(), true}
	cp := sorted_copy(vals, allocator) or_return
	defer delete(cp, allocator)
	return percentile(cp, 0.95), true
}

Series :: enum {
	Cpu_A,
	Cpu_B,
	Gpu_A,
	Gpu_B,
	Cpu_Pct,
	Cpu_Pct_AB,
	Cpu_Pct_BA,
	Gpu_Pct,
	Gpu_Pct_AB,
	Gpu_Pct_BA,
}

// Storage of every measured pair, reserved in full before the first sample so that adding one
// never allocates.
Samples :: struct {
	recs:   [dynamic]Pair_Record,
	series: [Series][dynamic]f64,
}

samples_destroy :: proc(s: ^Samples) {
	delete(s.recs)
	for values in s.series {delete(values)}
	s^ = {}
}

samples_init :: proc(s: ^Samples, pairs: int, allocator := context.allocator) -> bool {
	built: Samples
	published := false
	defer if !published {samples_destroy(&built)}
	recs, err := make([dynamic]Pair_Record, 0, pairs, allocator)
	if err != nil {return false}
	built.recs = recs
	for which in Series {
		capacity := pairs
		#partial switch which {
		case .Cpu_Pct_AB, .Cpu_Pct_BA, .Gpu_Pct_AB, .Gpu_Pct_BA:
			capacity = pairs / 2 + 1
		}
		values, serr := make([dynamic]f64, 0, capacity, allocator)
		if serr != nil {return false}
		built.series[which] = values
	}
	s^ = built
	published = true
	return true
}

// samples_add records pair `idx`, measured in `order` ("AB" or "BA").
samples_add :: proc(s: ^Samples, idx: int, order: string, a, b: Sample) -> bool {
	cpu_dp := 100.0 * (b.cpu_ms - a.cpu_ms) / a.cpu_ms
	gpu_dp := 100.0 * (b.gpu_ms - a.gpu_ms) / a.gpu_ms
	ab := order == "AB"
	if _, err := append(&s.recs, Pair_Record{idx = idx, order = order, a = a, b = b, cpu_dp = cpu_dp, gpu_dp = gpu_dp}); err != nil {
		return false
	}
	values := [?]struct {which: Series, value: f64} {
		{.Cpu_A, a.cpu_ms},
		{.Cpu_B, b.cpu_ms},
		{.Gpu_A, a.gpu_ms},
		{.Gpu_B, b.gpu_ms},
		{.Cpu_Pct, cpu_dp},
		{.Gpu_Pct, gpu_dp},
		{.Cpu_Pct_AB if ab else .Cpu_Pct_BA, cpu_dp},
		{.Gpu_Pct_AB if ab else .Gpu_Pct_BA, gpu_dp},
	}
	for v in values {
		if _, err := append(&s.series[v.which], v.value); err != nil {return false}
	}
	return true
}

Statistics :: struct {
	median: [Series]f64,
	p95:    [Series]f64, // of the four timing series only
}

// summarize computes every printed number. A refused scratch copy yields ok = false.
summarize :: proc(s: ^Samples, allocator := context.allocator) -> (result: Statistics, ok: bool) {
	built: Statistics
	for which in Series {
		built.median[which] = median_of(s.series[which][:], allocator) or_return
	}
	for which in ([?]Series{.Cpu_A, .Cpu_B, .Gpu_A, .Gpu_B}) {
		built.p95[which] = p95_of(s.series[which][:], allocator) or_return
	}
	return built, true
}
