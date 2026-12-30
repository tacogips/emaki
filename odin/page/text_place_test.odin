#+test
package page

import "core:testing"
import "core:unicode/utf8"

@(test)
ink_range_by_hand :: proc(t: ^testing.T) {
	Case :: struct {start, end: uint, first, last: int, status: Boxes_Status}
	cases := [?]Case {
		{1, 3, 0, 2, .Ok}, {3, 8, 2, 4, .Ok}, {3, 4, 2, 2, .Empty}, {2, 2, 1, 1, .Empty},
		{4, 5, 0, 0, .Bad_Range}, {3, 2, 0, 0, .Bad_Range}, {0, 9, 0, 0, .Bad_Range},
		{0, max(uint), 0, 0, .Bad_Range},
	}
	for c in cases {
		first, last, status := text_ink_range({text = " ab\n日c", start = c.start, end = c.end})
		testing.expect_value(t, [2]int{first, last}, [2]int{c.first, c.last})
		testing.expect_value(t, status, c.status)
	}
	_, _, bad := text_ink_range({text = "a\xff", end = 1})
	testing.expect_value(t, bad, Boxes_Status.Bad_Range)
	_, _, replacement := text_ink_range({text = "�", end = 3})
	testing.expect_value(t, replacement, Boxes_Status.Ok)
}

@(test)
ink_cut_by_hand :: proc(t: ^testing.T) {
	ranges := [?][2]int{{4, 6}, {0, 3}, {3, 5}}
	want := [?][3]int{{2, 4, 6}, {0, 0, 6}, {0, 3, 6}}
	for span, i in ranges {
		lo, hi, after := ink_cut("a bc", 3, span.x, span.y)
		testing.expect_value(t, [3]int{lo, hi, after}, want[i])
	}
}

@(test)
copies_map_or_are_refused :: proc(t: ^testing.T) {
	actual :: "An exam-\nple ends."
	copy :: "  An exam- ple\r\n\r\nends. "
	rest := copy
	testing.expect(t, ink_take(&rest, actual) && !ink_left(rest))
	first, last, status := text_ink_range({text = copy, start = 11, end = 14})
	testing.expect_value(t, status, Boxes_Status.Ok)
	lo, hi, _ := ink_cut(actual, 0, first, last)
	testing.expect_value(t, [2]int{lo, hi}, [2]int{9, 12})
	for other in ([?]string{"An example ends.", "an exam-ple ends.", "An exam-ple ends", "An exam-ple ends.."}) {
		remainder := other
		testing.expect(t, !ink_take(&remainder, actual) || ink_left(remainder))
	}
}

@(test)
ink_agrees_with_brute_force :: proc(t: ^testing.T) {
	alphabet := [?]rune{'a', 'b', ' ', '日'}
	combinations := 1
	for n in 0 ..= 5 {
		for code in 0 ..< combinations {
			digits := code
			buf: [15]u8
			chars: [5]rune
			bytes, ranks: [6]int
			for i in 0 ..< n {
				chars[i] = alphabet[digits % len(alphabet)]
				digits /= len(alphabet)
				encoded, width := utf8.encode_rune(chars[i])
				copy(buf[bytes[i]:], encoded[:width])
				bytes[i+1] = bytes[i] + width
				ranks[i+1] = ranks[i] + (0 if chars[i] == ' ' else 1)
			}
			raw := string(buf[:bytes[n]])
			for start in 0 ..= n {
				for end in start ..= n {
					first, last, status := text_ink_range({text = raw, start = uint(bytes[start]), end = uint(bytes[end])})
					if !testing.expect(t, first == ranks[start] && last == ranks[end] &&
						status == (.Empty if ranks[start] == ranks[end] else .Ok)) {
						return
					}
					for split in 0 ..= n {
						part_bounds := [3]int{0, split, n}
						rest := raw
						for k in 0 ..< 2 {
							a, b := part_bounds[k], part_bounds[k+1]
							part := raw[bytes[a]:bytes[b]]
							if !testing.expect(t, ink_take(&rest, part)) do return
							lo, hi, after := ink_cut(part, ranks[a], first, last)
							head, tail := -1, -1
							for i in max(a, start) ..< min(b, end) {
								if chars[i] == ' ' do continue
								if head < 0 do head = i
								tail = i
							}
							want_lo, want_hi := 0, 0
							if head >= 0 do want_lo, want_hi = bytes[head] - bytes[a], bytes[tail+1] - bytes[a]
							if !testing.expect(t, lo == want_lo && hi == want_hi && after == ranks[b]) do return
						}
						if !testing.expect(t, !ink_left(rest)) do return
					}
				}
			}
		}
		combinations *= len(alphabet)
	}
}

