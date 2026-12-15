package emaki_strip_layout

// Weighted pane stacks, divider drags, weight joins and ID-keyed transition
// sets. All procedures use caller-owned scratch and never allocate.

// Stack_Work is scratch for the height solver. Every slice must be at least
// as long as the stack being solved. `Layout` preallocates one at the longest
// stack length K (layout_stack_work).
Stack_Work :: struct {
	keys:   []u64,
	idx:    []int,
	tmp:    []int,
	norm:   []f64,
	height: []f64,
}

// radix_order fills idx[:n] with 0..n-1 ordered ascending by keys[i], stable,
// using eight fixed 8-bit passes. idx and tmp must have length >= n.
@(private)
radix_order :: proc "contextless" (keys: []u64, idx, tmp: []int, n: int) {
	for i in 0 ..< n {
		idx[i] = i
	}
	src := idx
	dst := tmp
	for pass in 0 ..< 8 {
		shift := u64(pass * 8)
		counts: [256]int
		for i in 0 ..< n {
			counts[(keys[src[i]] >> shift) & 0xff] += 1
		}
		sum := 0
		for b in 0 ..< 256 {
			c := counts[b]
			counts[b] = sum
			sum += c
		}
		for i in 0 ..< n {
			d := (keys[src[i]] >> shift) & 0xff
			dst[counts[d]] = src[i]
			counts[d] += 1
		}
		src, dst = dst, src
	}
	// Eight swaps leave the result in idx again.
}

@(private)
work_fits :: proc "contextless" (w: Stack_Work, n: int) -> bool {
	return len(w.keys) >= n && len(w.idx) >= n && len(w.tmp) >= n && len(w.norm) >= n && len(w.height) >= n
}

// stack_heights solves the pane heights of one stack of n = len(weights)
// panes in vertical space `h` (already excluding the 24 px header):
//
//   available A = max(0, h - 4 (n - 1))
//   A < 80 n:   equal shares of A
//   otherwise:  heights max(80, lambda * max(0, w_i)) summing to A; all equal
//               shares when every weight is nonpositive.
//
// Weights are normalized by the largest weight, then the positive ones are
// radix-ordered descending and the unclamped leading group is grown while its
// next member keeps at least 80. Linear in n. `out` needs length >= n.
stack_heights :: proc(weights: []f64, h: f64, out: []f64, work: Stack_Work) -> Status {
	n := len(weights)
	if n == 0 {
		return .Ok
	}
	if len(out) < n || !work_fits(work, n) {
		return .Insufficient_Capacity
	}
	if !writable_disjoint(weights, out[:n], work, n, false) {
		return .Invalid_Input
	}
	return stack_heights_checked(weights, h, out, work)
}

// byte_overlap reports whether two slices share any byte.
@(private)
byte_overlap :: proc "contextless" (a_ptr: rawptr, a_len: int, b_ptr: rawptr, b_len: int) -> bool {
	if a_len == 0 || b_len == 0 {
		return false
	}
	a0, b0 := uintptr(a_ptr), uintptr(b_ptr)
	return a0 < b0 + uintptr(b_len) && b0 < a0 + uintptr(a_len)
}

@(private)
slices_overlap :: proc "contextless" (a: []$A, b: []$B) -> bool {
	return byte_overlap(raw_data(a), len(a) * size_of(A), raw_data(b), len(b) * size_of(B))
}

// writable_disjoint checks that the first n elements of every writable slice
// (`out`, the scratch, and with `skip_height` false also work.height) are
// pairwise disjoint and disjoint from the read-only `weights`.
@(private)
writable_disjoint :: proc "contextless" (weights, out: []f64, w: Stack_Work, n: int, skip_height: bool) -> bool {
	keys, idx, tmp, norm := w.keys[:n], w.idx[:n], w.tmp[:n], w.norm[:n]
	height := w.height[:n]
	if slices_overlap(weights, out) ||
	   slices_overlap(weights, keys) ||
	   slices_overlap(weights, idx) ||
	   slices_overlap(weights, tmp) ||
	   slices_overlap(weights, norm) ||
	   slices_overlap(out, keys) ||
	   slices_overlap(out, idx) ||
	   slices_overlap(out, tmp) ||
	   slices_overlap(out, norm) ||
	   slices_overlap(keys, idx) ||
	   slices_overlap(keys, tmp) ||
	   slices_overlap(keys, norm) ||
	   slices_overlap(idx, tmp) ||
	   slices_overlap(idx, norm) ||
	   slices_overlap(tmp, norm) {
		return false
	}
	if !skip_height {
		if slices_overlap(weights, height) ||
		   slices_overlap(out, height) ||
		   slices_overlap(keys, height) ||
		   slices_overlap(idx, height) ||
		   slices_overlap(tmp, height) ||
		   slices_overlap(norm, height) {
			return false
		}
	}
	return true
}

