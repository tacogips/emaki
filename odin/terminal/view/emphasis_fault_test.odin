#+build darwin
#+test
package terminal_view

import "base:runtime"
import "core:testing"
import term ".."
import window "../../../vendor/gekko/window"

@(private = "file")
Row_Fault :: struct {
	backing: runtime.Allocator,
	countdown: int,
	hit: bool,
}

@(private = "file")
row_fault_proc :: proc(
	data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
	old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	f := (^Row_Fault)(data)
	if size > 0 && f.countdown > 0 {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			f.countdown -= 1
			if f.countdown == 0 {
				f.hit = true
				return nil, .Out_Of_Memory
			}
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
emphasis_fault_retries :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {return}
	v := &g.v
	f := Row_Fault{backing = v.allocator}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	r, found := locate(&g, ROW_NEEDLES[3])
	if !testing.expect(t, found) {return}
	row := r.e.row
	v.allocator = {procedure = row_fault_proc, data = &f}
	// A failed key snapshot must leave the old owner intact but invalid.
	old := r.e.sprite.texture
	n := len(v.cache)
	f.countdown = 1
	view_release_rows(v)
	if !testing.expect(t, f.hit && len(v.cache) == n && r.e.invalid && r.e.sprite.texture == old) {return}
	testing.expect(t, !entry_ensure_sprites(v, r.e))
	view_release_rows(v)
	view_collect(v, window.Gpu_Snapshot{settled = true})
	if !testing.expect_value(t, len(v.cache), 0) {return}

	// Walk every required allocation up to the first successful shape. No
	// failed partial entry may become visible to the next lookup.
	e: ^Row_Entry
	for at in 1 ..= 64 {
		f.countdown, f.hit = at, false
		e = view_row_entry(v, row)
		f.countdown = 0
		if !f.hit {break}
		if !testing.expectf(t, e == nil && len(v.cache) == 0, "partial row on allocation %d", at) {return}
	}
	if !testing.expect(t, e != nil && e.line_ok && !e.sprite_ok) {return}
	before := v.stats
	for at in 1 ..= 2 {
		f.countdown, f.hit = at, false
		testing.expect(t, !entry_ensure_sprites(v, e) && f.hit)
		testing.expect(t, !e.sprite_ok && !sprite_live(e.sprite) && e.line_ok)
		testing.expect_value(t, v.stats.row_upload_attempts, before.row_upload_attempts)
		testing.expect_value(t, v.stats.rows_rasterized - before.rows_rasterized, u64(at-1))
	}
	testing.expect_value(t, v.stats.row_raster_failures - before.row_raster_failures, u64(1))
	// The real uploader rejects an unready painter before creating a texture.
	ready := v.painter.ready
	v.painter.ready = false
	failed := !entry_ensure_sprites(v, e)
	v.painter.ready = ready
	testing.expect(t, failed && !e.sprite_ok && !sprite_live(e.sprite))
	testing.expect_value(t, v.stats.row_upload_failures - before.row_upload_failures, u64(1))
	testing.expect_value(t, v.stats.sprites_made, before.sprites_made)
	testing.expect(t, entry_ensure_sprites(v, e) && e.sprite_ok && e.sprite.texture != nil)
	testing.expect_value(t, v.stats.sprites_made - before.sprites_made, u64(1))
	testing.expect(t, view_row_entry(v, row) == e)
}

@(test)
emphasis_signature_collision :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {return}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	r, found := locate(&g, ROW_NEEDLES[2])
	if !testing.expect(t, found) {return}
	v, e := &g.v, r.e
	row := e.row
	spans := term.session_spans(&g.s)
	for &sp in spans {
		if sp.from >= r.off && sp.to <= r.to {sp.pen.attrs -= {.Italic}}
	}
	// Force the quick key to agree despite stale projected attributes.
	e.sig = row_signature(spans, e.from, len(e.src), v.blink_on, -1, -1)
	before := v.stats
	rebuilt := view_row_entry(v, row)
	if !testing.expect(t, rebuilt != nil && !rebuilt.sprite_ok) {return}
	testing.expect_value(t, v.stats.rows_shaped - before.rows_shaped, u64(1))
	testing.expect_value(t, v.stats.sprites_retired - before.sprites_retired, u64(1))
	for piece in rebuilt.pieces {testing.expect(t, !piece.style.italic)}
	testing.expect(t, entry_ensure_sprites(v, rebuilt))
	testing.expect_value(t, v.stats.row_raster_styled - before.row_raster_styled, u64(1))
	testing.expect_value(t, v.stats.row_raster_emphasized, before.row_raster_emphasized)
}
