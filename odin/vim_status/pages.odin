package vim_status

import measure "../controls/measure"
import "core:mem"
import atlas "../../vendor/gekko/atlas"
import text "../../vendor/gekko/text"

// Page facts outlive the temporary bitmap. A reader-protected page is immutable.
@(private)
Page :: struct {
 metrics: text.Metrics,
 cap: int,
 actual: Bounded_Text,
 replaced: bool,
 left, top, width, height: int,
}
@(private)
Page_Error :: enum { None, Allocation, Text, Limit, Texture, Upload }
@(private)
Raster_Counts :: struct { line_builds, rasterizations: u64 }
@(private)
Page_Store :: struct {
 pipeline: ^atlas.Pipeline,
 allocator: mem.Allocator,
 upstream: mem.Allocator,
 allocations, frees: u64,
 textures: [16]atlas.Texture,
 pages: [16]Page,
 error: Page_Error,
 counts: Raster_Counts,
 caps: measure.Caps,
 uploads: u64,
}

// Count successful allocation ownership changes made through the supplied
// allocator. In-place resizes do not create or release an allocation.
@(private)
status_allocator :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
 store := (^Page_Store)(data)
 result, err := store.upstream.procedure(store.upstream.data, mode, size, alignment, old, old_size, loc)
 if err == .None {
  #partial switch mode {
  case .Alloc, .Alloc_Non_Zeroed:
   if raw_data(result) != nil { cache_count(&store.allocations) }
  case .Free:
   if old != nil { cache_count(&store.frees) }
  case .Resize, .Resize_Non_Zeroed:
   if raw_data(result) != old {
    if old != nil { cache_count(&store.frees) }
    if raw_data(result) != nil { cache_count(&store.allocations) }
   }
  }
 }
 return result, err
}

// The index is invalidated before this callback and published only on success.
@(private)
page_replace :: proc(user: rawptr, page: int, key: ^Cache_Key) -> bool {
 if user == nil || key == nil || page < 0 || page >= 16 { return false }
 store := (^Page_Store)(user)
 atlas.release(&store.textures[page])
 store.pages[page] = {}
 raster, err := raster_candidate(key, store.allocator, &store.counts)
 if err != .None {
  store.error = .Text
  if err == .Too_Large { store.error = .Limit }
  if err == .Allocation { store.error = .Allocation }
  return false
 }
 defer text.bitmap_destroy(&raster.bitmap)
 bm := &raster.bitmap
 if bm.width <= 0 || bm.height <= 0 || bm.width > 16384 || bm.height > 16384 || bm.width > (2 * 1024 * 1024) / 4 / bm.height || bm.stride < bm.width * 4 || len(bm.pixels) < bm.width * 4 || bm.height - 1 > (len(bm.pixels) - bm.width * 4) / bm.stride {
  store.error = .Limit
  return false
 }
 cap, cap_err := measure.caps_get(&store.caps, "", STATUS_FONT_SIZE, key.scale, allocator = store.allocator)
 if cap_err != .None {
  store.error = .Allocation
  return false
 }
 if atlas.create(store.pipeline, &store.textures[page], {bm.width, bm.height}) != .None {
  store.error = .Texture
  return false
 }
 if atlas.upload(store.pipeline, &store.textures[page], {0, 0, bm.width, bm.height}, bm.pixels, 0, bm.stride) != .None {
  atlas.release(&store.textures[page])
  store.error = .Upload
  return false
 }
 cache_count(&store.uploads)
 store.pages[page] = {metrics = raster.metrics, cap = cap, actual = raster.actual, replaced = raster.replaced, left = bm.left, top = bm.top, width = bm.width, height = bm.height}
 return true
}
