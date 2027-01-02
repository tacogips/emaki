#+test
package typography

import "core:testing"

@(test)
places_in_mixed_text :: proc(t: ^testing.T) {
	for marked in ([?]string{
		"Sun-|synchronous", "foo/|bar", "35,786", "1-2", "-x", "(km)",
		"https://a.bc/|de", "a |b", "日|本。|語、|の|「長」|い", "ラー|メ|ン",
		"キャッ|チ", "人々|の", "日|本|abc|語|12|章", "高|度|（km）", "한국어", "a\u00a0b",
	}) {
		buf: [64]u8
		length := 0
		for b in transmute([]u8)marked {
			if b == '|' {continue}
			buf[length] = b
			length += 1
		}
		text := string(buf[:length])
		skipped := 0
		for r, offset in marked {
			if r == '|' {skipped += 1; continue}
			want := offset > 0 && marked[offset - 1] == '|'
			testing.expectf(t, line_may_start(text, uint(offset - skipped)) == want, "%q at %d", marked, offset)
		}
		testing.expect(t, !line_may_start(text, uint(len(text))))
	}
	for body in ([3]string{"ab", "3a", "12"}) {testing.expect(t, inside_word(body, 1))}
	for body in ([3]string{"a-b", "日本", "ไท"}) {
		for _, at in body {testing.expect(t, !inside_word(body, uint(at)))}
	}
	testing.expect(t, inside_word("a\u0301b", len("a\u0301")))
	testing.expect(t, !inside_word("日本\u0301b", len("日本\u0301")))
	testing.expect(t, !inside_word("ab", 0) && !inside_word("ab", 2))
}
