#+build darwin
#+test
package terminal_view

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "../../document"
import text "../../../vendor/gekko/text"
import "../../../vendor/gekko/ime"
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

// E9: a failed live IME concatenation publishes nothing. The checked row
// source refuses, the core tail/revision/selection are untouched, no stale
// entry for the prompt row becomes a hit, and the retry joins the live text.
@(test)
emphasis_fault_live_ime_concat :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	// Insert before starting the projection: proj_changed rejects marks
	// whose revision no longer matches the projection snapshot.
	term.session_insert_text(&g.s, "abc")
	if !testing.expect(t, view_proj_start(v)) {return}
	p := view_ime_session(v)
	if !testing.expect(t, ime.mark_text(p, "日", ime.Range{1, 0}, ime.MISSING) == .None) {return}
	testing.expect(t, v.proj.composing)
	rev := term.session_revision(&g.s)
	sel := term.session_selection(&g.s)
	row := document.document_line_at_offset(term.session_document(&g.s), term.session_prompt_start(&g.s))
	f := Row_Fault{backing = v.allocator}
	v.allocator = {procedure = row_fault_proc, data = &f}
	f.countdown, f.hit = 1, false // the strings.concatenate in the checked source
	src, _, _, ok := view_row_source_checked(v, row)
	f.countdown = 0
	v.allocator = f.backing
	testing.expect(t, f.hit && !ok && src == "")
	testing.expect_value(t, term.session_input(&g.s), "lsabc")
	testing.expect_value(t, term.session_revision(&g.s), rev)
	testing.expect(t, term.session_selection(&g.s) == sel)
	// Retry through the real cache path: the joined live source is shaped.
	src2, _, owned2, ok2 := view_row_source_checked(v, row)
	testing.expect(t, ok2 && strings.contains(src2, "日"))
	if owned2 {delete(src2, v.allocator)}
	e := view_row_entry(v, row)
	testing.expect(t, e != nil && e.line_ok && strings.contains(e.src, "日"))
	// The composition survived the refusal and can still cancel cleanly.
	ime.cancel(p)
	testing.expect(t, !v.proj.composing)
}

// E9: walking every allocation of a cold encode (row entries, cache/labels
// map growth, quads and draws storage growth) never submits a partial
// frame: failures clear both lists, leave frames_encoded untouched, and
// the next attempt succeeds with the fault never fired. Minimal container
// capacities are installed first so a single small cold encode genuinely
// grows every container (factory-capacity growth in one encode is proven
// separately by emphasis_fault_encode_exceeds_factory_capacities). The
// cache is reset cleanly (release + settled collect) before every attempt
// so each walk step faults the same cold allocation sequence.
@(test)
emphasis_fault_encode_allocations_submit_nothing_partial :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	backing := v.allocator
	view_release_rows(v)
	view_collect(v, window.Gpu_Snapshot{settled = true})
	view_drop_labels(v, true)
	testing.expect_value(t, len(v.cache), 0)
	testing.expect_value(t, len(v.labels), 0)
	delete(v.cache)
	v.cache = make(map[uint]^Row_Entry, 2, backing)
	delete(v.labels)
	v.labels = make(map[string]^Label, 2, backing)
	delete(v.quads)
	v.quads = make(type_of(v.quads), 0, 2, backing)
	delete(v.draws)
	v.draws = make(type_of(v.draws), 0, 2, backing)
	f := Row_Fault{backing = backing}
	v.allocator = {procedure = row_fault_proc, data = &f}
	encoded := v.stats.frames_encoded
	rejected := v.stats.frames_rejected
	succeeded := false
	for at in 1 ..= 900 {
		// Clean cold reset: no entry retained from the previous attempt may
		// satisfy this attempt's lookups.
		view_release_rows(v)
		view_collect(v, window.Gpu_Snapshot{settled = true})
		testing.expect_value(t, len(v.cache), 0)
		f.countdown, f.hit = at, false
		ok := encode_unsubmitted(t, &g)
		f.countdown = 0
		if ok {
			testing.expectf(t, !f.hit, "succeeding cold encode still faulted at %d", at)
			succeeded = true
			break
		}
		testing.expectf(t, f.hit, "encode failure at %d without firing the fault", at)
		testing.expect_value(t, v.stats.frames_encoded, encoded)
		testing.expect_value(t, len(v.quads), 0)
		testing.expect_value(t, len(v.draws), 0)
	}
	v.allocator = backing
	testing.expect(t, succeeded, "cold encode eventually succeeds")
	testing.expect_value(t, v.stats.frames_encoded, encoded + 1)
	testing.expect(t, v.stats.frames_rejected > rejected, "failed attempts were counted as rejected")
	// Growth really happened past the installed minimal capacities.
	testing.expectf(t, len(v.cache) > 2, "cache map grew: len=%d", len(v.cache))
	testing.expectf(t, len(v.labels) > 2, "labels map grew: len=%d", len(v.labels))
	testing.expectf(t, cap(v.quads) > 2, "quads grew: cap=%d", cap(v.quads))
	testing.expectf(t, cap(v.draws) > 2, "draws grew: cap=%d", cap(v.draws))
	fmt.printf("emphasis_fault_growth cache=%d labels=%d quads_cap=%d draws_cap=%d\n", len(v.cache), len(v.labels), cap(v.quads), cap(v.draws))
	// Cache coherence after the walk: every retained entry is usable geometry.
	for _, e in v.cache {
		testing.expect(t, e.line_ok && !e.invalid)
	}
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
}

