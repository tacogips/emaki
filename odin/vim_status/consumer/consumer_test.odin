#+test
package consumer

import "core:testing"
import "core:math"
import status ".."
import "../../vim"
import "../../document"

// Horizontal backing scale must not move the shared vertical seam.
@(test)
geometry_horizontal_scale_preserves_vertical_partition :: proc(t: ^testing.T) {
 heights := []int{25, 600, 901}
 widths := []int{400, 1200, 1600}
 for height in heights {
  base, err := status.split({800, 600}, {800, height}, true)
  testing.expect_value(t, err, status.Split_Error.None)
  for width in widths {
   actual, actual_err := status.split({800, 600}, {width, height}, true)
   testing.expect_value(t, actual_err, status.Split_Error.None)
   testing.expect_value(t, actual.seam, base.seam)
   testing.expect_value(t, actual.editor.y, base.editor.y)
   testing.expect_value(t, actual.editor.height, base.editor.height)
   testing.expect_value(t, actual.bar.y, base.bar.y)
   testing.expect_value(t, actual.bar.height, base.bar.height)
  }
 }
}

// Pixel dimensions can change independently on the two axes while the
// logical editor/bar boundary remains fixed.
@(test)
geometry_anisotropic_scale_changes :: proc(t: ^testing.T) {
 cases := []struct {pixels: [2]int, scale: [2]f64, seam: int} {
  {{800, 1200}, {1, 2}, 1150},
  {{1600, 600}, {2, 1}, 575},
  {{1200, 900}, {1.5, 1.5}, 862},
 }
 for c in cases {
  result, err := status.split({800, 600}, c.pixels, true)
  testing.expect_value(t, err, status.Split_Error.None)
  testing.expect_value(t, result.scale, c.scale)
  testing.expect_value(t, result.seam, c.seam)
  testing.expect_value(t, result.editor.height, f64(575))
  testing.expect_value(t, result.bar.height, f64(25))
 }
}

// A line borrows the caller's snapshot strings; writing produces an owned copy.
@(test)
formatter_borrowed_snapshot :: proc(t: ^testing.T) {
 label := [3]u8{'a', 'b', 'c'}
 message := [3]u8{'o', 'l', 'd'}
 pending := [2]u8{'2', 'g'}
 value := status.line(vim.Snapshot{label = string(label[:]), has_message = true,
  message = string(message[:]), pending = string(pending[:])})
 output: [16]u8
 n, ok := status.write_left(value, output[:])
 testing.expect(t, ok)
 label[0] = 'x'
 message[0] = 'n'
 pending[0] = '3'
 testing.expect_value(t, string(output[:n]), "-- abc --")
 testing.expect_value(t, value.message, "nld")
 testing.expect_value(t, value.pending, "3g")
 n, ok = status.write_left(value, output[:])
 testing.expect(t, ok)
 testing.expect_value(t, string(output[:n]), "-- xbc --")
}

@(test)
reference_lines :: proc(t: ^testing.T) {
 cases := []struct { snapshot: vim.Snapshot, expected: string } {
  {{label = "NORMAL"}, "-- NORMAL --"},
  {{label = "INSERT"}, "-- INSERT --"},
  {{label = "VISUAL"}, "-- VISUAL --"},
  {{label = "V-LINE"}, "-- V-LINE --"},
  {{label = "OP-PENDING", pending = "d"}, "-- OP-PENDING --"},
  {{has_prompt = true, prompt_kind = .Ex, prompt_text = "wq"}, ":wq"},
  {{has_prompt = true, prompt_kind = .Search_Forward, prompt_text = "foo"}, "/foo"},
  {{has_prompt = true, prompt_kind = .Search_Backward, prompt_text = "猫"}, "?猫"},
 }
 for c in cases {
  value := status.line(c.snapshot)
  buf: [64]u8
  n, ok := status.write_left(value, buf[:])
  testing.expect(t, ok)
  testing.expect_value(t, string(buf[:n]), c.expected)
 }
 value := status.line(vim.Snapshot{label = "NORMAL", pending = "2g", has_message = true, message = "Pattern not found: zzz"})
 testing.expect_value(t, value.pending, "2g")
 testing.expect_value(t, value.message, "Pattern not found: zzz")
}

