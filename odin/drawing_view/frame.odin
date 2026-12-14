#+build darwin
package drawing_view

// The slot lifecycle adapter: real Metal and Gekko work around the pure reducer in
// `lifecycle`. A slot changes state only through `lc.step`; preparation stages a private
// candidate first and encoding runs every check before the first encoder setter.

import lc "lifecycle"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

@(private)
ticket_ceiling :: proc "contextless" () -> u64 {
	when ODIN_TEST {
		if test_hooks.max_serial > 0 {return test_hooks.max_serial}
	}
	return max(u64)
}

@(private)
from_lc :: proc "contextless" (e: lc.Error) -> Error {
	return Error(u8(e))
}

// Prepares `f` for `input`. In Empty or Ready the new payload atomically replaces the old
// one and the slot is Ready (even for empty work). On any failure the slot, its payload
// and its serial are exactly as before. Held slots return Busy without work.
frame_prepare :: proc(f: ^Frame, painters: Painters, input: Prepare_Input, allocator := context.allocator) -> Error {
	if f == nil {return .Bad_Input}
	s := &f.storage
	// Held slots reject before any staging; a copy keeps the reducer the only judge.
	probe := s.slot
	if r := lc.step(&probe, lc.Input{op = .Prepare}, ticket_ceiling()); r.err != .None {return from_lc(r.err)}

	in_ := input
	cand, berr := build_payload(painters, &in_, allocator)
	r := lc.step(&s.slot, lc.Input{op = .Prepare, outcome = lc.Error(u8(berr))}, ticket_ceiling())
	if berr != .None {return berr}
	if r.err != .None {
		// Cannot happen: the probe passed on identical state. Never leak the candidate.
		payload_release(&cand)
		return from_lc(r.err)
	}
	if r.release_old {payload_release(&s.payload)}
	s.payload = cand
	return .None
}

// Everything that can be verified without touching the encoder.
@(private)
preflight :: proc(p: ^Payload, enc: ^MTL.RenderCommandEncoder, attachment: ^MTL.Texture, target: paths.Target) -> Error {
	if !p.live || !painters_ready(p.painters) {return .Not_Ready}
	r := p.painters.renderer
	if p.target != target {return .Stale}
	if r.device != p.device {return .Stale}
	if enc == nil || attachment == nil {return .Bad_Input}
	if enc->device() != p.device || attachment->device() != p.device {return .Metal}
	if int(attachment->width()) != target.pixels.x || int(attachment->height()) != target.pixels.y {return .Stale}
	if attachment->pixelFormat() != metal.PIXEL_FORMAT || attachment->sampleCount() != 1 {return .Metal}
	if attachment->textureType() != ._2D || .RenderTarget not_in attachment->usage() {return .Metal}

	// Ranges tile the typed arrays exactly, in order.
	q, dr, sp: int
	for rg in p.ranges {
		if rg.count < 1 || rg.first < 0 {return .Bad_Input}
		switch rg.kind {
		case .Quads:
			if rg.first != q || u64(rg.first) + u64(rg.count) > u64(len(p.quads)) {return .Bad_Input}
			q += rg.count
		case .Paths:
			if rg.first != dr || u64(rg.first) + u64(rg.count) > u64(len(p.draws)) {return .Bad_Input}
			dr += rg.count
		case .Sprites:
			if rg.first != sp || u64(rg.first) + u64(rg.count) > u64(len(p.text_draws)) {return .Bad_Input}
			sp += rg.count
		}
	}
	if q != len(p.quads) || dr != len(p.draws) || sp != len(p.text_draws) {return .Bad_Input}
	for quad in p.quads {
		if !metal.rect_valid(quad.bounds) || !metal.rect_valid(quad.clip) || !metal.color_valid(quad.rgba) {return .Bad_Input}
	}
	if e := paths.validate_draws(p.painters.paths_painter, target, p.draws[:]); e != .None {return paths_error(e)}
	if e := text.validate_draws(p.painters.text_painter, attachment, target.logical, p.text_draws[:]); e != .None {
		return text_error(e)
	}
	return .None
}

