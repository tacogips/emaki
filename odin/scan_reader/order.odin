package scan_reader

// order.odin: pure, allocation-free decisions of the scans directory reader. Every
// procedure here has a counterpart in proofs/Verified.lean with the same case analysis, and
// the Odin tests recompute the Lean oracle rows with these production procedures.
//
// Paths are byte strings. Nothing here normalizes, decodes, folds or localizes a name.

import pi "../page_images"

MAX_PAGES :: pi.MAX_PAGES
MAX_PATH_BYTES :: pi.MAX_PATH_BYTES
MAX_PATHS_TOTAL :: pi.MAX_PATHS_TOTAL
MAX_JSON_BYTES :: pi.MAX_JSON_BYTES

// The suffix that replaces the last extension of an image name.
SIDECAR_SUFFIX :: ".ocr.json"

// Byte index of the last dot that starts a nonempty extension, or -1. A leading dot and a
// trailing dot never start an extension, matching Path::extension.
last_dot :: proc "contextless" (name: string) -> int {
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			if i + 1 >= len(name) {
				return -1
			}
			return i
		}
	}
	return -1
}

@(private)
ascii_lower :: #force_inline proc "contextless" (b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' {
		return b + ('a' - 'A')
	}
	return b
}

@(private)
equals_fold :: proc "contextless" (s: string, lower: string) -> bool {
	if len(s) != len(lower) {
		return false
	}
	for i in 0 ..< len(s) {
		if ascii_lower(s[i]) != lower[i] {
			return false
		}
	}
	return true
}

// True when the final extension is png, jpg, jpeg or webp with ASCII case folding.
is_image_name :: proc "contextless" (name: string) -> bool {
	d := last_dot(name)
	if d < 0 {
		return false
	}
	ext := name[d + 1:]
	return equals_fold(ext, "png") || equals_fold(ext, "jpg") || equals_fold(ext, "jpeg") || equals_fold(ext, "webp")
}

// Length of the stem that the sidecar name keeps: everything before the last extension.
// A name without an extension keeps all of its bytes.
stem_len :: proc "contextless" (name: string) -> int {
	d := last_dot(name)
	if d < 0 {
		return len(name)
	}
	return d
}

// Byte length of the joined child path, or ok = false when it exceeds the bound. The
// separator is omitted after a directory that already ends in one. All sums are widened.
joined_len :: proc "contextless" (dir_len: int, dir_ends_slash: bool, name_len: int) -> (n: int, ok: bool) {
	sep := u64(0) if dir_ends_slash else u64(1)
	total := u64(dir_len) + sep + u64(name_len)
	if total > MAX_PATH_BYTES {
		return 0, false
	}
	return int(total), true
}

// Length of the sidecar path for an image path whose final component has the given
// stem length. `image_len` is the whole joined length and `name_len` the final component.
sidecar_len :: proc "contextless" (image_len, name_len, stem: int) -> (n: int, ok: bool) {
	total := u64(image_len) - u64(name_len) + u64(stem) + u64(len(SIDECAR_SUFFIX))
	if total > MAX_PATH_BYTES {
		return 0, false
	}
	return int(total), true
}

// Admission of one more candidate: count, per-path and total bytes, all widened.
admit :: proc "contextless" (count: int, total_bytes: u64, path_len: int) -> bool {
	if count < 0 || count >= MAX_PAGES {
		return false
	}
	if path_len <= 0 || path_len > MAX_PATH_BYTES {
		return false
	}
	return total_bytes <= MAX_PATHS_TOTAL && u64(path_len) <= MAX_PATHS_TOTAL - total_bytes
}

// Rank of a path in a set: the number of members strictly smaller by raw bytes.
rank :: proc "contextless" (paths: []string, p: string) -> int {
	n := 0
	for q in paths {
		if q < p {
			n += 1
		}
	}
	return n
}

// Strict raw-byte order used for the sort. No numeric, locale or case folding.
path_less :: proc(a, b: string) -> bool {
	return a < b
}