@(test)
geometry_boundaries :: proc(t: ^testing.T) {
 cases := []struct { logical: [2]f64, pixels: [2]int, seam: int } {
  {{800, 600}, {800, 600}, 575},
  {{800, 600}, {1600, 1200}, 1150},
  {{800, 600}, {1200, 900}, 862},
  {{1, 1}, {1, 1}, 0},
 }
 for c in cases {
  s, err := status.split(c.logical, c.pixels, true)
  testing.expect(t, err == .None)
  testing.expect_value(t, s.seam, c.seam)
  testing.expect(t, s.editor.y + s.editor.height == s.bar.y)
  testing.expect(t, s.bar.y + s.bar.height == c.logical.y)
 }
}

// These expectations come from the Rust vim_status tests at 6937479.
@(test)
controller_dispatch_lines :: proc(t: ^testing.T) {
 doc: document.Document
 ctl: vim.Controller
 testing.expect_value(t, document.document_init(&doc, "one\ntwo"), document.Error.None)
 defer document.document_destroy(&doc)
 testing.expect_value(t, vim.controller_init(&ctl), vim.Error.None)
 defer vim.controller_destroy(&ctl)
 cases := []struct { key, left, pending, message: string } {
  {"2", "-- NORMAL --", "2", ""},
  {"g", "-- NORMAL --", "2g", ""},
  {"escape", "-- NORMAL --", "", ""},
  {":", ":", "", ""},
  {"w", ":w", "", ""},
  {"q", ":wq", "", ""},
  {"escape", "-- NORMAL --", "", ""},
  {"/", "/", "", ""},
  {"z", "/z", "", ""},
  {"enter", "-- NORMAL --", "", "Pattern not found: z"},
 }
 for c in cases {
  _, _, err := vim.handle_key(&ctl, c.key, false, &doc, document.Selection{0, 0})
  testing.expect_value(t, err, vim.Error.None)
  value := status.line(vim.snapshot(&ctl))
  buf: [64]u8
  n, ok := status.write_left(value, buf[:])
  testing.expect(t, ok)
  testing.expect_value(t, string(buf[:n]), c.left)
  testing.expect_value(t, value.pending, c.pending)
  testing.expect_value(t, value.message, c.message)
 }
 // Exercise the other search direction through the real controller as well.
 backward := []struct {key, left: string}{{"?", "?"}, {"z", "?z"}, {"enter", "-- NORMAL --"}}
 for c in backward {
  _, _, err := vim.handle_key(&ctl, c.key, false, &doc, document.Selection{0, 0})
  testing.expect_value(t, err, vim.Error.None)
  value := status.line(vim.snapshot(&ctl))
  buf: [64]u8
  n, ok := status.write_left(value, buf[:])
  testing.expect(t, ok)
  testing.expect_value(t, string(buf[:n]), c.left)
  if c.key == "enter" {
   testing.expect_value(t, value.message, "Pattern not found: z")
   testing.expect_value(t, value.pending, "")
  }
 }
}

// Fresh controllers reproduce the independent Rust test cases at 6937479.
@(test)
rust_dispatch_modes :: proc(t: ^testing.T) {
 cases := []struct { key, left, pending: string } {
  {"i", "-- INSERT --", ""},
  {"v", "-- VISUAL --", ""},
  {"V", "-- V-LINE --", ""},
  {"d", "-- OP-PENDING --", "d"},
 }
 for c in cases {
  doc: document.Document
  ctl: vim.Controller
  testing.expect_value(t, document.document_init(&doc, "one\ntwo"), document.Error.None)
  testing.expect_value(t, vim.controller_init(&ctl), vim.Error.None)
  _, _, err := vim.handle_key(&ctl, c.key, false, &doc, document.Selection{0, 0})
  testing.expect_value(t, err, vim.Error.None)
  value := status.line(vim.snapshot(&ctl))
  buf: [64]u8
  n, ok := status.write_left(value, buf[:])
  testing.expect(t, ok)
  testing.expect_value(t, string(buf[:n]), c.left)
  testing.expect_value(t, value.pending, c.pending)
  vim.controller_destroy(&ctl)
  document.document_destroy(&doc)
 }
}

