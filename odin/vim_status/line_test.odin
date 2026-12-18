#+test
package vim_status

import "core:testing"
import "../vim"

@(test)
formatter_contract :: proc(t: ^testing.T) {
 cases := []struct {s: vim.Snapshot, want: string} {
  {{label = "NORMAL"}, "-- NORMAL --"},
  {{has_prompt = true, prompt_kind = .Ex, prompt_text = "wq"}, ":wq"},
  {{has_prompt = true, prompt_kind = .Search_Forward, prompt_text = "猫"}, "/猫"},
  {{has_prompt = true, prompt_kind = .Search_Backward}, "?"},
 }
 for c in cases {
  l := line(c.s)
  buf: [64]u8
  n, ok := write_left(l, buf[:])
  testing.expect(t, ok)
  testing.expect_value(t, string(buf[:n]), c.want)
 }
 l := line(vim.Snapshot{label = "NORMAL", has_message = true, message = "error", pending = "2g"})
 testing.expect_value(t, l.message, "error")
 testing.expect_value(t, l.pending, "2g")
 buf := [3]u8{1, 2, 3}
 n, ok := write_left(l, buf[:])
 testing.expect(t, !ok && n == 0 && buf == [3]u8{1, 2, 3})
}

@(test)
split_contract :: proc(t: ^testing.T) {
 s, err := split({800, 600}, {1600, 1200}, true)
 testing.expect(t, err == .None && s.seam == 1150)
 testing.expect(t, s.editor.height == 575 && s.bar.y == 575 && s.bar.height == 25)
 one, one_err := split({1, 1}, {1, 1}, true)
 testing.expect(t, one_err == .None && one.seam == 0 && one.editor.height == 0.25)
 absent, absent_err := split({800, 600}, {1600, 1200}, false)
 testing.expect(t, absent_err == .None && absent.seam == 1200 && absent.bar.height == 0)
 _, zero_err := split({0, 600}, {0, 1200}, true)
 testing.expect(t, zero_err == .Suspended)
 _, bad_err := split({-1, 600}, {0, 1200}, true)
 testing.expect(t, bad_err == .Bad_Input)
}

@(test)
bounded_text_contract :: proc(t: ^testing.T) {
 cases := []struct {source: string, budget: int, suffix: bool, want: string, truncated: bool} {
  {"a\x7fb\u0085c\u2028d", 32, false, "a b c d", false},
  {"a猫z", 3, false, "a", true},
  {"a猫z", 3, true, "z", true},
  {"a猫z", 4, true, "猫z", true},
  {"A😀B", 4, false, "A", true},
  {"A😀B", 5, false, "A😀", true},
  {"A😀B", 4, true, "B", true},
  {"A😀B", 5, true, "😀B", true},
  {"A😀B", 6, false, "A😀B", false},
  {"A😀B", 6, true, "A😀B", false},
  {"\ufffd", 3, false, "\ufffd", false},
  {"\xffa", 1, true, "a", true},
  {"a\xff", 1, false, "a", true},
  {"\xff", 0, false, "", true},
  {"\xff", 0, true, "", true},
  {"\xef\xbf\xbd", 3, true, "\ufffd", false},
  {"猫a", 0, false, "", true},
  {"猫a", 2, false, "", true},
  {"a猫", 2, true, "", true},
  {"\x00\u009f\u2029", 6, false, "   ", false},
  // Check both sides of every control range rather than only its interior.
  {"\x1f ~\x7f\u009f\u00a0\u2027\u2028\u2029\u202a", 32, false, "  ~  \u00a0\u2027  \u202a", false},
  {"", 0, true, "", false},
 }
 for c in cases {
  got, ok := bounded_text(c.source, c.budget, c.suffix)
  testing.expect(t, ok)
  testing.expect_value(t, string(got.bytes[:got.length]), c.want)
  testing.expect_value(t, got.truncated, c.truncated)
 }
 _, bad_prefix := bounded_text("a\xff", 2, false)
 _, bad_suffix := bounded_text("\xffa", 2, true)
 testing.expect(t, !bad_prefix && !bad_suffix)
 // Invalid bytes are rejected when examined, including after a valid scalar.
 _, bad_prefix_boundary := bounded_text("猫\xff", 4, false)
 _, bad_suffix_boundary := bounded_text("\xff猫", 4, true)
 _, incomplete_prefix := bounded_text("\xe7\x8c", 1, false)
 _, incomplete_suffix := bounded_text("\xe7\x8c", 1, true)
 testing.expect(t, !bad_prefix_boundary && !bad_suffix_boundary && !incomplete_prefix && !incomplete_suffix)
 _, negative := bounded_text("a", -1, false)
 _, too_large := bounded_text("a", 513, true)
 testing.expect(t, !negative && !too_large)
}

