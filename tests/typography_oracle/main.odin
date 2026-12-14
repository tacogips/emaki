package main

import "core:fmt"
import "core:os"
import "core:strings"
import t "../../odin/typography"

// Rust emits little-endian u32 values and byte-counted UTF-8 strings.
number :: proc(data: ^[]u8) -> u32 {
	b := data^[:4]
	data^ = data^[4:]
	return u32(b[0]) | u32(b[1])<<8 | u32(b[2])<<16 | u32(b[3])<<24
}

text :: proc(data: ^[]u8) -> string {
	n := int(number(data))
	s := string(data^[:n])
	data^ = data^[n:]
	return s
}

check_text :: proc(data: ^[]u8, index: int) {
	s := text(data)
	wanted := number(data)
	d, found, status := t.first_strong_direction(s)
	assert(status == .Ok)
	assert((u32(d) if found else u32(2)) == wanted)
	clean, cs := t.is_whitespace_collapsed(s)
	assert(cs == .Ok && clean == (number(data) == 1))
	expected := text(data)
	out, result := t.collapse_whitespace(s)
	assert(result == .Ok)
	defer t.destroy_collapsed_text(&out)
	if out.text != expected || out.owned == clean {
		fmt.eprintfln("Whitespace case %d: %q", index, s)
		panic("Whitespace mismatch")
	}
	owned := strings.clone(s)
	assert(t.collapse_whitespace_owned(&owned) == .Ok)
	defer delete(owned)
	assert(owned == expected)
	list, ls := t.parse_font_family_list(s)
	assert(ls == .Ok)
	defer t.destroy_family_list(&list)
	if len(list.names) != int(number(data)) {
		fmt.eprintfln("Family case %d: %q", index, s)
		panic("Family count mismatch")
	}
	for name in list.names {assert(name == text(data))}
}

main :: proc() {
	bytes, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(bytes)
	data := bytes
	for _ in 0..<9 {
		factor := transmute(f32)number(&data)
		s := t.scaled_scale(t.default_scale(), factor)
		styles := [12]t.Text_Style_Spec{s.caption, s.xs, s.sm, s.body, s.label, s.section,
			s.title, s.heading_1, s.heading_2, s.heading_3, s.mono_body, s.mono_caption}
		for style in styles {
			metrics := [5]f32{style.size, style.weight, style.line_height, style.tracking, t.resolved_line_height(style)}
			for f in metrics {
				assert(transmute(u32)f == number(&data))
			}
			assert(u32(style.family.kind) == number(&data))
			assert(style.italic == (number(&data) == 1))
		}
	}
	for i in 0..<12174 {check_text(&data, i)}
	assert(len(data) == 0)
	fmt.println("Matched Rust for 108 styles and 12174 strings")
}