@(test)
formatter_capacity_and_empty_fields :: proc(t: ^testing.T) {
 value := status.line(vim.Snapshot{label = "猫", has_message = true, message = "", pending = ""})
 testing.expect_value(t, value.message, "")
 testing.expect_value(t, value.pending, "")
 want := "-- 猫 --"
 for capacity in 0..<len(want) {
  buf: [32]u8
  for &byte in buf { byte = 0xa5 }
  n, ok := status.write_left(value, buf[:capacity])
  testing.expect(t, !ok && n == 0)
  for byte in buf { testing.expect_value(t, byte, u8(0xa5)) }
 }
 buf: [32]u8
 n, ok := status.write_left(value, buf[:len(want)])
 testing.expect(t, ok)
 testing.expect_value(t, string(buf[:n]), want)
}

// Public production geometry at validation boundaries and after resizing.
@(test)
geometry_validation_and_resize :: proc(t: ^testing.T) {
 cases := []struct {logical: [2]f64, pixels: [2]int, present: bool, err: status.Split_Error} {
  {{0, 100}, {0, 100}, true, .Suspended},
  {{100, 0}, {100, 0}, true, .Suspended},
  {{-1, 100}, {0, 100}, true, .Bad_Input},
  {{100, 100}, {-1, 100}, true, .Bad_Input},
  {{math.nan_f64(), 100}, {100, 100}, true, .Bad_Input},
  {{100, math.inf_f64(1)}, {100, 100}, true, .Bad_Input},
  {{math.inf_f64(-1), 100}, {100, 100}, false, .Bad_Input},
  {{1e300, 100}, {100, 100}, true, .Bad_Input},
  {{1, 1}, {65, 1}, true, .Bad_Input},
  {{1000, 1000}, {16385, 1000}, true, .Limit},
 }
 for c in cases {
  _, err := status.split(c.logical, c.pixels, c.present)
  testing.expect_value(t, err, c.err)
 }
 // A zero drawable suspends both presentation paths independently of axis.
 for axis in 0..<2 {
  presence := []bool{false, true}
  for present in presence {
   pixels := [2]int{100, 100}
   pixels[axis] = 0
   _, err := status.split({100, 100}, pixels, present)
   testing.expect_value(t, err, status.Split_Error.Suspended)
   logical := [2]f64{100, 100}
   logical[axis] = 0
   _, logical_err := status.split(logical, {100, 100}, present)
   testing.expect_value(t, logical_err, status.Split_Error.Suspended)
  }
 }
 sizes := []struct {logical: [2]f64, pixels: [2]int} {
  {{800, 600}, {800, 600}}, {{800, 600}, {1600, 1200}},
  {{800, 600}, {1200, 900}}, {{320, 40}, {640, 80}}, {{2, 2}, {2, 2}},
 }
 for size in sizes {
   logical, pixels := size.logical, size.pixels
   s, err := status.split(logical, pixels, true)
   testing.expect_value(t, err, status.Split_Error.None)
   testing.expect(t, s.seam >= 0 && s.seam < pixels.y)
   testing.expect(t, s.editor.height > 0 && s.bar.height > 0)
   testing.expect(t, s.editor.y + s.editor.height == s.bar.y)
   testing.expect(t, s.bar.y + s.bar.height == logical.y)
   no_bar, no_bar_err := status.split(logical, pixels, false)
   testing.expect_value(t, no_bar_err, status.Split_Error.None)
   testing.expect_value(t, no_bar.seam, pixels.y)
   testing.expect_value(t, no_bar.bar.height, f64(0))
 }
}

