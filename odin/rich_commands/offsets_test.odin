#+test
package rich_commands

import "core:testing"
import "core:unicode/utf8"

@(test)
document_utf16_offsets_match_decoder :: proc(t: ^testing.T) {
	parts := [?]string{"a", "é", "語", "𐐷", "ASCII\n"}
	for seed in 0 ..< 19 {
		buf: [160]u8
		used := 0
		for i in 0 ..< seed * 3 {
			part := parts[(seed + i * 7) % len(parts)]
			used += copy(buf[used:], transmute([]u8)part)
			if used > len(buf) - 6 {break}
		}
		body := string(buf[:used])
		c: Rich_Commands
		if !testing.expect_value(t, init(&c, body), Error.None) {return}
		defer destroy(&c)
		for offset in 0 ..= len(body) + 2 {
			want_units := decode_byte_to_utf16(body, uint(offset))
			want_byte := decode_utf16_to_byte(body, uint(offset))
			testing.expect_value(t, document_byte_to_utf16(&c, uint(offset)), want_units)
			testing.expect_value(t, document_utf16_to_byte(&c, uint(offset)), want_byte)
		}
	}
}

@(test)
string_utf16_offsets_match_decoder_even_on_malformed_bytes :: proc(t: ^testing.T) {
	texts := [?]string{"", "abcé語𐐷", "\x80\x80a", "\xc0\x80\xff", "abcdefg12345678\xf0\x90x\xed\xa0\x80", "𐐷\xf4\x90\x80\x80\xe2\x82"}
	for body in texts {
		for offset in 0 ..= len(body) + 2 {
			testing.expect_value(t, byte_to_utf16(body, uint(offset)), decode_byte_to_utf16(body, uint(offset)))
			testing.expect_value(t, utf16_to_byte(body, uint(offset)), decode_utf16_to_byte(body, uint(offset)))
		}
	}
}

decode_byte_to_utf16 :: proc(body: string, offset: uint) -> uint {
	end := min(offset, uint(len(body)))
	for end > 0 && end < uint(len(body)) && body[end] & 0xC0 == 0x80 {end -= 1}
	count: uint
	for i := 0; i < int(end); {
		r, width := utf8.decode_rune_in_string(body[i:end])
		count += 2 if r >= 0x10000 else 1
		i += width
	}
	return count
}

decode_utf16_to_byte :: proc(body: string, units: uint) -> uint {
	seen: uint
	for i := 0; i < len(body); {
		r, width := utf8.decode_rune_in_string(body[i:])
		seen += 2 if r >= 0x10000 else 1
		if units < seen {return uint(i)}
		i += width
	}
	return uint(len(body))
}