// Encodes the prepared frame into the host's active encoder. The attachment must be the
// single-sample 2D BGRA8Unorm color attachment of `target` with the full viewport and
// default raster state. Everything is verified before the first setter. Empty work
// succeeds without touching the encoder and returns a zero submission. Otherwise the slot
// becomes Held and the submission must be passed to `frame_done` after the host observes
// terminal completion or irrevocably discards the unsubmitted buffer. An error that
// accompanies a nonzero submission occurred after setters; that ticket is still live.
frame_encode :: proc(f: ^Frame, enc: ^MTL.RenderCommandEncoder, attachment: ^MTL.Texture, target: paths.Target) -> (sub: Submission, err: Error) {
	if f == nil {return {}, .Bad_Input}
	s := &f.storage
	ceiling := ticket_ceiling()
	// Empty and Held are decided by the reducer alone, before any preflight work.
	probe := s.slot
	if s.slot.phase != .Ready {
		r := lc.step(&probe, lc.Input{op = .Encode}, ceiling)
		return {}, from_lc(r.err)
	}
	pre := preflight(&s.payload, enc, attachment, target)
	empty := len(s.payload.ranges) == 0 && !s.payload.has_omitted
	r := lc.step(&s.slot, lc.Input{op = .Encode, outcome = lc.Error(u8(pre)), empty = empty}, ceiling)
	if r.err != .None {return {}, from_lc(r.err)}
	if r.ticket == 0 {return {}, .None}
	sub = Submission{frame = f, serial = r.ticket}
	if e := emit(&s.payload, enc, attachment, target); e != .None {
		// Late failure: the recorded commands cannot be rolled back. The live ticket is
		// returned with the error and the host discards the buffer and retires it.
		return sub, e
	}
	return sub, .None
}

@(private)
emit :: proc(p: ^Payload, enc: ^MTL.RenderCommandEncoder, attachment: ^MTL.Texture, target: paths.Target) -> Error {
	w, h := target.pixels.x, target.pixels.y
	full := MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(w), height = NS.UInteger(h)}
	enc->setScissorRect(full)
	for idx in 0 ..< len(p.ranges) {
		rg := p.ranges[idx]
		when ODIN_TEST {
			// Test seam: fail after earlier ranges were recorded; the commands cannot be undone.
			if idx > 0 && test_hooks.late_error != .None {
				enc->setScissorRect(full)
				return test_hooks.late_error
			}
		}
		switch rg.kind {
		case .Quads:
			metal.emit_quads(p.painters.renderer, enc, target.logical, target.pixels, p.quads[rg.first:rg.first + rg.count][:], nil)
		case .Paths:
			if e := paths.emit_paths(p.painters.paths_painter, enc, target, p.draws[rg.first:rg.first + rg.count][:]); e != .None {
				enc->setScissorRect(full)
				return paths_error(e)
			}
		case .Sprites:
			if e := text.emit_draws(p.painters.text_painter, enc, attachment, target.logical, p.text_draws[rg.first:rg.first + rg.count][:]); e != .None {
				enc->setScissorRect(full)
				return text_error(e)
			}
		}
	}
	enc->setScissorRect(full)
	return .None
}

// Retires a ticket after the host observed terminal command-buffer completion (including a
// GPU error) or irrevocably discarded the unsubmitted buffer. Only the matching Held
// ticket succeeds; a zero, duplicate or stale ticket is Stale and changes nothing.
frame_done :: proc(sub: Submission) -> Error {
	if sub.frame == nil {return .Stale}
	r := lc.step(&sub.frame.storage.slot, lc.Input{op = .Done, ticket = sub.serial}, ticket_ceiling())
	return from_lc(r.err)
}

// Releases the payload and returns the slot to Empty (idempotent). Busy while Held. The
// serial survives so a reused slot never repeats a ticket. Nil succeeds.
frame_destroy :: proc(f: ^Frame) -> Error {
	if f == nil {return .None}
	s := &f.storage
	r := lc.step(&s.slot, lc.Input{op = .Destroy}, ticket_ceiling())
	if r.err != .None {return from_lc(r.err)}
	if r.release_old {payload_release(&s.payload)}
	return .None
}