// Formatting is byte preserving even for prompts longer than the presenter's
// eventual raster budget; the formatter itself must not truncate borrowed text.
@(test)
long_prompt_and_message_precedence :: proc(t: ^testing.T) {
 text: [900]u8
 for &b in text { b = 'x' }
 text[897] = 0xe7
 text[898] = 0x8c
 text[899] = 0xab
 value := status.line(vim.Snapshot{label = "INSERT", has_prompt = true,
  prompt_kind = .Search_Backward, prompt_text = string(text[:]),
  has_message = false, message = "stale", pending = "12d"})
 testing.expect(t, value.prompt)
 testing.expect_value(t, value.message, "")
 testing.expect_value(t, value.pending, "12d")
 buf: [901]u8
 n, ok := status.write_left(value, buf[:])
 testing.expect(t, ok)
 testing.expect_value(t, n, 901)
 testing.expect_value(t, buf[0], u8('?'))
 testing.expect_value(t, string(buf[1:]), string(text[:]))
}

// Each prompt prefix must be included in the atomic capacity calculation.
@(test)
prompt_capacity_boundaries :: proc(t: ^testing.T) {
 cases := []struct {kind: vim.Prompt_Kind, expected: string} {
  {.Ex, ":猫"}, {.Search_Forward, "/猫"}, {.Search_Backward, "?猫"},
 }
 for c in cases {
  value := status.line(vim.Snapshot{has_prompt = true, prompt_kind = c.kind, prompt_text = "猫"})
  for capacity in 0..<len(c.expected) {
   buf: [8]u8
   for &byte in buf { byte = 0xa5 }
   n, ok := status.write_left(value, buf[:capacity])
   testing.expect(t, !ok && n == 0)
   for byte in buf { testing.expect_value(t, byte, u8(0xa5)) }
  }
  buf: [8]u8
  n, ok := status.write_left(value, buf[:len(c.expected)])
  testing.expect(t, ok)
  testing.expect_value(t, string(buf[:n]), c.expected)
 }
}

// The Rust reference specifies opaque neutral gray colors. Check production
// values; these text/background pairs also exceed 4.5:1 in linear sRGB.
@(test)
reference_theme :: proc(t: ^testing.T) {
 theme := status.default_theme()
 colors := [7][4]f32{theme.background, theme.border, theme.text, theme.badge_bg,
  theme.badge_text, theme.message_text, theme.pending_text}
 expected := [7]f32{0.12, 0.28, 0.90, 0.25, 0.95, 0.80, 0.90}
 for color, i in colors {
  testing.expect_value(t, color, [4]f32{expected[i], expected[i], expected[i], 1})
 }
}

// Compute WCAG relative luminance from the production palette independently.
@(test)
theme_text_contrast :: proc(t: ^testing.T) {
 theme := status.default_theme()
 pairs := [][2][4]f32{{theme.text, theme.background},
  {theme.message_text, theme.background}, {theme.pending_text, theme.background},
  {theme.badge_text, theme.badge_bg}}
 for pair in pairs {
  luminance: [2]f64
  for color, i in pair {
   weights := [3]f64{0.2126, 0.7152, 0.0722}
   for weight, channel in weights {
    c := f64(color[channel])
    linear := c / 12.92
    if c > 0.04045 { linear = math.pow((c + 0.055) / 1.055, 2.4) }
    luminance[i] += weight * linear
   }
  }
  ratio := (max(luminance[0], luminance[1]) + 0.05) / (min(luminance[0], luminance[1]) + 0.05)
  testing.expect(t, ratio >= 4.5)
 }
}

