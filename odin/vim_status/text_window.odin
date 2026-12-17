package vim_status

import "core:unicode/utf8"

// bounded_text owns its bytes; it never retains the engine's borrowed strings.
@(private)
Bounded_Text :: struct {
 bytes: [512]u8,
 length: int,
 truncated: bool,
}

// Select complete source scalars from one edge, charging their source widths.
// A malformed scalar is rejected only if it is examined before the budget ends.
@(private)
bounded_text :: proc(source: string, budget: int, suffix: bool) -> (Bounded_Text, bool) {
 if budget < 0 || budget > 512 { return {}, false }
 lo, hi, used := 0, len(source), 0
 if suffix {
  lo = hi
  for lo > 0 && used < budget {
   r, width := utf8.decode_last_rune_in_string(source[:lo])
   if r == utf8.RUNE_ERROR && width <= 1 { return {}, false }
   if width > budget - used { break }
   lo -= width
   used += width
  }
 } else {
  hi = 0
  for hi < len(source) && used < budget {
   r, width := utf8.decode_rune_in_string(source[hi:])
   if r == utf8.RUNE_ERROR && width <= 1 { return {}, false }
   if width > budget - used { break }
   hi += width
   used += width
  }
 }
 out: Bounded_Text
 out.truncated = lo > 0 || hi < len(source)
 for i := lo; i < hi; {
  r, width := utf8.decode_rune_in_string(source[i:hi])
  if r <= 0x1f || (r >= 0x7f && r <= 0x9f) || r == 0x2028 || r == 0x2029 {
   out.bytes[out.length] = ' '
   out.length += 1
  } else {
   copy(out.bytes[out.length:], transmute([]u8)source[i:i+width])
   out.length += width
  }
  i += width
 }
 return out, true
}
