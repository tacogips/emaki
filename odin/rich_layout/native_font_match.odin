#+build darwin
package rich_layout

import CT "core:sys/darwin/CoreText"
import gt "../../vendor/gekko/text"
import fc "../font_catalog"

// Preserve native refusal and allocation failure. A bad matcher request is
// invalid layout data.
@(private)
map_font_error :: proc(err: gt.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Allocation:
		return .Out_Of_Memory
	case .Native:
		return .Native
	}
	return .Invalid_Data
}

// Gekko owns the resolution temporaries. The layout ledger takes the font.
@(private)
native_base_font :: proc(family: string, size: f64) -> rawptr {
	font, err := gt.font_base(family, size)
	if err != .None {
		return nil
	}
	return cf_made(rawptr(font))
}

// The caller lends base for the match. The layout ledger takes one owned
// reference on success.
@(private)
native_font_match :: proc(base: rawptr, size, weight: f32, italic: bool) -> (rawptr, Error) {
	if !finite32(weight) {
		return nil, .Invalid_Data
	}
	font, err := gt.font_match(CT.FontRef(base), f64(size), fc.clamp_weight(weight), italic)
	return cf_made(rawptr(font)), map_font_error(err)
}
