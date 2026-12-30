#+build darwin
package video_pass

import rp "../rich_paint"
import d "decisions"
import vs "../video_source"
import mp "../media_playback"
import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"

// resolve reads the same frozen snapshot during scan and emission. The host
// pins source and poster bytes until retirement. No callback is retained.
Placement :: struct {
	video, selected, decoded, has_poster: bool,
	slot: int,
	incarnation, layout, damage: u64,
	request: rp.Media_Request,
	source, poster: string,
	bridge: ^vs.Bridge,
	stamp: mp.Display_Stamp,
	visual: u64,
}
Stage :: enum {None, Scan, Import, Open, Paint, Ordinary, Matte, Poster, Video, Controls, Finish, Cleanup, Authorize, Transfer}
Hooks :: struct {
	user: rawptr,
	// snapshot runs once before the media scan, strictly outside with_pass.
	// It freezes display readiness (decoded flag and stamp) for the batch.
	// resolve is read-only against that frozen snapshot during scan, emission
	// and publication checks: it must never acquire or release a frame, poll,
	// or mutate host state while the pass is open.
	snapshot: proc(user: rawptr),
	resolve: proc(user: rawptr, req: rp.Media_Request, ordinal: int, layout, damage: u64) -> (Placement, bool),
	paint: proc(user: rawptr, enc: ^gpu.Encoder, stage: Stage, req: rp.Media_Request, placement: Placement) -> bool,
	media: rp.Media_Provider,
}

@(private)
Entry :: struct {
	place: Placement,
	ordinal: int,
	effective: rp.Media_Request,
	region: pb.Region,
	visible: bool,
	item: vs.Pass_Item,
	result: vs.Result,
	cleanup: pb.Status,
}

@(private)
Batch :: struct {
	key: vs.Pass_Key,
	layout, damage: u64,
	entries: [2]Entry,
	count: int,
	failed: Stage,
	ordinal: int,
	pass: pb.Status,
	painter: rp.Error,
	accepted: bool,
}

@(private)
Walk :: struct {
	b: ^Batch,
	target: rp.Scope_Target,
	hooks: Hooks,
	cursor: rp.Cursor,
	checked, found: bool,
	ordinal: int,
	req, effective: rp.Media_Request,
	place: Placement,
	stage: Stage,
}

@(private)
fail :: proc(w: ^Walk, stage: Stage, err: rp.Error) -> rp.Error {
	if w.b.failed == .None {
		w.b.failed, w.b.ordinal, w.b.painter = stage, w.ordinal, err
	}
	return err
}

@(private)
resolve :: proc(w: ^Walk, req: rp.Media_Request, ordinal: int) -> (Placement, bool) {
	if w.hooks.resolve == nil {return {}, true}
	p, ok := w.hooks.resolve(w.hooks.user, req, ordinal, w.b.layout, w.b.damage)
	if !ok || !p.video {return p, ok && !p.selected && !p.decoded}
	// A present empty poster (has_poster with no bytes) is a supported
	// distinct key with no image, and an unselected/unsupported video may
	// carry an empty source: both render as matte/controls placeholders.
	// Only a selected video must name a nonempty source. Poster presence
	// is never inferred from poster length.
	if p.request != req || p.layout != w.b.layout || p.damage != w.b.damage ||
	   len(p.source) > 4096 || len(p.poster) > 4096 ||
	   (p.selected && len(p.source) == 0) || w.hooks.paint == nil {return {}, false}
	if !p.selected {return p, !p.decoded}
	return p, p.slot >= 0 && p.slot < 2 && p.incarnation != 0 && p.bridge != nil
}

@(private)
scan :: proc(req: rp.Media_Request, ordinal: int, user: rawptr) -> rp.Error {
	w := (^Walk)(user)
	w.ordinal = ordinal
	b := w.b
	p, ok := resolve(w, req, ordinal)
	if !ok {return fail(w, .Scan, .Stale)}
	effective, visible, err := narrow(req, w.target.parent)
	if err != .None {return fail(w, .Scan, err)}
	if !visible || !p.selected {return .None}
	if b.count == len(b.entries) {return fail(w, .Scan, .Overflow)}
	for entry in b.entries[:b.count] {
		other := entry.place
		if other.slot == p.slot || other.request.id == req.id || other.bridge == p.bridge ||
		   other.bridge.session == p.bridge.session {return fail(w, .Scan, .Bad_Input)}
	}
	region, content, e := content_region(effective)
	if e != .None {return fail(w, .Scan, e)}
	b.entries[b.count] = {place=p, ordinal=ordinal, effective=effective, region=region, visible=content}
	b.count += 1
	return .None
}

@(private)
cancel_ready :: proc(b: ^Batch) {
	for &entry in b.entries[:b.count] {
		if entry.result.phase != .Ready {continue}
		entry.cleanup = vs.discarded(entry.place.bridge, entry.result.receipt)
		if entry.cleanup == .Ok {
			entry.result.phase = .Vacant
		} else if b.failed == .None {
			b.failed, b.ordinal, b.painter = .Cleanup, entry.ordinal, .Metal
		}
	}
}