// For tall integral targets, the reference bar occupies exactly 25 logical
// pixels; its projected seam is exact at integral scales.
@(test)
geometry_integral_scale_grid :: proc(t: ^testing.T) {
 for height in 100..=110 {
  for width in 30..=35 {
   for scale in 1..=3 {
    logical := [2]f64{f64(width), f64(height)}
    pixels := [2]int{width * scale, height * scale}
    actual, err := status.split(logical, pixels, true)
    testing.expect_value(t, err, status.Split_Error.None)
    testing.expect_value(t, actual.seam, (height - 25) * scale)
    testing.expect_value(t, actual.editor.height, f64(height - 25))
    testing.expect_value(t, actual.bar.height, f64(25))
   }
  }
 }
}

// Independent pixel-center expectations for fractional backing scales and
// tiny heights, including the one-pixel target and resize transitions.
@(test)
geometry_fractional_and_tiny_vectors :: proc(t: ^testing.T) {
 cases := []struct {logical: [2]f64, pixels: [2]int, seam: int} {
  {{100, 100}, {125, 125}, 94},
  {{100, 100}, {150, 150}, 112},
  {{100, 100}, {175, 175}, 131},
  {{100, 20}, {150, 30}, 7},
  {{100, 2}, {100, 2}, 0},
  {{100, 1}, {100, 1}, 0},
 }
 for c in cases {
  actual, err := status.split(c.logical, c.pixels, true)
  testing.expect_value(t, err, status.Split_Error.None)
  testing.expect_value(t, actual.seam, c.seam)
  testing.expect_value(t, actual.editor.y + actual.editor.height, actual.bar.y)
  testing.expect_value(t, actual.bar.y + actual.bar.height, c.logical.y)
 }
}

// The public API must reject use before initialization without acquiring leases.
@(test)
presenter_uninitialized_contract :: proc(t: ^testing.T) {
 p: status.Presenter
 ticket: status.Ticket
 testing.expect_value(t, status.destroy(nil), status.Error.Not_Ready)
 testing.expect_value(t, status.destroy(&p), status.Error.Not_Ready)
 testing.expect_value(t, status.register(&p, ticket), status.Error.Not_Ready)
 testing.expect_value(t, status.cancel(&p, ticket), status.Error.Not_Ready)
 testing.expect_value(t, status.retire(&p, ticket), status.Error.Not_Ready)
 _, err := status.prepare_bar(&p, 0, vim.Snapshot{}, status.default_theme(), status.Split_Result{})
 testing.expect_value(t, err, status.Error.Not_Ready)
 _, emit_err := status.emit(&p, ticket, nil, nil)
 testing.expect_value(t, emit_err, status.Error.Not_Ready)
 testing.expect_value(t, status.cache_stats(nil), status.Cache_Stats{})
 testing.expect_value(t, status.cache_stats(&p), status.Cache_Stats{})
}

// Invalid initialization must not turn a zero-value presenter into a usable one.
@(test)
presenter_invalid_initialization :: proc(t: ^testing.T) {
 p: status.Presenter
 testing.expect_value(t, status.init(nil, nil, context.allocator), status.Error.Bad_Input)
 testing.expect_value(t, status.init(&p, nil, context.allocator), status.Error.Bad_Input)
 testing.expect_value(t, status.destroy(&p), status.Error.Not_Ready)
 testing.expect_value(t, status.cache_stats(&p), status.Cache_Stats{})
}

// Independently compute projected seams for a range of integral logical sizes
// and fractional pixel ratios, including heights smaller than the desired bar.
@(test)
geometry_projected_grid :: proc(t: ^testing.T) {
 for height in 4..=80 {
  for pixels_y in 2..=120 {
   logical := [2]f64{100, f64(height)}
   pixels := [2]int{100, pixels_y}
   actual, err := status.split(logical, pixels, true)
   testing.expect_value(t, err, status.Split_Error.None)
   edge := max(f64(height) - 25, f64(height) / 4)
   edge = min(edge, f64(height) * f64(pixels_y - 1) / f64(pixels_y))
   // Production narrows the common seam to f32 before projecting.
   edge = f64(f32(edge))
   expected := 0
   projected := (edge / f64(height)) * f64(pixels_y)
   for row in 0..<pixels_y {
    if f64(row) + 0.5 < projected { expected += 1 }
   }
   testing.expect_value(t, actual.seam, expected)
   testing.expect_value(t, actual.editor.y + actual.editor.height, actual.bar.y)
  }
 }
}

