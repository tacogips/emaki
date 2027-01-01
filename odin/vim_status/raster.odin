package vim_status

import "core:mem"
import text "../../vendor/gekko/text"

STATUS_FONT_SIZE :: 14.0

// A successful result owns one bitmap. The caller destroys it after upload.
// The input key remains the cache identity even when rasterization shortens ink.
@(private)
Raster_Result :: struct {
 bitmap: text.Bitmap,
 metrics: text.Metrics,
 actual: Bounded_Text,
 replaced: bool,
}

@(private)
raster_candidate :: proc(key: ^Cache_Key, allocator: mem.Allocator, counts: ^Raster_Counts = nil) -> (Raster_Result, text.Error) {
 if key == nil || key.length <= 0 || key.length > len(key.text) { return {}, .Bad_Input }
 current: Bounded_Text
 current.length = key.length
 copy(current.bytes[:], key.text[:key.length])
 replaced := false
 for {
  shaped: text.Line
  if counts != nil { cache_count(&counts.line_builds) }
  err := text.line_init(&shaped, string(current.bytes[:current.length]), "", STATUS_FONT_SIZE, allocator)
  if err != .None { return {}, err }
  metrics := text.line_metrics(&shaped)
  bitmap: text.Bitmap
  if counts != nil { cache_count(&counts.rasterizations) }
  err = text.rasterize(&bitmap, &shaped, key.color, key.scale, allocator, 2 * 1024 * 1024)
  text.line_destroy(&shaped)
  if err == .None {
   if text.bitmap_empty(&bitmap) {
    text.bitmap_destroy(&bitmap)
    return {}, .Native
   }
   return Raster_Result{bitmap = bitmap, metrics = metrics, actual = current, replaced = replaced}, .None
  }
  text.bitmap_destroy(&bitmap)
  if err != .Too_Large { return {}, err }
  next, fallback, ok := retry_text(current, key.suffix, key.badge)
  if !ok { return {}, .Too_Large }
  current = next
  replaced = replaced || fallback
 }
}
