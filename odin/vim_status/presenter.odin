package vim_status

import controls "../controls"
import "core:mem"
import "core:math"
import "../vim"
import gpu "../../vendor/gekko/gpu"
import atlas "../../vendor/gekko/atlas"
import text "../../vendor/gekko/text"

Error :: enum u8 { None, Bad_Input, Invalid_UTF8, Not_Ready, Busy, Invalid_Ticket, Wrong_Phase, Exhausted, Limit, Allocation, Text, Pipeline, Texture, Upload, Encode, Invariant }
Ticket :: struct { owner: ^Presenter, slot: int, generation: u64 }
Emitted_Run :: struct { role: Run_Role, bytes: [512]u8, length: int, truncated, replaced: bool, origin, size: [2]i32, scissor: [4]u32 }
Emit_Stats :: struct { seam: int, badge: bool, visible, draws: u64, count: int, runs: [4]Emitted_Run }
Cache_Stats :: struct { hits, misses, evictions, line_builds, rasterizations, uploads, allocations, frees: u64, valid_cells, live_textures, texel_bytes, reader_bits, occupied_leases: int }
@(private)
Frame :: struct { layout: Split_Result, quads: [3]gpu.Quad, quad_count: int, draws: [4]atlas.Draw, count: int, stats: Emit_Stats }
Presenter :: struct { renderer: ^gpu.Renderer, pipeline: atlas.Pipeline, store: Page_Store, cache: Cache_Index, leases: Lease_Table, frames: [4]Frame, ready: bool }

init :: proc(p: ^Presenter, r: ^gpu.Renderer, allocator: mem.Allocator) -> Error {
 if p == nil || r == nil || allocator.procedure == nil { return .Bad_Input }
 if p.ready { return .Busy }
 if !gpu.ready(r) { return .Not_Ready }
 if atlas.init(&p.pipeline, r) != .None { return .Pipeline }
 p.cache = {}
 p.store = {}
 p.renderer = r
 p.store.pipeline = &p.pipeline
 p.store.upstream = allocator
 p.store.allocator = {procedure = status_allocator, data = &p.store}
 p.ready = true
 return .None
}

@(private)
ticket_phase :: proc(p: ^Presenter, t: Ticket) -> (Lease_Phase, Error) {
 if p == nil || !p.ready { return .Free, .Not_Ready }
 if t.owner != p || t.slot < 0 || t.slot >= 4 || t.generation == 0 { return .Free, .Invalid_Ticket }
 l := &p.leases.slots[t.slot]
 if l.generation != t.generation { return .Free, .Invalid_Ticket }
 return l.phase, .None
}

register :: proc(p: ^Presenter, t: Ticket) -> Error {
 phase, err := ticket_phase(p, t); if err != .None { return err }
 if phase != .Emitted { return .Wrong_Phase }
 if !lease_advance(&p.leases, t.slot, t.generation, .Emitted, .Registered) { return .Invariant }
 return .None
}
cancel :: proc(p: ^Presenter, t: Ticket) -> Error {
 phase, err := ticket_phase(p, t); if err != .None { return err }
 if phase != .Ready && phase != .Emitted { return .Wrong_Phase }
 if !lease_release(&p.leases, t.slot, t.generation, phase) { return .Invariant }
 p.frames[t.slot] = {}
 return .None
}
retire :: proc(p: ^Presenter, t: Ticket) -> Error {
 phase, err := ticket_phase(p, t); if err != .None { return err }
 if phase != .Registered { return .Wrong_Phase }
 if !lease_release(&p.leases, t.slot, t.generation, phase) { return .Invariant }
 p.frames[t.slot] = {}
 return .None
}
destroy :: proc(p: ^Presenter) -> Error {
 if p == nil || !p.ready { return .Not_Ready }
 for l in p.leases.slots { if l.phase != .Free { return .Busy } }
 for &tex in p.store.textures { atlas.release(&tex) }
 atlas.destroy(&p.pipeline)
 p.renderer = nil; p.ready = false; p.store.pipeline = nil; p.store.allocator = {}; p.store.upstream = {}; p.store.pages = {}; p.cache.valid = {}; p.frames = {}
 return .None
}
cache_stats :: proc(p: ^Presenter) -> Cache_Stats {
 if p == nil { return {} }
 s := Cache_Stats{hits = p.cache.hits, misses = p.cache.misses, evictions = p.cache.evictions, line_builds = p.store.counts.line_builds, rasterizations = p.store.counts.rasterizations, uploads = p.store.uploads, allocations = p.store.allocations, frees = p.store.frees}
 for i in 0..<16 {
  if p.cache.valid[i] { s.valid_cells += 1 }
  if p.store.textures[i].tex != nil { s.live_textures += 1; s.texel_bytes += p.store.textures[i].size.x * p.store.textures[i].size.y * 4 }
  for j in 0..<4 { if p.leases.readers[i] & (u8(1) << u8(j)) != 0 { s.reader_bits += 1 } }
 }
 for l in p.leases.slots { if l.phase != .Free { s.occupied_leases += 1 } }
 return s
}