// Non-finite dimensions are rejected before any projection or conversion.
@(test)
geometry_nonfinite_inputs :: proc(t: ^testing.T) {
 values := []f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
 for value in values {
  for axis in 0..<2 {
   logical := [2]f64{100, 100}
   logical[axis] = value
   presence := []bool{false, true}
  for present in presence {
    _, err := status.split(logical, {100, 100}, present)
    testing.expect_value(t, err, status.Split_Error.Bad_Input)
   }
  }
 }
}

// A successful write must leave the destination outside its result untouched.
@(test)
formatter_preserves_destination_tail :: proc(t: ^testing.T) {
 cases := []vim.Snapshot{
  {label = ""},
  {label = "猫"},
  {has_prompt = true, prompt_kind = .Ex, prompt_text = ""},
  {has_prompt = true, prompt_kind = .Search_Forward, prompt_text = "abc"},
 }
 for snapshot in cases {
  buf: [32]u8
  for &byte in buf { byte = 0xa5 }
  n, ok := status.write_left(status.line(snapshot), buf[:])
  testing.expect(t, ok)
  for byte in buf[n:] { testing.expect_value(t, byte, u8(0xa5)) }
 }
}

// Without a Vim snapshot the complete drawable remains assigned to the editor.
@(test)
geometry_without_status_grid :: proc(t: ^testing.T) {
 for height in 1..=40 {
  for pixels_y in 1..=80 {
   logical := [2]f64{100, f64(height)}
   pixels := [2]int{150, pixels_y}
   result, err := status.split(logical, pixels, false)
   if pixels_y > 64 * height {
    testing.expect_value(t, err, status.Split_Error.Bad_Input)
    continue
   }
   testing.expect_value(t, err, status.Split_Error.None)
   testing.expect_value(t, result.seam, pixels_y)
   testing.expect_value(t, result.editor.x, f64(0))
   testing.expect_value(t, result.editor.y, f64(0))
   testing.expect_value(t, result.editor.width, logical.x)
   testing.expect_value(t, result.editor.height, logical.y)
   testing.expect_value(t, result.bar.width, f64(0))
   testing.expect_value(t, result.bar.height, f64(0))
  }
 }
}

// The status presenter has a bounded drawable; the no-status path retains
// the existing unrestricted editor behavior. Check the exact boundary.
@(test)
geometry_drawable_limit_boundary :: proc(t: ^testing.T) {
 for axis in 0..<2 {
  pixels := [2]int{100, 100}
  logical := [2]f64{100, 100}
  pixels[axis] = 16384
  logical[axis] = 16384
  _, err := status.split(logical, pixels, true)
  testing.expect_value(t, err, status.Split_Error.None)
  pixels[axis] = 16385
  logical[axis] = 16385
  _, err = status.split(logical, pixels, true)
  testing.expect_value(t, err, status.Split_Error.Limit)
  result, no_status_err := status.split(logical, pixels, false)
  testing.expect_value(t, no_status_err, status.Split_Error.None)
  testing.expect_value(t, result.seam, pixels.y)
 }
}

// Both backing scales are independently bounded, with the limit inclusive,
// regardless of whether the status bar is present.
@(test)
geometry_backing_scale_limit :: proc(t: ^testing.T) {
 for axis in 0..<2 {
  presence := []bool{false, true}
  for present in presence {
   pixels := [2]int{100, 100}
   pixels[axis] = 6400
   result, err := status.split({100, 100}, pixels, present)
   testing.expect_value(t, err, status.Split_Error.None)
   testing.expect_value(t, result.scale[axis], f64(64))
   pixels[axis] = 6401
   _, err = status.split({100, 100}, pixels, present)
   testing.expect_value(t, err, status.Split_Error.Bad_Input)
  }
 }
}