@(private)
stack_heights_checked :: proc(weights: []f64, h: f64, out: []f64, work: Stack_Work) -> Status {
	n := len(weights)
	if !is_finite(h) {
		return .Invalid_Input
	}
	wmax := 0.0
	for w in weights {
		if !is_finite(w) {
			return .Invalid_Input
		}
		if w > wmax {
			wmax = w
		}
	}
	avail := max(0.0, h - DIVIDER_H * f64(n - 1))
	if !is_finite(avail) {
		return .Unrepresentable
	}
	nf := f64(n)
	if avail < MIN_PANE_H * nf || wmax <= 0 {
		eq := avail / nf
		for i in 0 ..< n {
			out[i] = eq
		}
		return .Ok
	}
	for i in 0 ..< n {
		v := weights[i]
		if v > 0 {
			v = v / wmax
		} else {
			v = 0
		}
		work.norm[i] = v
		work.keys[i] = ~transmute(u64)v // descending for nonnegative floats
	}
	radix_order(work.keys, work.idx, work.tmp, n)
	k := 1
	sum := work.norm[work.idx[0]]
	for k < n {
		w := work.norm[work.idx[k]]
		if !(w > 0) {
			break
		}
		room := avail - MIN_PANE_H * f64(n - k)
		// Adding pane k keeps it at or above 80 iff room * w >= 80 * sum.
		if room * w >= MIN_PANE_H * sum {
			sum += w
			k += 1
		} else {
			break
		}
	}
	r := avail - MIN_PANE_H * f64(n - k)
	for i in 0 ..< n {
		out[i] = MIN_PANE_H
	}
	for j in 0 ..< k {
		id := work.idx[j]
		out[id] = r * (work.norm[id] / sum)
	}
	return .Ok
}

// drag_divider moves divider k (between panes k and k+1) by dy using the
// current resolved heights. `out` (length >= n) receives the new weights; all
// but the pair are copied unchanged. Unchanged weights are returned when
// n < 2, k >= n - 1 or the pair height is below 160.
drag_divider :: proc(weights: []f64, k: int, dy, h: f64, out: []f64, work: Stack_Work) -> Status {
	n := len(weights)
	if len(out) < n {
		return .Insufficient_Capacity
	}
	if k < 0 || !is_finite(dy) || !is_finite(h) {
		return .Invalid_Input
	}
	for w in weights {
		if !is_finite(w) {
			return .Invalid_Input
		}
	}
	if n >= 2 && k < n - 1 {
		if !work_fits(work, n) {
			return .Insufficient_Capacity
		}
		if !writable_disjoint(weights, out[:n], work, n, false) {
			return .Invalid_Input
		}
		if st := stack_heights_checked(weights, h, work.height, work); st != .Ok {
			return st
		}
		hk := work.height[k]
		hn := work.height[k + 1]
		t := hk + hn
		if t >= 2 * MIN_PANE_H {
			first := clamp(hk + dy, MIN_PANE_H, t - MIN_PANE_H)
			// Pair sum and ratio are formed so neither overflows.
			b2 := weights[k] * 0.5 + weights[k + 1] * 0.5
			f2 := b2 * (first / t)
			a := f2 * 2
			b := (b2 - f2) * 2
			if !is_finite(a) || !is_finite(b) {
				return .Unrepresentable
			}
			copy(out[:n], weights)
			out[k] = a
			out[k + 1] = b
			return .Ok
		}
	}
	copy(out[:n], weights)
	return .Ok
}

// join_weight is the arithmetic mean of the destination weights, or 1 when
// the list is empty. Overflow falls back to a convex running mean.
join_weight :: proc(weights: []f64) -> (w: f64, status: Status) {
	n := len(weights)
	if n == 0 {
		return 1, .Ok
	}
	sum := 0.0
	for v in weights {
		if !is_finite(v) {
			return 0, .Invalid_Input
		}
		sum += v
	}
	if is_finite(sum) {
		return sum / f64(n), .Ok
	}
	m := 0.0
	for v, i in weights {
		c := f64(i + 1)
		m = m * (f64(i) / c) + v / c
	}
	return m, .Ok
}

// transition_set returns the ascending-ID intersection of `prev` and `next`
// whose rectangles differ, each carrying its own from and to. Both inputs
// must be strictly ascending by ID (duplicates and disorder are Invalid_Input;
// `frame` accepts any pane order and sorts internally). Returns the count
// written to `out`.
transition_set :: proc(prev, next: []Id_Rect, out: []Transition) -> (count: int, status: Status) {
	for i in 0 ..< len(prev) {
		if i > 0 && prev[i - 1].id >= prev[i].id {
			return 0, .Invalid_Input
		}
		if !rect_valid(prev[i].rect) {
			return 0, .Invalid_Input
		}
	}
	for i in 0 ..< len(next) {
		if i > 0 && next[i - 1].id >= next[i].id {
			return 0, .Invalid_Input
		}
		if !rect_valid(next[i].rect) {
			return 0, .Invalid_Input
		}
	}
	i, j := 0, 0
	for i < len(prev) && j < len(next) {
		a := prev[i]
		b := next[j]
		if a.id < b.id {
			i += 1
		} else if a.id > b.id {
			j += 1
		} else {
			if !rect_equal(a.rect, b.rect) {
				if count >= len(out) {
					return 0, .Insufficient_Capacity
				}
				out[count] = Transition{id = a.id, from = a.rect, to = b.rect}
				count += 1
			}
			i += 1
			j += 1
		}
	}
	return count, .Ok
}