// E9: one tall encode exceeds every factory initial capacity (cache map 64,
// labels map 16 via the label test, quads 256, draws 128) with real rows:
// 160 rows of eight ANSI-background segments each, all visible at once.
@(test)
emphasis_fault_encode_exceeds_factory_capacities :: proc(t: ^testing.T) {
	sb := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 160 {
		strings.write_string(&sb, "\x1b[41mAA\x1b[42mBB\x1b[43mCC\x1b[44mDD\x1b[45mEE\x1b[46mFF\x1b[101mGG\x1b[102mHH\x1b[0m row\n")
	}
	g: Rig
	if !rig_open(t, &g, transcript = strings.to_string(sb)) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, 3200, 1); !ok {return}
	testing.expectf(t, len(v.cache) > 64, "cache entries=%d tol=>64", len(v.cache))
	testing.expectf(t, len(v.quads) > 256, "quads=%d tol=>256", len(v.quads))
	testing.expectf(t, len(v.draws) > 128, "draws=%d tol=>128", len(v.draws))
	fmt.printf("emphasis_fault_factory cache=%d quads=%d draws=%d rows=%d\n", len(v.cache), len(v.quads), len(v.draws), view_rows(v))
}

// E9: label allocation (header and Hop vocabularies share view_label) fails
// cleanly: nil result, no map growth, no partial submission, retry succeeds.
// Distinct Hop-slot labels first grow the labels map past its factory
// capacity of 16; a fault walk over a new Hop label and over a live Hop
// encode (hop_prepare allocates digit labels) rejects whole frames; a
// header mode change under the same walk rejects the whole frame too.
@(test)
emphasis_fault_label_allocations :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	// Grow the labels map past the factory capacity of 16 with distinct
	// Hop-slot labels (the same slot hop_prepare allocates digit labels in).
	for i in 0 ..< 20 {
		key := strings.concatenate({"hop-fault-label-", fmt_i(i)}, context.temp_allocator)
		testing.expectf(t, view_label(v, key, .Hop) != nil, "hop label %d created", i)
	}
	testing.expectf(t, len(v.labels) > 16, "labels map grew past factory cap: len=%d tol=>16", len(v.labels))
	fmt.printf("emphasis_fault_labels grown_len=%d\n", len(v.labels))
	f := Row_Fault{backing = v.allocator}
	v.allocator = {procedure = row_fault_proc, data = &f}
	labels_before := len(v.labels)
	made := false
	for at in 1 ..= 64 {
		f.countdown, f.hit = at, false
		l := view_label(v, "hop-fault-new", .Hop)
		f.countdown = 0
		if l != nil {
			testing.expectf(t, !f.hit, "succeeding hop label still faulted at %d", at)
			made = true
			break
		}
		testing.expectf(t, f.hit, "hop label failure at %d without firing", at)
		testing.expect_value(t, len(v.labels), labels_before)
	}
	v.allocator = f.backing
	testing.expect(t, made, "hop label allocation eventually succeeds")
	// Live Hop encode: hop_prepare allocates its digit labels here. A fault
	// in preparation rejects the whole frame (and cancels Hop by design);
	// a fault elsewhere leaves Hop retryable. Either way nothing partial
	// submits, and a fresh capture afterwards paints its badges.
	term.session_insert_text(&g.s, "alpha beta gamma delta epsilon zeta eta theta")
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	term.session_key(&g.s, "escape", false)
	testing.expect_value(t, view_hop_start(v, .Word), Hop_Outcome.Started)
	v.allocator = {procedure = row_fault_proc, data = &f}
	encoded := v.stats.frames_encoded
	done := false
	for at in 1 ..= 600 {
		// A preparation fault cancels the capture, so restart Hop (on the
		// unfaulted allocator) before each attempt: every walk step must
		// encode a live Hop frame, never a degraded non-Hop frame.
		if !v.hop_active {
			v.allocator = f.backing
			testing.expect_value(t, view_hop_start(v, .Word), Hop_Outcome.Started)
			v.allocator = {procedure = row_fault_proc, data = &f}
		}
		f.countdown, f.hit = at, false
		ok := encode_unsubmitted(t, &g)
		f.countdown = 0
		if ok && f.hit {
			// The fault fired in a tolerated post-encode allocation
			// (e.g. eviction after the composite): the frame encoded
			// whole, but this countdown is not yet past every faultable
			// allocation. Rebaseline and keep walking.
			encoded = v.stats.frames_encoded
			continue
		}
		if ok {
			done = true
			break
		}
		testing.expectf(t, f.hit, "hop encode failure at %d without firing", at)
		testing.expect_value(t, v.stats.frames_encoded, encoded)
		testing.expect_value(t, len(v.quads), 0)
		testing.expect_value(t, len(v.draws), 0)
	}
	v.allocator = f.backing
	testing.expect(t, done, "hop encode eventually succeeds")
	if !v.hop_active {
		// A preparation fault cancelled the capture; recapture cleanly.
		testing.expect_value(t, view_hop_start(v, .Word), Hop_Outcome.Started)
	}
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	testing.expect(t, v.hop_active && fault_hop_label_drawn(v), "hop badges drawn after fault walk")
	view_hop_cancel(v)
	// Header: entering Normal needs a new mode label during encode.
	term.session_key(&g.s, "escape", false)
	v.allocator = {procedure = row_fault_proc, data = &f}
	encoded = v.stats.frames_encoded
	done = false
	for at in 1 ..= 600 {
		f.countdown, f.hit = at, false
		ok := encode_unsubmitted(t, &g)
		f.countdown = 0
		if ok && f.hit {
			encoded = v.stats.frames_encoded
			continue
		}
		if ok {
			done = true
			break
		}
		testing.expectf(t, f.hit, "header encode failure at %d without firing", at)
		testing.expect_value(t, v.stats.frames_encoded, encoded)
		testing.expect_value(t, len(v.quads), 0)
		testing.expect_value(t, len(v.draws), 0)
	}
	v.allocator = f.backing
	testing.expect(t, done, "header encode eventually succeeds")
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	testing.expect(t, fault_header_drawn(v, "TERM: "))
}