@(private)
pixel_rect :: proc(l: Split_Result, x0, y0, x1, y1: int) -> gpu.Rect {
 return {f64(x0) / l.scale.x, f64(y0) / l.scale.y, f64(x1-x0) / l.scale.x, f64(y1-y0) / l.scale.y}
}
@(private)
add_quad :: proc(f: ^Frame, x0, y0, x1, y1: int, color: [4]f32) {
 if x0 >= x1 || y0 >= y1 { return }
 r := pixel_rect(f.layout, x0, y0, x1, y1)
 f.quads[f.quad_count] = {bounds = r, clip = r, rgba = color}; f.quad_count += 1
}
@(private)
advance_pixels :: proc(m: text.Metrics, scale: f64) -> (int, bool) {
 v := m.advance * scale
 // Preserve the full advance for suffix anchoring; bar_cells independently
 // caps demands to the target width. Bound the conversion and later origin.
 if math.is_nan(v) || math.is_inf(v) || v < 0 || v > f64(max(i32)) { return 0, false }
 return int(math.ceil(v)), true
}
@(private)
suffix_pen :: proc(cell: Interval, advance: int) -> int {
 return min(cell.lo, cell.hi - advance)
}
prepare_bar :: proc(p: ^Presenter, slot: int, s: vim.Snapshot, theme: Theme, layout: Split_Result) -> (Ticket, Error) {
 if p == nil || !p.ready { return {}, .Not_Ready }
 if slot < 0 || slot >= 4 || !theme_valid(theme) { return {}, .Bad_Input }
 expected, se := split(layout.logical, layout.pixels, true)
 if se != .None || !layout.present || expected != layout { return {}, .Bad_Input }
 if p.leases.slots[slot].phase != .Free { return {}, .Busy }
 if p.leases.slots[slot].generation == max(u64) { return {}, .Exhausted }
 runs, ok := prepare_text(line(s)); if !ok { return {}, .Invalid_UTF8 }
 gen, acquired := lease_begin(&p.leases, slot); if !acquired { return {}, .Invariant }
 success := false
 defer if !success { _ = lease_release(&p.leases, slot, gen, .Preparing); p.frames[slot] = {} }
 f := &p.frames[slot]; f^ = {}; f.layout = layout; f.stats.seam = layout.seam
 bands, valid := bar_bands(layout.seam, layout.pixels.y, layout.scale.y)
 if !valid { return {}, .Bad_Input }
 add_quad(f, 0, layout.seam, layout.pixels.x, layout.pixels.y, theme.background)
 add_quad(f, 0, bands.border.lo, layout.pixels.x, bands.border.hi, theme.border)
 if bands.text.lo < bands.text.hi {
  keys: [4]Cache_Key; pages: [4]int
  for i in 0..<runs.count {
   run := &runs.runs[i]; key := &keys[i]
   key.length = run.text.length; copy(key.text[:], run.text.bytes[:key.length])
   key.suffix = run.role == .Body || run.role == .Pending; key.badge = run.role == .Badge
   key.scale = layout.scale
   #partial switch run.role {
   case .Badge: key.color = theme.badge_text
   case .Message: key.color = theme.message_text
   case .Pending: key.color = theme.pending_text
   case: key.color = theme.text
   }
  }
  p.store.error = .None
  if !cache_admit(&p.cache, &p.leases, slot, gen, keys[:runs.count], pages[:runs.count], page_replace, &p.store) {
   #partial switch p.store.error {
   case .Allocation: return {}, .Allocation
   case .Text: return {}, .Text
   case .Limit: return {}, .Limit
   case .Texture: return {}, .Texture
   case .Upload: return {}, .Upload
   case: return {}, .Invariant
   }
  }
  advances: [4]int
  left, pending := 0, 0
  for i in 0..<runs.count {
   advance, advance_ok := advance_pixels(p.store.pages[pages[i]].metrics, layout.scale.x)
   if !advance_ok { return {}, .Limit }
   advances[i] = advance
   #partial switch runs.runs[i].role {
   case .Badge: left += advances[i] + 2 * int(math.floor(4 * layout.scale.x + 0.5))
   case .Prefix, .Body: left += advances[i]
   case .Pending: pending = advances[i]
   case:
   }
  }
  cells, cells_ok := bar_cells(layout.pixels.x, layout.scale.x, left, pending)
  if !cells_ok { return {}, .Invariant }
  left_pen := cells.left.lo
  for i in 0..<runs.count {
   role := runs.runs[i].role; page := &p.store.pages[pages[i]]
   cell: Interval; pen: int
   switch role {
   case .Badge:
    cell = cells.left
    add_quad(f, cell.lo, bands.text.lo, cell.hi, bands.text.hi, theme.badge_bg)
    f.stats.badge = cell.lo < cell.hi
    pen = cell.lo + min(int(math.floor(4 * layout.scale.x + 0.5)), (cell.hi-cell.lo)/4)
   case .Prefix:
    cell = {left_pen, min(cells.left.hi, left_pen + advances[i])}; pen = cell.lo; left_pen = cell.hi
   case .Body:
    cell = {left_pen, cells.left.hi}; pen = suffix_pen(cell, advances[i])
   case .Message: cell = cells.message; pen = cell.lo
   case .Pending: cell = cells.pending; pen = suffix_pen(cell, advances[i])
   }
   if cell.lo >= cell.hi { continue }
   base := controls.baseline(f64(bands.text.lo)/layout.scale.y, f64(bands.text.hi-bands.text.lo)/layout.scale.y, {ascent = page.metrics.ascent, descent = page.metrics.descent, cap = page.cap}, layout.scale.y)
   y := math.floor(base * layout.scale.y + 0.5) + f64(page.top)
   x := f64(pen) + f64(page.left)
   if math.is_nan(x) || math.is_inf(x) || math.is_nan(y) || math.is_inf(y) || x < f64(min(i32)) || y < f64(min(i32)) || x + f64(page.width) > f64(max(i32)) || y + f64(page.height) > f64(max(i32)) || f64(layout.pixels.x-1)-x > f64(max(i32)) || f64(layout.pixels.y-1)-y > f64(max(i32)) { return {}, .Limit }
   d := atlas.Draw{page = u32(pages[i]), size = {i32(page.width), i32(page.height)}, origin = {i32(x), i32(y)}, scissor = {u32(cell.lo), u32(bands.text.lo), u32(cell.hi), u32(bands.text.hi)}}
   f.draws[f.count] = d
   out := &f.stats.runs[f.count]; out.role = role; out.bytes = page.actual.bytes; out.length = page.actual.length; out.truncated = runs.runs[i].text.truncated || page.actual.truncated; out.replaced = page.replaced; out.origin = d.origin; out.size = d.size; out.scissor = d.scissor
   f.count += 1
  }
 }
 f.stats.count = f.count
 if !lease_advance(&p.leases, slot, gen, .Preparing, .Ready) { return {}, .Invariant }
 success = true
 return Ticket{owner = p, slot = slot, generation = gen}, .None
}
emit :: proc(p: ^Presenter, t: Ticket, enc: ^gpu.Encoder, target: ^gpu.Target) -> (Emit_Stats, Error) {
 phase, err := ticket_phase(p, t); if err != .None { return {}, err }
 if phase != .Ready { return {}, .Wrong_Phase }
 f := &p.frames[t.slot]
 prepared, ae := atlas.preflight(&p.pipeline, enc, target, f.layout.pixels, p.store.textures[:], f.draws[:f.count])
 if ae != .None { return {}, .Encode }
 gpu.restore_full(enc, f.layout.pixels)
 qs: gpu.Encode_Stats
 gpu.emit_quads(p.renderer, enc, f.layout.logical, f.layout.pixels, f.quads[:f.quad_count], &qs)
 if qs.visible != u64(f.quad_count) { return {}, .Encode }
 gpu.restore_full(enc, f.layout.pixels)
 as: atlas.Stats
 if atlas.emit_prepared(&prepared, 0, f.count, &as) != .None || as.draws != u64(f.count) { return {}, .Encode }
 f.stats.visible = qs.visible; f.stats.draws = as.draws
 if !lease_advance(&p.leases, t.slot, t.generation, .Ready, .Emitted) { return {}, .Invariant }
 return f.stats, .None
}
