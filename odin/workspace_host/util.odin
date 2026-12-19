#+build darwin
package emaki_workspace_host

import "core:math"
import "core:unicode/utf8"

utf8_valid_str :: proc(s: string) -> bool {
	return utf8.valid_string(s)
}

finite64 :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

clamp_f64 :: proc(v, lo, hi: f64) -> f64 {
	return clamp(v, lo, hi)
}