@(private)
visit :: proc(cursor: rp.Cursor, user: rawptr) -> (out: rp.Error) {
	w := (^Walk)(user)
	b, t := w.b, w.target
	b.accepted = true
	w.cursor = cursor
	defer {
		cancel_ready(b)
		if out == .None {out = b.painter}
	}
	// Freeze every selected display before the scan (and long before
	// with_pass): imports below and the in-pass walk then read only this
	// snapshot, so no acquire/release can happen while the pass is open.
	if w.hooks.snapshot != nil {w.hooks.snapshot(w.hooks.user)}
	if err := rp.scan_media(cursor, scan, user); err != .None {return fail(w, .Scan, err)}
	items: [2]vs.Pass_Item
	n := 0
	for &entry in b.entries[:b.count] {
		if !entry.place.decoded || !entry.visible {continue}
		w.ordinal = entry.ordinal
		entry.item, entry.result = vs.prepare_pass(entry.place.bridge, t.renderer, t.command, t.target,
		                                         b.key, entry.ordinal, entry.region, entry.place.stamp)
		r := entry.result
		if r.phase != .Ready || r.gpu != .Ok || r.playback.kind != .OK || r.cleanup != .Ok {
			return fail(w, .Import, .Metal)
		}
		items[n] = entry.item
		n += 1
	}
	w.ordinal = -1
	options := pb.Pass_Options{pixels=t.pixels, parent=t.parent, clear=t.color}
	if t.clear {options.load = .Clear}
	b.pass = vs.run_pass(t.renderer, t.command, t.target, options, b.key, items[:n], body, user)
	if b.pass != .Ok {
		if b.failed == .None {return fail(w, .Open, .Metal)}
		return b.painter
	}
	return b.painter
}

@(private)
paint :: proc(r: ^gpu.Renderer, enc: ^gpu.Encoder, pixels: [2]int, parent: gpu.Pixel_Box, user: rawptr) -> (status: pb.Status) {
	w := (^Walk)(user)
	if w.stage == .Paint {
		if !w.checked {
			if e := rp.preflight_ordered(w.cursor, enc); e != .None {
				fail(w, .Paint, e)
				return .Encoding
			}
			w.checked = true
		}
		err: rp.Error
		w.req, w.ordinal, w.found, err = rp.emit_until_media(w.cursor, enc)
		if err != .None {fail(w, .Paint, err); return .Encoding}
		return .Ok
	}
	gpu.restore_full(enc, pixels)
	status = paint_clipped(enc, pixels, w)
	// A deferred assignment cannot change the returned status, so the parent is restored
	// here, once, on every clipped path. An earlier failure keeps its status and record.
	gpu.restore_full(enc, pixels)
	if !gpu.set_clip(enc, pixels, parent) {
		fail(w, w.stage, .Bad_Input)
		if status == .Ok {status = .Input}
	}
	return status
}

// Draws one stage under the media clip. paint restores the parent clip afterwards.
@(private)
paint_clipped :: proc(enc: ^gpu.Encoder, pixels: [2]int, w: ^Walk) -> pb.Status {
	if !gpu.set_clip(enc, pixels, w.effective.clip_px) {
		fail(w, w.stage, .Bad_Input)
		return .Input
	}
	ok := true
	if w.stage == .Ordinary {
		m := w.hooks.media
		if m.draw != nil {
			draw := rp.Media_Draw{request=w.effective, renderer=w.target.renderer, target=w.target.target}
			ok = m.draw(m.user, enc, &draw)
		}
	} else {
		ok = w.hooks.paint(w.hooks.user, enc, w.stage, w.effective, w.place)
	}
	if !ok {fail(w, w.stage, .Callback); return .Encoding}
	return .Ok
}

@(private)
emit :: proc(ctx: vs.Pass_Context, w: ^Walk, stage: Stage) -> pb.Status {
	w.stage = stage
	st := vs.paint_pass(ctx, paint, w)
	if st != .Ok {fail(w, stage, .Metal)}
	return st
}

@(private)
media :: proc(ctx: vs.Pass_Context, w: ^Walk) -> pb.Status {
	req := w.req
	effective, visible, err := narrow(req, w.target.parent)
	if err != .None {fail(w, .Scan, err); return .Input}
	if !visible {return .Ok}
	w.effective = effective
	p, ok := resolve(w, req, w.ordinal)
	entry: ^Entry
	for &e in w.b.entries[:w.b.count] {
		if e.ordinal == w.ordinal {entry = &e; break}
	}
	if !ok || p.selected != (entry != nil) || (entry != nil && (entry.place != p || entry.effective != effective)) {
		fail(w, .Scan, .Stale)
		return .Stale
	}
	if !p.video {return emit(ctx, w, .Ordinary)}
	w.place = p
	if st := emit(ctx, w, .Matte); st != .Ok {return st}
	if p.decoded && entry.visible {
		st, issued := vs.draw_pass(ctx, entry.item)
		if d.draw_bound(issued, st == .Ok) {entry.result.phase = .Bound}
		entry.result.gpu = st
		if st != .Ok {fail(w, .Video, .Metal); return st}
	} else if !p.decoded && p.has_poster && len(p.poster) != 0 {
		if st := emit(ctx, w, .Poster); st != .Ok {return st}
	}
	return emit(ctx, w, .Controls)
}

@(private)
body :: proc(ctx: vs.Pass_Context, user: rawptr) -> pb.Status {
	w := (^Walk)(user)
	if rp.box_empty(w.target.parent) {
		if e := rp.preflight_ordered(w.cursor, nil); e != .None {fail(w, .Paint, e); return .Encoding}
		return .Ok
	}
	for {
		if st := emit(ctx, w, .Paint); st != .Ok {return st}
		if !w.found {return .Ok}
		if st := media(ctx, w); st != .Ok {return st}
		if e := rp.finish_media(w.cursor, w.ordinal); e != .None {fail(w, .Finish, e); return .Encoding}
	}
}