// E9: composite rejection is permanent, not deferrable: an unready painter
// at encode time submits nothing, clears both lists and counts one rejection;
// restoring the painter recovers on the next frame.
@(test)
emphasis_fault_composite_rejection :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	encoded := v.stats.frames_encoded
	rejected := v.stats.frames_rejected
	ready := v.painter.ready
	v.painter.ready = false
	ok := encode_unsubmitted(t, &g)
	v.painter.ready = ready
	testing.expect(t, !ok)
	testing.expect_value(t, v.failure, Frame_Failure.Encode)
	testing.expect_value(t, g.v.stats.frames_encoded, encoded)
	testing.expect_value(t, g.v.stats.frames_rejected, rejected + 1)
	testing.expect_value(t, len(v.quads), 0)
	testing.expect_value(t, len(v.draws), 0)
	if _, ok2 := render(t, &g, LW, LH, 1); !ok2 {return}
	testing.expect_value(t, v.failure, Frame_Failure.None)
}

// E9: pin refusal precedes raster/upload. With the retire list full, a stale
// entry refuses in entry_retire_sprites before any raster call is counted;
// after a settled collection the same entry rasterizes exactly once.
@(test)
emphasis_fault_pin_refusal_precedes_raster :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {return}
	defer rig_close(t, &g)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	r, found := locate(&g, ROW_NEEDLES[2])
	if !testing.expect(t, found) {return}
	e := r.e
	v.retire_cap = 1
	filler := text.Sprite{ready = true, width = 1}
	testing.expect(t, retire_sprite(v, &filler))
	view_retire_sprites(v, 0) // every image refuses: cap is full
	testing.expect(t, !e.sprite_ok)
	before := v.stats
	testing.expect(t, !entry_ensure_sprites(v, e))
	testing.expect_value(t, v.stats.rows_rasterized, before.rows_rasterized)
	testing.expect_value(t, v.stats.row_upload_attempts, before.row_upload_attempts)
	testing.expect_value(t, v.stats.sprites_made, before.sprites_made)
	testing.expect_value(t, v.failure, Frame_Failure.Retained)
	testing.expect_value(t, view_collect(v, window.Gpu_Snapshot{settled = true}), 1)
	if !testing.expect(t, entry_ensure_sprites(v, e)) {return}
	testing.expect(t, e.sprite_ok && e.sprite.texture != nil)
	testing.expect_value(t, v.stats.rows_rasterized - before.rows_rasterized, u64(1))
}

@(private = "file")
fmt_i :: proc(n: int) -> string {
	buf: [12]u8
	i := len(buf)
	x := n
	if x == 0 {return "0"}
	for x > 0 {
		i -= 1
		buf[i] = u8('0' + x % 10)
		x /= 10
	}
	s, _ := strings.clone(string(buf[i:]), context.temp_allocator)
	return s
}

@(private = "file")
fault_hop_label_drawn :: proc(v: ^View) -> bool {
	for key, label in v.labels {
		if len(key) < 2 || key[len(key)-1] != u8(Label_Slot.Hop) + '0' {continue}
		if len(key) != 3 {continue} // single hop digit char + slot suffix
		for draw in v.draws {
			if draw.sprite == &label.sprite {return true}
		}
	}
	return false
}

@(private = "file")
fault_header_drawn :: proc(v: ^View, prefix: string) -> bool {
	for key, label in v.labels {
		if !strings.has_prefix(key, prefix) {continue}
		for draw in v.draws {
			if draw.sprite == &label.sprite {return true}
		}
	}
	return false
}
