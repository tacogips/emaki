#+build darwin
package main

// Deterministic Japanese demo data. Labels are formatted into fixed storage and handed to
// ci.chart_set_data, which copies them: nothing here is retained by the chart.

import "core:fmt"
import ci "../interaction"

MAX_BUCKETS :: 64
SERIES_COUNT :: 3
LABEL_CAP :: 24

SERIES_LABELS := [SERIES_COUNT]string{"入力トークン", "出力トークン", "キャッシュ読み取り"}

Dataset :: struct {
	labels:    [MAX_BUCKETS][LABEL_CAP]u8,
	label_len: [MAX_BUCKETS]int,
	values:    [MAX_BUCKETS][SERIES_COUNT]f64,
	n:         int,
	seed:      int,
}

dataset_fill :: proc(d: ^Dataset, n, seed: int) {
	d.n = clamp(n, 0, MAX_BUCKETS)
	d.seed = seed
	for i in 0 ..< d.n {
		ordinal := 19 + i
		month := 11 + ordinal / 30
		if month > 12 {
			month -= 12
		}
		day := ordinal % 30 + 1
		s := fmt.bprintf(d.labels[i][:], "%d月%d日", month, day)
		d.label_len[i] = len(s)
		for k in 0 ..< SERIES_COUNT {
			v := f64(((i + 3) * (seed + 5) * 37 + k * 211) % 1700 + 200)
			if i % 11 == 4 && k == 0 {
				v *= 15 // a peak that reads as 万
			}
			d.values[i][k] = v
		}
	}
}

dataset_series :: proc(theme_dark: bool, out: []ci.Series_In) -> []ci.Series_In {
	l: f32 = theme_dark ? 0.58 : 0.45
	colors := [SERIES_COUNT]ci.Hsla{{0.58, 0.70, l, 1}, {0.08, 0.80, l, 1}, {0.38, 0.60, l, 1}}
	for i in 0 ..< SERIES_COUNT {
		out[i] = ci.Series_In{label = SERIES_LABELS[i], color = colors[i]}
	}
	return out[:SERIES_COUNT]
}

dataset_buckets :: proc(d: ^Dataset, out: []ci.Bucket_In) -> []ci.Bucket_In {
	for i in 0 ..< d.n {
		out[i] = ci.Bucket_In{label = string(d.labels[i][:d.label_len[i]]), values = d.values[i][:]}
	}
	return out[:d.n]
}

// Japanese-unit formatter for ticks, tooltip rows and the total: 10000 and above read as 万.
//
// Follows the Formatter contract: the result is the required length, the bytes in dst are
// valid only when it fits, and a short dst is retried by the caller. The text is formatted
// into a stack buffer large enough for any finite f64 (at most 309 digits plus a decimal
// point, one fractional digit and the unit), so the length is never a truncated count.
format_value :: proc(user: rawptr, value: f64, dst: []u8) -> int {
	tmp: [400]u8
	s: string
	if value >= 10000 {
		s = fmt.bprintf(tmp[:], "%.1f万", value / 10000)
	} else {
		s = fmt.bprintf(tmp[:], "%.0f", value)
	}
	n := len(s)
	if n <= len(dst) {
		copy(dst, s)
	}
	return n
}
