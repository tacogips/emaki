package emaki_strip_controller

import strip "../strip"
import layout "../strip_layout"
import gest "../strip_gesture"

@(private)
to_f32 :: #force_inline proc "contextless" (v: f64) -> f32 {
	return f32(v) // may be +-inf for huge values; hit tests then fail closed
}

@(private)
screen_rect :: proc "contextless" (origin: gest.Pos, d: layout.Display_Rect) -> gest.Rect {
	return gest.Rect{origin.x + to_f32(d.x), origin.y + to_f32(d.y), to_f32(d.w), to_f32(d.h)}
}

// build_hits rebuilds ordered screen hits from the sampled frame rows plus the
// origin, once per frame. It cannot overflow its arrays: they were sized from
// the same limits the layout enforces.
@(private)
build_hits :: proc(c: ^Controller, fr: ^layout.Frame_Result) {
	np := 0
	for row in fr.panes {
		if row.tier == .Offscreen {
			continue
		}
		c.pane_hits[np] = gest.Pane_Rect{row.id, screen_rect(c.origin, row.display)}
		np += 1
	}
	c.npane_hits = np
	nh := 0
	for h in fr.headers {
		c.chrome[nh] = screen_rect(c.origin, h.rect)
		c.hdr_col[nh] = h.column
		nh += 1
	}
	nd := 0
	for col in fr.columns {
		if col.tier == .Offscreen || col.panes == 0 {
			continue
		}
		for j in 0 ..< col.panes - 1 {
			d := fr.dividers[nd]
			c.chrome[nh + nd] = screen_rect(c.origin, d.rect)
			c.div_meta[nd] = Divider_Meta{above = fr.panes[col.first_pane + j].id, below = fr.panes[col.first_pane + j + 1].id}
			nd += 1
		}
	}
	c.nheaders = nh
	c.ndividers = nd
}

// frame advances motion to `now`, runs the layout once and publishes geometry.
// A glide steps once and its settlement commits before layout; a failed layout
// leaves the previous bank, retains any glide effects and permits a retry
// without double stepping.
frame :: proc(c: ^Controller, now: u64) -> (f: Frame, res: Result) {
	f, res = frame_impl(c, now)
	finish(c, &res)
	return
}

@(private)
frame_impl :: proc(c: ^Controller, now: u64) -> (f: Frame, res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		f.status = .Invalid_State
		return
	}
	if !clock_ok(c, now) {
		res.status = .Invalid_Input
		f.status = res.status
		return
	}
	if c.frame_gen == max(u64) {
		res.status = .Exhausted_Ids
		f.status = res.status
		return
	}
	clock_set(c, now)
	dt := 0.0
	if c.has_frame {
		dt = f64(now - c.last_frame) / 1000.0
	}

	phase := gest.drag_phase(&c.drag)
	cam := c.cam
	if phase == .Gliding {
		// The glide has its own clock (release, then each step); the layout
		// clock `last_frame` and the transition time keep running regardless.
		gdt := f64(now - c.glide_last) / 1000.0
		o := gest.step_glide(&c.drag, f32(gdt))
		c.glide_last = now // the step is committed; a retry must not repeat it
		if st := apply_outcome(c, &res, o); st != .Ok {
			res.status = st
			f.status = st
			return
		}
		cam = c.cam
	} else if phase != .Panning {
		if st := layout.camera_step(&cam, dt); st != .Ok {
			res.status = from_layout(st)
			f.status = res.status
			return
		}
	}

	weights := c.weights[:c.n]
	in_ := layout.Frame_Input {
		viewport       = c.vp,
		height         = c.height,
		camera         = cam,
		overview       = c.ov,
		overscan       = c.cfg.overscan,
		weights        = weights,
		layout_changed = c.layout_changed,
		elapsed_ms     = c.trans_ms + dt * 1000.0,
	}
	fr := layout.frame(&c.l, &c.s, in_)
	if fr.status != .Ok {
		res.status = from_layout(fr.status)
		f.status = res.status
		return
	}

	// Commit.
	c.cam = cam
	c.layout_changed = false
	c.trans_ms = fr.elapsed_ms if len(fr.transitions) > 0 else 0
	c.trans_live = len(fr.transitions) > 0
	if fr.restarted {
		bump_epoch(c)
	}
	c.last_frame = now
	c.has_frame = true
	c.frame_gen += 1
	c.hits_dirty = false
	c.visible_dirty = false
	build_hits(c, &fr)
	c.anim_live = fr.animating || gest.drag_phase(&c.drag) == .Gliding
	note_motion(c)

	snap, _ := strip.snapshot(&c.s)
	f = Frame {
		status       = .Ok,
		generation   = c.frame_gen,
		origin       = c.origin,
		clip         = c.clip,
		viewport     = c.vp,
		height       = c.height,
		mode         = snap.mode,
		focus_column = snap.focus_column,
		has_focus    = snap.has_focus_pane,
		focus_pane   = snap.focus_pane,
		camera       = snap.camera_x,
		position     = c.ov if fr.overview else visual_position_of(cam),
		scale        = fr.scale,
		total_width  = fr.total_width,
		start        = fr.start,
		end          = fr.end,
		animating    = c.anim_live,
		layout       = fr,
		hits         = c.pane_hits[:c.npane_hits],
	}
	return
}

@(private)
visual_position_of :: proc "contextless" (cam: layout.Camera) -> layout.Position {
	p, ok := layout.camera_position(cam)
	if !ok {
		return {}
	}
	return p
}

// replay_valid reports whether a deferred click may still be delivered: the
// placement epoch is unchanged and its target is still registered.
replay_valid :: proc(c: ^Controller, r: Replay_Pair) -> bool {
	if !valid(c) {
		return false
	}
	if r.instance != c.instance || r.generation != c.epoch || c.hits_dirty || find_entry(c, r.target) < 0 {
		return false
	}
	return true
}
