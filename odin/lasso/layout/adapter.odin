// Package lasso_layout adapts real rich_layout targets (the output of
// rich_layout.snapshot_to_targets) to the headless lasso controller. It is the
// only lasso package that imports rich_layout; the parent package stays free
// of the layout engine, Metal and AppKit.
//
// Ownership. A converted target array is allocated from the caller's
// allocator, borrowed by the controller for exactly one synchronous call and
// freed before the helper returns. Nothing retains the source rows or
// targets. The producer frees its own target slice with its own allocator.
package lasso_layout

import lasso ".."
import rl "../../rich_layout"

// Frame_Source is a rich_layout target slice with the surface revision the
// host certifies it for.
Frame_Source :: struct {
	revision: u64,
	targets:  []rl.Target,
}

// Converted owns the lasso targets built from a Frame_Source.
Converted :: struct {
	frame:     lasso.Frame,
	allocator: lasso.Allocator,
}

// convert maps `.Text` to a text span with the original id and block-local
// bytes and `.Block` to media. Boxes come from rich_layout.to_hit_box (signed
// saturating x+w, y+h): (left, top, right, bottom). Offsets are preserved
// verbatim, including reversed ones; the block start is not subtracted again.
convert :: proc(src: Frame_Source, a: lasso.Allocator) -> (out: Converted, err: lasso.Error) {
	n := uint(len(src.targets))
	if n > uint(max(int)) / uint(size_of(lasso.Target)) {
		return {}, .Overflow
	}
	out.allocator = a
	out.frame.revision = src.revision
	if n == 0 {
		return out, .None
	}
	buf, e := make([]lasso.Target, int(n), a)
	if e != nil {
		return {}, .Out_Of_Memory
	}
	for t, i in src.targets {
		hb := rl.to_hit_box(t.rect)
		box := lasso.Box{hb[0], hb[1], hb[2], hb[3]}
		switch t.kind {
		case .Text:
			buf[i] = lasso.Target{box = box, kind = .Text, id = t.id, from = t.bytes.from, to = t.bytes.to}
		case .Block:
			buf[i] = lasso.Target{box = box, kind = .Media, id = t.id}
		case:
			// A corrupted producer enum is invalid data, never silently media.
			delete(buf, a)
			return {}, .Invalid_Data
		}
	}
	out.frame.targets = buf
	return out, .None
}

converted_destroy :: proc(c: ^Converted) {
	if len(c.frame.targets) > 0 {
		delete(c.frame.targets, c.allocator)
	}
	c^ = {}
}

// A frame source is absent when the host has no current frame; that is not
// revision zero. Conversion is skipped (no allocation, no validation of the
// source rows) whenever the controller would discard the frame as
// unavailable anyway: no source, no snapshot, or unequal revisions. The
// controller treats an absent frame identically to such a frame.
@(private)
surface_for :: proc(src: Maybe(Frame_Source), snap: Maybe(lasso.Snapshot), a: lasso.Allocator) -> (conv: Converted, surface: lasso.Surface, err: lasso.Error) {
	surface.snapshot = snap
	s, has_src := src.?
	sn, has_snap := snap.?
	if has_src && has_snap && s.revision == sn.revision {
		conv, err = convert(s, a)
		if err != .None {
			return {}, {}, err
		}
		surface.frame = conv.frame
	}
	return conv, surface, .None
}

// release forwards a pointer release with converted targets.
release :: proc(
	c: ^lasso.Controller,
	last: Maybe(lasso.Point),
	src: Maybe(Frame_Source),
	snap: Maybe(lasso.Snapshot),
	a: lasso.Allocator,
) -> (
	ev: lasso.Event,
	err: lasso.Error,
) {
	if c.phase != .Drawing {
		return {}, .None // duplicate release: touch no input, allocate nothing
	}
	// A polygon the controller will cancel as invalid never needs the frame.
	extra: uint = 1 if last != nil else 0
	if c.count < 3 - extra {
		return lasso.controller_release(c, last, {})
	}
	conv, surface, cerr := surface_for(src, snap, a)
	if cerr != .None {
		return {}, cerr
	}
	defer converted_destroy(&conv)
	return lasso.controller_release(c, last, surface)
}

// publish forwards a delayed publish event for `token`.
publish :: proc(
	c: ^lasso.Controller,
	token: u64,
	src: Maybe(Frame_Source),
	snap: Maybe(lasso.Snapshot),
	a: lasso.Allocator,
) -> (
	ev: lasso.Event,
	err: lasso.Error,
) {
	if c.phase != .Pending || token != c.token {
		return {}, .None // obsolete: touch no input, allocate nothing
	}
	conv, surface, cerr := surface_for(src, snap, a)
	if cerr != .None {
		return {}, cerr
	}
	defer converted_destroy(&conv)
	return lasso.controller_publish(c, token, surface)
}

// tick forwards a delayed frame tick for `token`.
tick :: proc(
	c: ^lasso.Controller,
	token: u64,
	src: Maybe(Frame_Source),
	snap: Maybe(lasso.Snapshot),
	a: lasso.Allocator,
) -> (
	ev: lasso.Event,
	err: lasso.Error,
) {
	if c.phase != .Pending || token != c.token {
		return {}, .None
	}
	conv, surface, cerr := surface_for(src, snap, a)
	if cerr != .None {
		return {}, cerr
	}
	defer converted_destroy(&conv)
	return lasso.controller_tick(c, token, surface)
}