@(test)
layer_boxes_by_hand :: proc(t: ^testing.T) {
	// A supplied space with geometry still contributes no ink.
	hello := [3]Word_Box{
		{0, 5, {1000, 1000, 3000, 2000}}, {5, 6, {3200, 6000, 3400, 7000}},
		{6, 11, {3200, 1000, 5200, 2000}},
	}
	cat := [1]Word_Box{{0, 12, {1000, 3000, 2500, 4000}}}
	blocks := [2]Text_Block{{id = 4, text = "Hello world", words = hello[:]}, {id = 9, text = "猫です。", words = cat[:]}}
	layer := Text_Layer{blocks = blocks[:]}
	out: [2]Norm_Rect
	n, status := layer_text_boxes(layer, {.Block, 4, "Hello world", 0, 11}, {}, out[:])
	testing.expect(t, n == 1 && status == .Ok)
	testing.expect_value(t, out[0], Norm_Rect{1000, 1000, 5200, 2000})
	hit := Text_Place{.Page, 0, "Hello world\n猫です。", 6, 15}
	n, status = layer_text_boxes(layer, hit, {}, out[:])
	testing.expect(t, n == 2 && status == .Ok)
	testing.expect_value(t, out, [2]Norm_Rect{hello[2].rect, cat[0].rect})
	sentinel := Norm_Rect{4, 4, 6, 6}
	out[1] = sentinel
	n, status = layer_text_boxes(layer, hit, {}, out[:1])
	testing.expect(t, n == 1 && status == .More)
	testing.expect_value(t, out[1], sentinel)
	n, status = layer_text_boxes(layer, {.Block, 9, blocks[1].text, 0, 3}, {}, out[:])
	testing.expect(t, n == 1 && status == .Ok && out[0] == cat[0].rect)
	_, status = layer_text_boxes(layer, {.Block, 1, blocks[1].text, 0, 3}, {}, out[:])
	testing.expect_value(t, status, Boxes_Status.Text_Differs)
	blocks[1].words = nil
	_, status = layer_text_boxes(layer, {.Block, 9, blocks[1].text, 0, 3}, {}, out[:])
	testing.expect_value(t, status, Boxes_Status.No_Boxes)

	vertical := [2]Word_Box{{0, 6, {8000, 1000, 8400, 1600}}, {6, 12, {8000, 1600, 8400, 2200}}}
	blocks[0] = {id = 4, text = "日本語日", words = vertical[:]}
	n, status = layer_text_boxes(layer, {.Block, 4, blocks[0].text, 3, 9}, {600, 800}, out[:])
	testing.expect(t, n == 1 && status == .Ok)
	testing.expect_value(t, out[0], Norm_Rect{8000, 1000, 8400, 2200})

	stacked := [2]Word_Box{{0, 4, {1000, 1000, 5000, 1600}}, {5, 9, {1000, 1600, 5000, 2200}}}
	blocks[0] = {id = 4, text = "over here", words = stacked[:]}
	n, status = layer_text_boxes(layer, {.Block, 4, blocks[0].text, 0, 9}, {600, 800}, out[:])
	testing.expect(t, n == 2 && status == .Ok && out[0] == stacked[0].rect && out[1] == stacked[1].rect)
	// On 300 x 200 pt these boxes are 12 x 10 pt, so use horizontal grouping.
	stacked[0].rect = {1000, 1000, 1400, 1500}
	stacked[1].rect = {1000, 1500, 1400, 2000}
	n, status = layer_text_boxes(layer, {.Block, 4, blocks[0].text, 0, 9}, {300, 200}, out[:])
	testing.expect(t, n == 2 && status == .Ok)

	token, err := cancel_token_create()
	if !testing.expect_value(t, err, Resource_Error.None) do return
	defer cancel_token_release(&token)
	cancel_token_cancel(token)
	n, status = layer_text_boxes(layer, hit, {}, out[:], &token)
	testing.expect(t, n == 0 && status == .Cancelled)
}

@(test)
source_without_the_call :: proc(t: ^testing.T) {
	table := Page_Source_Table{}
	out := [1]Norm_Rect{{1, 2, 3, 4}}
	for source in ([?]Page_Source{{}, {table = &table}}) {
		n, status, err := page_source_text_boxes(source, 0, {}, out[:])
		testing.expect(t, n == 0 && status == .Unsupported && err == .None)
		testing.expect_value(t, out[0], Norm_Rect{1, 2, 3, 4})
	}
}
