#+test
package markup_view

import "core:testing"

@(test)
report_table_shares_by_need :: proc(t: ^testing.T) {
	natural := [3]i64{7969, 6258, 5974}
	least := [3]i64{6376, 3812, 3418}
	for c in ([5]struct{width: i64, want: [3]i64}{
		{16220, {6376, 4922, 4922}}, {13660, {6376, 3812, 3472}},
		{13606, {6376, 3812, 3418}}, {13605, {6375, 3812, 3418}}, {13596, {6366, 3812, 3418}},
	}) {
		out: [3]i64
		testing.expect(t, share_columns(natural[:], c.width, out[:], least[:]))
		testing.expect_value(t, out, c.want)
	}
}

@(test)
one_long_word_breaks_alone :: proc(t: ^testing.T) {
	natural := [3]i64{40000, 3000, 3000}
	out: [3]i64
	testing.expect(t, share_columns(natural[:], 10000, out[:], natural[:]))
	testing.expect_value(t, out, [3]i64{4000, 3000, 3000})
}

// Increment one column at a time, independently of the cap search.
direct_fill :: proc(natural, least: [3]i64, n: int, pane: i64) -> [3]i64 {
	out, limit := least, natural
	total: i64
	for i in 0 ..< n {
		out[i] = min(out[i], limit[i])
		total += out[i]
	}
	if total > pane {limit, out, total = out, {}, 0}
	for total < pane {
		lowest := -1
		for i in 0 ..< n {
			if out[i] < limit[i] && (lowest < 0 || out[i] < out[lowest]) {lowest = i}
		}
		if lowest < 0 {break}
		out[lowest] += 1
		total += 1
	}
	return out
}

@(test)
small_tables_follow_the_rule :: proc(t: ^testing.T) {
	cases := 1
	for n in 1 ..= 3 {
		cases *= 30
		for code in 0 ..< cases {
			natural, least, previous: [3]i64
			value := code
			total, minimum: i64
			for i in 0 ..< n {
				natural[i], least[i] = i64(value % 6), i64(value / 6 % 5)
				total += natural[i]
				minimum += min(natural[i], least[i])
				value /= 30
			}
			for pane in i64(0) ..= total + 1 {
				out, legacy: [3]i64
				want := direct_fill(natural, least, n, pane)
				if !testing.expectf(t, share_units(natural[:n], pane, out[:n], least[:n]) && out == want,
					"natural %v least %v pane %v got %v expected %v", natural, least, pane, out, want) {return}
				sum: i64
				for got, i in out[:n] {
					if !testing.expect(t, got >= previous[i] && got <= natural[i]) {return}
					if pane >= minimum && !testing.expect(t, got >= min(natural[i], least[i])) {return}
					sum += got
				}
				if !testing.expect(t, sum == min(pane, total)) {return}
				if !testing.expect(t, share_units(natural[:n], pane, legacy[:n]) &&
					legacy == direct_fill(natural, {}, n, pane)) {return}
				previous = out
			}
		}
	}
}

@(test)
refused_at_the_same_width :: proc(t: ^testing.T) {
	values := [6]i64{0, 500, 1535, 1536, 1537, 4000}
	floors := [3]i64{0, 800, 3000}
	cases := 1
	for n in 1 ..= 3 {
		cases *= len(values) * len(floors)
		for code in 0 ..< cases {
			natural, least, out: [3]i64
			value := code
			boundary: i64
			for i in 0 ..< n {
				natural[i], least[i] = values[value % len(values)], floors[value / len(values) % len(floors)]
				value /= len(values) * len(floors)
				boundary += min(natural[i], MIN_COLUMN)
			}
			if !testing.expect(t, share_columns(natural[:n], boundary, out[:n], least[:n])) {return}
			if !testing.expect(t, !share_columns(natural[:n], boundary - 1, out[:n], least[:n])) {return}
		}
	}
}

@(test)
many_columns :: proc(t: ^testing.T) {
	natural, least, out: [256]i64
	for _, i in natural {natural[i], least[i] = 6400, 2000}
	for total in ([3]i64{256 * 2000, 256 * 2000 + 1, 256 * MIN_COLUMN}) {
		testing.expect(t, share_columns(natural[:], total, out[:], least[:]))
		for value, i in out {
			testing.expect_value(t, value, total / 256 + (i64(1) if i == 0 && total % 256 == 1 else 0))
		}
	}
	testing.expect(t, !share_columns(natural[:], 256 * MIN_COLUMN - 1, out[:], least[:]))
	testing.expect(t, !share_units(natural[:], 0, out[:1], least[:]))
	testing.expect(t, !share_units(natural[:], 0, out[:], least[:1]))
	least[0] = -1
	testing.expect(t, !share_units(natural[:], 0, out[:], least[:]))
	natural[0] = -1
	testing.expect(t, !share_units(natural[:], 0, out[:]))
	huge := [2]i64{max(i64), max(i64)}
	testing.expect(t, share_units(huge[:], max(i64), out[:2], huge[:]))
	testing.expect_value(t, out[0] + out[1], max(i64))
}
