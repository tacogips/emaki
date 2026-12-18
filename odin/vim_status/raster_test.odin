#+test
package vim_status

import "core:testing"
import "core:mem"
import "base:runtime"
import text "../../vendor/gekko/text"

@(test)
test_raster_candidate_owns_bitmap :: proc(t: ^testing.T) {
 key: Cache_Key
 label: string = "-- NORMAL --"
 copy(key.text[:], transmute([]u8)label)
 key.length = len("-- NORMAL --")
 key.color = {1, 1, 1, 1}
 key.scale = {1, 1}
 counts: Raster_Counts
 result, err := raster_candidate(&key, context.allocator, &counts)
 testing.expect_value(t, err, text.Error.None)
 testing.expect_value(t, counts.line_builds, u64(1))
 testing.expect_value(t, counts.rasterizations, u64(1))
 if err != .None { return }
 defer text.bitmap_destroy(&result.bitmap)
 testing.expect(t, result.bitmap.width > 0 && result.bitmap.height > 0)
 testing.expect_value(t, string(result.actual.bytes[:result.actual.length]), "-- NORMAL --")
 testing.expect(t, result.metrics.advance > 0 && !result.replaced)
}

@(test)
test_status_allocator_counts_owned_bitmap :: proc(t: ^testing.T) {
 store := Page_Store{upstream = context.allocator}
 store.allocator = mem.Allocator{procedure = status_allocator, data = &store}
 key: Cache_Key
 key.text[0] = 'x'
 key.length = 1
 key.color = {1, 1, 1, 1}
 key.scale = {1, 1}
 result, err := raster_candidate(&key, store.allocator)
 testing.expect_value(t, err, text.Error.None)
 if err != .None { return }
 testing.expect(t, store.allocations > store.frees)
 text.bitmap_destroy(&result.bitmap)
 testing.expect_value(t, store.allocations, store.frees)
}

@(private)
reject_alloc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
 return nil, .Out_Of_Memory
}

// The page admission path must preserve the allocator failure for the public
// presenter; no page or texture may be published on that failure.
// Bitmap pixels are the production pre-upload values: red ink must land in
// the red channel, blue ink in the blue channel, with transparent ground.
@(test)
test_raster_bitmap_ink_pixels :: proc(t: ^testing.T) {
 cases := [2]struct{color: [4]f32, index: int}{{color = {1, 0, 0, 1}, index = 2}, {color = {0, 0, 1, 1}, index = 0}}
 for ink in cases {
  channel := ink.index
  key: Cache_Key
  copy(key.text[:], transmute([]u8)string("-- NORMAL --"))
  key.length = len("-- NORMAL --")
  key.color = ink.color
  key.scale = {1, 1}
  result, err := raster_candidate(&key, context.allocator)
  testing.expect_value(t, err, text.Error.None)
  if err != .None { continue }
  defer text.bitmap_destroy(&result.bitmap)
  bm := &result.bitmap
  testing.expect(t, bm.width > 0 && bm.height > 0 && bm.stride >= bm.width * 4 && len(bm.pixels) >= bm.stride * bm.height)
  ink_pixels, other_pixels, max_alpha := 0, 0, 0
  for y in 0..<bm.height {
   for x in 0..<bm.width {
    px := bm.pixels[y*bm.stride+x*4:(y*bm.stride+x*4)+4]
    if int(px[3]) > max_alpha { max_alpha = int(px[3]) }
    if px[3] == 0 { continue }
    ink_pixels += 1
    for c in 0..<3 { if c != channel && px[c] > px[channel] { other_pixels += 1 } }
   }
  }
  testing.expect(t, ink_pixels > 0 && ink_pixels < bm.width * bm.height)
  testing.expect(t, max_alpha > 0 && other_pixels == 0)
 }
}

@(test)
test_page_reports_allocation_failure :: proc(t: ^testing.T) {
 key: Cache_Key
 key.text[0] = 'x'
 key.length = 1
 key.color = {1, 1, 1, 1}
 key.scale = {1, 1}
 store := Page_Store{allocator = {procedure = reject_alloc}}
 testing.expect(t, !page_replace(&store, 0, &key))
 testing.expect_value(t, store.error, Page_Error.Allocation)
 testing.expect(t, store.textures[0].tex == nil)
}
