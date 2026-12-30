#+build darwin
#+test
package rich_layout

// The caret lattice comes from Gekko's boundary query. The oracle is the stop table of a
// shaped Gekko line, which is what the lattice was read from before.

import "core:fmt"
import "core:testing"
import gt "../../vendor/gekko/text"

@(private = "file")
LATTICE_SAMPLES := [?]string {
	"plain words and some more words here to fill about seventy five bytes now.",
	"a😀b e\u0301x 👨\u200D👩\u200D👧 🇯🇵🇺🇸 1\uFE0F\u20E3",
	"日本語のテキスト表示とカーソル境界計算。",
	"abc שלום def مرحبا office ffi",
	"\tif x {\t}  trailing   ",
	"a\rb\r\nc",
}

@(test)
caret_lattice_matches_a_shaped_line :: proc(tt: ^testing.T) {
	nf: Native_Fonts
	spec := test_options(300).font
	if !testing.expect_value(tt, native_fonts_init(&nf, spec, context.allocator, ""), Error.None) {
		return
	}
	defer native_fonts_destroy(&nf)
	ns: Native_Segment
	native_segment_init(&ns, context.allocator)
	defer native_segment_destroy(&ns)

	segments: u64
	for paragraph in 0 ..< 200 {
		text := fmt.tprintf("%d %s", paragraph, LATTICE_SAMPLES[paragraph % len(LATTICE_SAMPLES)])
		if !testing.expect_value(tt, native_segment_begin(&ns, &nf, text, []Text_Run{{len = uint(len(text))}}, nil), Error.None) {
			return
		}
		segments += 1
		// Hard controls become U+200B before shaping: the oracle sees the same text.
		display := string(ns.text_bytes[:]) if paragraph % len(LATTICE_SAMPLES) == 5 else text
		line: gt.Line
		if !testing.expect_value(tt, gt.line_init(&line, display, nf.family, f64(nf.base_size)), gt.Error.None) {
			return
		}
		defer gt.line_destroy(&line)
		stops := gt.line_stops(&line)
		if !testing.expectf(tt, len(ns.lattice_units) == len(stops), "paragraph %d: %d units, %d stops", paragraph, len(ns.lattice_units), len(stops)) {
			return
		}
		for stop, i in stops {
			testing.expect_value(tt, ns.lattice_units[i], uint(stop.utf16_offset))
			testing.expect_value(tt, ns.lattice_bytes[i], unit_to_byte(&ns, uint(stop.utf16_offset)))
		}
	}
	testing.expect_value(tt, ns.probe.caret_boundaries, segments)
}

// What line_init refused at this step is still refused.
@(test)
caret_lattice_keeps_the_size_and_family_refusals :: proc(tt: ^testing.T) {
	ns: Native_Segment
	native_segment_init(&ns, context.allocator)
	defer native_segment_destroy(&ns)
	long := make([]u8, gt.MAX_FAMILY_BYTES + 1, context.temp_allocator)
	for &b in long {
		b = 'a'
	}
	cases := [?]struct {
		family: string,
		size:   f32,
		want:   Error,
	}{{"", gt.MAX_FONT_SIZE * 2, .Invalid_Data}, {string(long), 16, .Overflow}, {"bad\xc0\x80", 16, .Invalid_Utf8}}
	for c in cases {
		nf := Native_Fonts{family = c.family, base_size = c.size, allocator = context.allocator}
		testing.expect_value(tt, caret_lattice(&ns, &nf, "abc"), c.want)
	}
	testing.expect_value(tt, ns.probe.caret_boundaries, u64(0))
}
