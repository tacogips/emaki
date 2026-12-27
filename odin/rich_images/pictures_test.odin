#+build darwin
#+test
package rich_images

import "core:testing"
import "../page"

@(private = "file")
bitmap :: proc(w, h: u32, bytes: int) -> page.Rgba_Bitmap {
	return {allocator = context.allocator, width = w, height = h, pixels = make([]u8, bytes)}
}

@(test)
adopt_limits :: proc(t: ^testing.T) {
	s: Set
	defer destroy(&s)
	for i in 0 ..< MAX_IMAGES {
		b := bitmap(1, 1, 4)
		_, ok := adopt(&s, &b, u64(i + 1))
		testing.expectf(t, ok && b.pixels == nil, "picture %d refused", i + 1)
		page.bitmap_destroy(&b)
	}
	// The 65th is refused and stays the caller's.
	extra := bitmap(1, 1, 4)
	_, ok := adopt(&s, &extra, 100)
	testing.expect(t, !ok && len(extra.pixels) == 4)
	page.bitmap_destroy(&extra)
	clear(&s)
	// A length that is not width * height * 4 and a zero key are refused.
	short := bitmap(2, 2, 12)
	_, ok = adopt(&s, &short, 1)
	testing.expect(t, !ok && len(short.pixels) == 12)
	page.bitmap_destroy(&short)
	good := bitmap(2, 2, 16)
	_, ok = adopt(&s, &good, 0)
	testing.expect(t, !ok && len(good.pixels) == 16)
	id: u64
	id, ok = adopt(&s, &good, 7)
	testing.expect(t, ok && id == 1 && good.pixels == nil)
	testing.expect_value(t, s.bytes, u64(16))
}
