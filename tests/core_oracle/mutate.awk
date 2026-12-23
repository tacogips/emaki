# Applies one deliberate fault to a passing hop or decor stream.
# usage: awk -v mutation=NAME -f mutate.awk rows
# swap-as, byte-position apply to hop. byte-endpoint, opacity-ceil apply to decor.
# omit applies to both.
BEGIN { FS = OFS = "\t" }

function swapped(code) { return code == 97 ? 115 : code == 115 ? 97 : code }

function join(a, n,    i, s) {
	s = a[1]
	for (i = 2; i <= n; i++) s = s " " a[i]
	return s
}

# Swaps the scalars of `count` (position length scalar...) groups from field j.
function swap_pairs(a, count, j,    k, m, size) {
	for (k = 0; k < count; k++) {
		size = a[j + 1]
		for (m = 0; m < size; m++) a[j + 2 + m] = swapped(a[j + 2 + m])
		j += 2 + size
	}
	return j
}

# Byte offset of scalar offset s in the text after the edit [f, t).
function byte_of(s, f, t,    width, edited, n, k, at) {
	split("1 3 4 1 1 3 1 1", width, " ")
	for (k = 1; k <= f; k++) edited[++n] = width[k]
	edited[++n] = 3
	for (k = t + 1; k <= 8; k++) edited[++n] = width[k]
	for (k = 1; k <= s; k++) at += edited[k]
	return at + 0
}

mutation == "omit" && NR == 120 { next }

mutation == "swap-as" {
	n = split($1, a, " ")
	j = swap_pairs(a, a[1], 2)
	for (m = 1; m <= a[j]; m++) a[j + m] = swapped(a[j + m])
	$1 = join(a, n)
	n = split($2, b, " ")
	if (b[1] == 0) {
		swap_pairs(b, b[2], 3)
		$2 = join(b, n)
	}
}

mutation == "byte-position" && NR == 1 {
	n = split($1, a, " ")
	if (a[2] == 2) a[2] = 4
	$1 = join(a, n)
}

mutation == "byte-endpoint" && !done {
	split($1, a, " ")
	n = split($2, b, " ")
	if (b[1] == 1) {
		for (k = 2; k <= 3 && !done; k++) {
			at = byte_of(b[k], a[1], a[2])
			if (at != b[k]) {
				b[k] = at
				done = 1
			}
		}
		if (done) $2 = join(b, n)
	}
}

mutation == "opacity-ceil" && !done {
	split($1, a, " ")
	if ((a[6] * a[7]) % 1000 != 0) {
		n = split($2, b, " ")
		b[n] += 1
		$2 = join(b, n)
		done = 1
	}
}

{ print }
