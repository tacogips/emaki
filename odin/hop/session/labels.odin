// Package emaki_hop_session is the value part of Hop: target enumeration over scalar text,
// bounded prefix-free labels and the typed session reducer. It draws nothing and imports no
// window, GPU or text package. odin/hop re-exports these names and adds the controller and
// label overlay.
//
// Ownership: the caller owns a stable, never-copied Session and supplies its allocator at
// init. All persistent storage is owned by the session (copied keys, ranked targets, one
// contiguous rune buffer of n*d label digits). Borrowed views (session_suffix,
// session_target) expire on the next start, feed, cancel or destroy. Documents are only
// borrowed during a call.
//
// Integer widths: byte offsets, rows and scalar ordinals are `uint` (64-bit, as in
// odin/document). Target counts are <= MAX_TARGETS (4096) and label depth <= 12,
// so every product used here (n*d, k^d <= 4096*4096) is far below max(int); the
// checks in label_layout make that explicit and return .Overflow otherwise.
package emaki_hop_session

import "base:runtime"
import "core:slice"
import "core:unicode/utf8"

MAX_TARGETS :: 4096
MAX_KEYS :: 4096
DEFAULT_KEYS :: "asdghklqwertyuiopzxcvbnmfj"
MAX_DEPTH :: 12 // ceil(log2(4096)): the depth at the smallest allowed radix

Error :: enum u8 {
	None,
	Bad_Config, // invalid key alphabet
	Bad_Input, // nil or uninitialized owner, unusable document
	Not_Ready,
	Allocation,
	Overflow,
	Geometry, // the view could not supply usable geometry
	Overlay, // overlay text or GPU failure
}

// True for a Unicode scalar value (not a surrogate, within range).
valid_scalar :: proc(r: rune) -> bool {
	return r >= 0 && r <= 0x10FFFF && !(r >= 0xD800 && r <= 0xDFFF)
}

// Validates a key alphabet. Requires strictly valid UTF-8, at least two scalars
// and no scalar repeated anywhere (including keys beyond the radix limit).
// `scratch` is used for a temporary sorted copy. Returns .Bad_Config for an
// invalid alphabet and .Allocation when the temporary copy cannot be made.
keys_validate :: proc(keys: string, scratch: runtime.Allocator) -> (count: int, err: Error) {
	if len(keys) == 0 {
		return 0, .Bad_Config
	}
	i := 0
	n := 0
	for i < len(keys) {
		r, w := utf8.decode_rune_in_string(keys[i:])
		if r == utf8.RUNE_ERROR && w <= 1 {
			return 0, .Bad_Config
		}
		i += w
		n += 1
	}
	if n < 2 {
		return 0, .Bad_Config
	}
	all, aerr := make([]rune, n, scratch)
	if aerr != nil {
		return 0, .Allocation
	}
	defer delete(all, scratch)
	i = 0
	j := 0
	for i < len(keys) {
		r, w := utf8.decode_rune_in_string(keys[i:])
		all[j] = r
		j += 1
		i += w
	}
	slice.sort(all)
	for x in 1 ..< n {
		if all[x] == all[x - 1] {
			return 0, .Bad_Config
		}
	}
	return n, .None
}

// Least d >= 1 with k^d >= n (n >= 1), by repeated division of n-1. Returns 0 for
// n == 0 (no labels) and for a radix below two.
label_depth :: proc(n, k: uint) -> uint {
	if n == 0 || k < 2 {
		return 0
	}
	d := uint(1)
	m := n - 1
	for m >= k {
		m /= k
		d += 1
	}
	return d
}

// k^e for the small exponents used here. Callers guarantee k^e <= k^d with
// k^(d-1) < n <= MAX_TARGETS, so the result is below MAX_TARGETS * MAX_KEYS.
label_pow :: proc(k, e: uint) -> uint {
	p := uint(1)
	for _ in 0 ..< e {
		p *= k
	}
	return p
}

// Writes the d-digit base-k code of `rank` into `out` (len(out) == d), most
// significant digit first, padded with digit zero. `keys` are the k digits.
label_encode :: proc(out: []rune, keys: []rune, rank: uint) {
	k := uint(len(keys))
	if k == 0 {
		for j in 0 ..< len(out) {
			out[j] = 0
		}
		return
	}
	r := rank
	for j := len(out) - 1; j >= 0; j -= 1 {
		out[j] = keys[r % k]
		r /= k
	}
}

// Label assignment policy. Bounded is the fixed-depth contract of design.md.
// Rust reproduces the historical expand-the-last-leaf assignment exactly. It takes
// any validated alphabet of two or more scalars, capped at MAX_KEYS. rust_layout
// bounds label storage with checked arithmetic.
Label_Policy :: enum u8 {
	Bounded,
	Rust,
}

// Checked layout of the historical Rust labels for n targets over radix k.
// b = k-1, D = max(1, ceil((n-1)/b)), L = (D-1)b. Rank r < L is floor(r/b)
// copies of the last key then key r mod b. Rank L <= r < n is D-1 copies then
// key r-L. total = b*D*(D-1)/2 + (n-L)*D <= n*D.
rust_layout :: proc(n, k: uint) -> (depth, lead, total: uint, err: Error) {
	if n > MAX_TARGETS || k < 2 || k > MAX_KEYS {
		return 0, 0, 0, .Overflow
	}
	if n == 0 {
		return 0, 0, 0, .None
	}
	b := k - 1
	depth = max(uint(1), (n - 1 + b - 1) / b)
	lead = (depth - 1) * b
	total = b * (depth * (depth - 1) / 2) + (n - lead) * depth
	if depth > MAX_TARGETS || total > n * depth {
		return 0, 0, 0, .Overflow
	}
	return depth, lead, total, .None
}

// Number of digits in the Rust code of `rank` (rank < n).
rust_code_len :: proc(rank, depth, lead, b: uint) -> uint {
	if rank < lead {
		return rank / b + 1
	}
	return depth
}

// Writes the Rust code of `rank` into out (len(out) == rust_code_len).
rust_encode :: proc(out: []rune, keys: []rune, rank, lead: uint) {
	b := uint(len(keys)) - 1
	z := keys[b]
	for j in 0 ..< len(out) - 1 {
		out[j] = z
	}
	if rank < lead {
		out[len(out) - 1] = keys[rank % b]
	} else {
		out[len(out) - 1] = keys[rank - lead]
	}
}

// Checked layout of n labels: depth and total rune count.
label_layout :: proc(n, k: uint) -> (depth, total: uint, err: Error) {
	if n > MAX_TARGETS || k < 2 || k > MAX_KEYS {
		return 0, 0, .Overflow
	}
	depth = label_depth(n, k)
	if depth > MAX_DEPTH {
		return 0, 0, .Overflow
	}
	total = n * depth
	return depth, total, .None
}