@(test)
prepared_text_contract :: proc(t: ^testing.T) {
 testing.expect(t, theme_valid(default_theme()))
 bad := default_theme()
 bad.background[3] = 0.5
 testing.expect(t, !theme_valid(bad))
 l := line(vim.Snapshot{label = "N\u007f猫", has_message = true, message = "ok", pending = "2g"})
 runs, ok := prepare_text(l)
 testing.expect(t, ok && runs.count == 3)
 testing.expect(t, runs.runs[0].role == .Badge)
 testing.expect_value(t, string(runs.runs[0].text.bytes[:runs.runs[0].text.length]), "-- N 猫 --")
 l = line(vim.Snapshot{has_prompt = true, prompt_kind = .Search_Forward, prompt_text = "猫", pending = "2g"})
 runs, ok = prepare_text(l)
 testing.expect(t, ok && runs.count == 3 && runs.runs[0].role == .Prefix && runs.runs[1].role == .Body)
 _, ok = prepare_text(line(vim.Snapshot{label = "\xff"}))
 testing.expect(t, !ok)
}

@(test)
retry_text_contract :: proc(t: ^testing.T) {
 text, _ := bounded_text("ab猫", 512, false)
 next, replaced, ok := retry_text(text, true, false)
 testing.expect(t, ok && replaced && string(next.bytes[:next.length]) == "?")
 _, _, ok = retry_text(next, true, false)
 testing.expect(t, !ok)
 text, _ = bounded_text("abcdef", 512, false)
 next, replaced, ok = retry_text(text, false, false)
 testing.expect(t, ok && !replaced && next.truncated && string(next.bytes[:next.length]) == "abc")
 next, replaced, ok = retry_text(text, false, true)
 testing.expect(t, ok && replaced && string(next.bytes[:next.length]) == "?")
}

@(test)
bar_layout_contract :: proc(t: ^testing.T) {
 for below in 0..=7 {
  bands, ok := bar_bands(10, 11 + below, 1)
  testing.expect(t, ok && bands.border.lo == 10 && bands.border.hi == 11)
  testing.expect(t, bands.text.lo <= bands.text.hi)
  if below > 0 { testing.expect(t, bands.text.lo < bands.text.hi) }
 }
 bands, ok := bar_bands(575, 600, 1)
 testing.expect(t, ok && bands.text == Interval{579, 597})
 for width in 0..=100 {
  cells, valid := bar_cells(width, 1, 70, 20)
  testing.expect(t, valid && 0 <= cells.left.lo && cells.left.lo <= cells.left.hi && cells.left.hi <= cells.message.lo && cells.message.lo <= cells.message.hi && cells.message.hi <= cells.pending.lo && cells.pending.lo <= cells.pending.hi && cells.pending.hi <= width)
 }
 _, invalid := bar_bands(2, 1, 1)
 testing.expect(t, !invalid)
}

// Exercise the entire fixed buffer, including cuts through multibyte scalars.
// Each group consumes six source bytes and sanitizes to five output bytes.
@(test)
bounded_text_full_capacity :: proc(t: ^testing.T) {
 bytes: [600]u8
 group: string = "a猫\u0085"
 for i in 0..<100 { copy(bytes[i*6:(i+1)*6], transmute([]u8)group) }
 source := string(bytes[:])
 for budget in 0..=512 {
  for suffix in ([2]bool{false, true}) {
   got, ok := bounded_text(source, budget, suffix)
   testing.expect(t, ok)
   testing.expect(t, got.length <= budget && got.length <= len(got.bytes))
   groups := budget / 6
   remainder := budget % 6
   expected_len := groups * 5
   if suffix {
    if remainder >= 2 { expected_len += 1 }
    if remainder >= 5 { expected_len += 3 }
   } else {
    if remainder >= 1 { expected_len += 1 }
    if remainder >= 4 { expected_len += 3 }
   }
   testing.expect_value(t, got.length, expected_len)
   testing.expect(t, got.truncated)
  }
 }
}

// Compare every byte, not only length, across every budget and both edges.
// The expected fragments are specified separately from the production decoder.
@(test)
bounded_text_capacity_contents :: proc(t: ^testing.T) {
 source_bytes: [600]u8
 source_group := "a猫\u0085"
 for i in 0..<100 { copy(source_bytes[i*6:(i+1)*6], transmute([]u8)source_group) }
 for budget in 0..=512 {
  groups, remainder := budget / 6, budget % 6
  for suffix in ([2]bool{false, true}) {
   expected: [512]u8
   n := 0
   if suffix && remainder >= 5 {
    n += copy(expected[n:], transmute([]u8)string("猫 "))
   } else if suffix && remainder >= 2 {
    n += copy(expected[n:], transmute([]u8)string(" "))
   }
   for _ in 0..<groups { n += copy(expected[n:], transmute([]u8)string("a猫 ")) }
   if !suffix && remainder >= 4 {
    n += copy(expected[n:], transmute([]u8)string("a猫"))
   } else if !suffix && remainder >= 1 {
    n += copy(expected[n:], transmute([]u8)string("a"))
   }
   got, ok := bounded_text(string(source_bytes[:]), budget, suffix)
   testing.expect(t, ok)
   testing.expect_value(t, string(got.bytes[:got.length]), string(expected[:n]))
   testing.expect(t, got.truncated)
  }
 }
}
