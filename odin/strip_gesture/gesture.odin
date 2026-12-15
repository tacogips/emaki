// Package emaki_strip_gesture is the headless drag-pan state machine, physical
// up ownership, trigger predicates and glide math for the carousel strip, plus
// the pure placement and click-replay queries in placement.odin.
//
// Behavior follows gesture/machine.rs and gesture/placement.rs of the archived
// Rust tree with the defensive extensions documented in design.md and
// implementation.md. The package has no window, Metal, clock, I/O, Raven or
// strip dependency. The host serializes events, supplies elapsed seconds and
// frame deltas, and owns button tracking, hit boxes, the layout epoch, saved
// event copies and replay suppression.
//
// Ownership and cost. Drag_Pan and Up_Ownership are plain values owned by the
// caller with independent lifetimes. Nothing is allocated, retained or freed:
// the velocity history is a fixed 16-entry inline ring and trigger, sample and
// rectangle slices are borrowed for one call only. No procedure uses the
// allocator or the temp allocator.
//
// Numerics. Coordinates, cameras, speeds and seconds are f32 evaluated in the
// Rust operation order. Only exceptional intermediates (overflow of a
// difference, product or quotient) are recomputed in f64 before clamping and
// narrowing. No NaN or infinity enters retained state or a successful output.
package emaki_strip_gesture

import "core:math"

GLIDE_DECAY :: f32(4.0)
VELOCITY_WINDOW_S :: f32(0.100)
PAUSE_S :: f32(0.050)
MAX_SPEED :: f32(8000.0)
MIN_SPEED :: f32(50.0)
MAX_SAMPLES :: 16
MAX_DT :: f32(1.0 / 30.0)
SETTLE_TRAVEL :: f32(0.25)
DEFAULT_THRESHOLD :: f32(4.0)

Pos :: struct {
	x, y: f32,
}

Pan_Button :: enum u8 {
	Left,
	Right,
	Middle,
}

Pan_Modifiers :: struct {
	alt, shift, control, platform: bool,
}

Pan_Trigger :: struct {
	button:    Pan_Button,
	modifiers: Pan_Modifiers,
}

Pan_Release :: enum u8 {
	Free,
	Snap_To_Column,
}

// Pan_Axis is read once, at the crossing: the visual camera, the camera units
// per pointer pixel (1 in Normal, 100/zoom in Overview) and the largest camera.
Pan_Axis :: struct {
	cam_now: f32,
	scale:   f32,
	max:     f32,
}

// Outcome.value is the position for Set_Visual and Settle and the projected
// rest for Commit_Snap. It is 0 for every other kind.
Outcome_Kind :: enum u8 {
	Pass,
	Claim,
	Set_Visual,
	Replay_Click,
	Drop_Click,
	Start_Glide,
	Commit_Snap,
	Settle,
	None,
}

Outcome :: struct {
	kind:  Outcome_Kind,
	value: f32,
}

Phase :: enum u8 {
	Idle,
	Pending,
	Panning,
	Gliding,
}

Glide :: struct {
	pos, vel, min, max: f32,
}

Sample :: struct {
	t, cam: f32,
}

// Drag_Pan holds one gesture. The trigger is present exactly in Pending and
// Panning; a glide is present exactly in Gliding. Initialize with drag_init.
Drag_Pan :: struct {
	threshold: f32,
	phase:     Phase,
	trigger:   Maybe(Pan_Button),
	press:     Pos,
	anchor_x:  f32,
	anchor_cam: f32,
	cam:       f32,
	scale:     f32,
	max:       f32,
	ring:      [MAX_SAMPLES]Sample,
	head:      u8, // in [0, 16)
	count:     u8, // in [0, 16]
	glide:     Maybe(Glide),
}

// Up_Ownership remembers which physical button's release the strip must
// consume. It is reset only by its own procedures, never by Drag_Pan.
Up_Ownership :: struct {
	owned: Maybe(Pan_Button),
}

// ---------------------------------------------------------------------------
// Small helpers

@(private)
finite :: proc(x: f32) -> bool {
	return abs(x) <= math.F32_MAX // false for NaN and both infinities
}

@(private)
pos_finite :: proc(p: Pos) -> bool {
	return finite(p.x) && finite(p.y)
}

@(private)
out :: proc(kind: Outcome_Kind) -> Outcome {
	return Outcome{kind = kind}
}

@(private)
out_value :: proc(kind: Outcome_Kind, v: f32) -> Outcome {
	return Outcome{kind = kind, value = v}
}

button_valid :: proc(b: Pan_Button) -> bool {
	switch b {
	case .Left, .Right, .Middle:
		return true
	}
	return false
}

@(private)
release_valid :: proc(r: Pan_Release) -> bool {
	switch r {
	case .Free, .Snap_To_Column:
		return true
	}
	return false
}

// ---------------------------------------------------------------------------
// Trigger predicates

// match_trigger returns the first configured trigger whose button equals the
// pressed button and whose four modifier bits are exactly equal. An absent
// button never matches.
match_trigger :: proc(triggers: []Pan_Trigger, button: Maybe(Pan_Button), mods: Pan_Modifiers) -> (Pan_Trigger, bool) {
	b, has := button.?
	if !has {
		return {}, false
	}
	for t in triggers {
		if t.button == b && t.modifiers == mods {
			return t, true
		}
	}
	return {}, false
}

press_eligible :: proc(other_button_down, on_chrome, gesture_active: bool) -> bool {
	return !other_button_down && !on_chrome && !gesture_active
}

claim_gate :: proc(over_strip, on_chrome, eligible, matched: bool) -> bool {
	return over_strip && !on_chrome && eligible && matched
}

// ---------------------------------------------------------------------------
// Glide

glide_valid :: proc(g: Glide) -> bool {
	return finite(g.pos) && finite(g.vel) && finite(g.min) && finite(g.max) && g.min <= g.max && g.pos >= g.min && g.pos <= g.max
}

// glide_projected_rest is clamp(pos + vel/4, min, max). ok is false for a
// malformed glide.
glide_projected_rest :: proc(g: Glide) -> (rest: f32, ok: bool) {
	if !glide_valid(g) {
		return 0, false
	}
	return clamp(g.pos + g.vel / GLIDE_DECAY, g.min, g.max), true
}

Glide_Step :: enum u8 {
	Invalid, // malformed glide: nothing was changed
	Stopped, // zero velocity: nothing to do, no further settlement
	Moving,
	Settled, // pos is the final position and vel is 0
}

// glide_step advances a glide by dt seconds. A nonfinite dt counts as 0 and dt
// is clamped to [0, 1/30]. A zero dt makes no progress.
glide_step :: proc(g: ^Glide, dt: f32) -> Glide_Step {
	if !glide_valid(g^) {
		return .Invalid
	}
	if g.vel == 0 {
		return .Stopped
	}
	step_dt: f32 = 0
	if finite(dt) {
		step_dt = clamp(dt, 0, MAX_DT)
	}
	decay := math.exp(-GLIDE_DECAY * step_dt)
	g.pos += g.vel * (1 - decay) / GLIDE_DECAY // may reach +-inf; the bounds test below catches it
	g.vel *= decay
	if g.pos < g.min || g.pos > g.max {
		g.pos = clamp(g.pos, g.min, g.max)
		g.vel = 0
	}
	if g.vel == 0 || abs(g.vel) / GLIDE_DECAY < SETTLE_TRAVEL {
		g.pos = clamp(g.pos + g.vel / GLIDE_DECAY, g.min, g.max)
		g.vel = 0
		return .Settled
	}
	return .Moving
}

// ---------------------------------------------------------------------------
// Velocity

@(private)
speed_between :: proc(first, last: Sample, t_release: f32) -> f32 {
	if !finite(first.t) || !finite(first.cam) || !finite(last.t) || !finite(last.cam) || !finite(t_release) {
		return 0
	}
	if last.t <= first.t || t_release - last.t > PAUSE_S {
		return 0
	}
	dc := last.cam - first.cam
	dt := last.t - first.t
	v: f32
	if finite(dc) && finite(dt) {
		v = clamp(dc / dt, -MAX_SPEED, MAX_SPEED)
	} else {
		q := (f64(last.cam) - f64(first.cam)) / (f64(last.t) - f64(first.t))
		v = f32(clamp(q, -f64(MAX_SPEED), f64(MAX_SPEED)))
	}
	if abs(v) < MIN_SPEED {
		return 0
	}
	return v
}

// estimate_velocity uses the first and last of the supplied samples (oldest
// first). It returns 0 for fewer than two samples, a nonpositive span, a release
// pause strictly longer than 50 ms or nonfinite input. Otherwise it is the
// camera difference over the time difference clamped to +-8000 and zeroed when
// its magnitude is strictly below 50.
estimate_velocity :: proc(samples: []Sample, t_release: f32) -> f32 {
	if len(samples) < 2 {
		return 0
	}
	return speed_between(samples[0], samples[len(samples) - 1], t_release)
}

// ---------------------------------------------------------------------------
// Drag_Pan

// drag_init (re)initializes a drag to Idle. A finite threshold becomes
// max(0, threshold); a nonfinite one becomes 4.
drag_init :: proc(d: ^Drag_Pan, threshold: f32) {
	d^ = {}
	d.threshold = max(threshold, 0) if finite(threshold) else DEFAULT_THRESHOLD
	d.scale = 1
}

drag_phase :: proc "contextless" (d: ^Drag_Pan) -> Phase {
	return d.phase
}

drag_trigger_button :: proc(d: ^Drag_Pan) -> Maybe(Pan_Button) {
	return d.trigger
}

drag_camera :: proc(d: ^Drag_Pan) -> f32 {
	return d.cam
}

drag_sample_count :: proc(d: ^Drag_Pan) -> int {
	return int(d.count)
}

// drag_sample returns the i-th retained sample in logical (oldest first) order.
drag_sample :: proc(d: ^Drag_Pan, i: int) -> (Sample, bool) {
	if i < 0 || i >= int(d.count) {
		return {}, false
	}
	return ring_at(d, i), true
}

drag_glide :: proc(d: ^Drag_Pan) -> (Glide, bool) {
	g, ok := d.glide.?
	return g, ok
}

// drag_press is the original press position of the current gesture.
drag_press :: proc(d: ^Drag_Pan) -> Pos {
	return d.press
}

// drag_latched returns the tracking anchors and the axis latched at the crossing.
drag_latched :: proc(d: ^Drag_Pan) -> (anchor_x, anchor_cam, scale, max_cam: f32) {
	return d.anchor_x, d.anchor_cam, d.scale, d.max
}

up_owned :: proc(u: ^Up_Ownership) -> Maybe(Pan_Button) {
	return u.owned
}

@(private)
ring_at :: proc(d: ^Drag_Pan, i: int) -> Sample {
	return d.ring[(int(d.head) + i) % MAX_SAMPLES]
}

@(private)
ring_clear :: proc(d: ^Drag_Pan) {
	d.head = 0
	d.count = 0
}

// ring_push drops samples with t - sample.t > 0.100 (a stable filter, so it is
// also exact for out-of-order times), evicts the oldest when still full and
// appends. The bounded scan uses a stack temporary and never allocates.
@(private)
ring_push :: proc(d: ^Drag_Pan, s: Sample) {
	n := int(d.count)
	any_expired := false
	for i in 0 ..< n {
		if !(s.t - ring_at(d, i).t <= VELOCITY_WINDOW_S) {
			any_expired = true
			break
		}
	}
	if any_expired {
		tmp: [MAX_SAMPLES]Sample
		k := 0
		for i in 0 ..< n {
			e := ring_at(d, i)
			if s.t - e.t <= VELOCITY_WINDOW_S {
				tmp[k] = e
				k += 1
			}
		}
		d.ring = tmp
		d.head = 0
		d.count = u8(k)
	}
	if int(d.count) == MAX_SAMPLES {
		d.head = (d.head + 1) % MAX_SAMPLES
		d.count -= 1
	}
	d.ring[(int(d.head) + int(d.count)) % MAX_SAMPLES] = s
	d.count += 1
}

@(private)
crossed :: proc(pos, press: Pos, threshold: f32) -> bool {
	dx := f64(pos.x) - f64(press.x)
	dy := f64(pos.y) - f64(press.y)
	dist := f32(math.sqrt(dx * dx + dy * dy)) // widened, so it cannot overflow before rounding
	return dist >= threshold
}

// rebase latches the visual camera, scale and nonnegative maximum at the
// crossing, anchored at the original press x. An invalid axis is refused and
// leaves the phase unchanged.
@(private)
rebase :: proc(d: ^Drag_Pan, axis: Pan_Axis) -> bool {
	if !finite(axis.cam_now) || !finite(axis.scale) || !(axis.scale > 0) || !finite(axis.max) {
		return false
	}
	d.anchor_x = d.press.x
	d.anchor_cam = axis.cam_now
	d.scale = axis.scale
	d.max = max(axis.max, 0)
	d.phase = .Panning
	return true
}

// position computes the clamped camera for pointer x. On overshoot both
// anchors move to the current x and the clamped camera.
@(private)
position :: proc(d: ^Drag_Pan, x: f32) -> f32 {
	raw := d.anchor_cam + (d.anchor_x - x) * d.scale
	cam: f32
	over: bool
	if finite(raw) {
		cam = clamp(raw, 0, d.max)
		over = raw != cam
	} else {
		// An f32 intermediate overflowed. The exact value may still be small.
		r64 := f64(d.anchor_cam) + (f64(d.anchor_x) - f64(x)) * f64(d.scale)
		c64 := clamp(r64, 0, f64(d.max))
		cam = f32(c64)
		over = r64 != c64
	}
	d.cam = cam
	if over {
		d.anchor_x = x
		d.anchor_cam = cam
	}
	return cam
}

// begin saves the press and trigger, clears history and enters Pending. It
// passes when the drag is busy or the press is invalid.
begin :: proc(d: ^Drag_Pan, trigger: Pan_Trigger, press_pos: Pos) -> Outcome {
	if d.phase != .Idle || !button_valid(trigger.button) || !pos_finite(press_pos) {
		return out(.Pass)
	}
	d.trigger = trigger.button
	d.press = press_pos
	d.anchor_x = 0
	d.anchor_cam = 0
	d.cam = 0
	d.scale = 1
	d.max = 0
	ring_clear(d)
	d.glide = nil
	d.phase = .Pending
	return out(.Claim)
}

move_to :: proc(d: ^Drag_Pan, pos: Pos, t: f32, axis: Pan_Axis) -> Outcome {
	if d.phase != .Pending && d.phase != .Panning {
		return out(.Pass)
	}
	if !pos_finite(pos) {
		return out(.None)
	}
	if d.phase == .Pending {
		if !crossed(pos, d.press, d.threshold) {
			return out(.None)
		}
		if !rebase(d, axis) {
			return out(.None)
		}
	}
	cam := position(d, pos.x)
	if finite(t) {
		ring_push(d, Sample{t, cam})
	} else {
		ring_clear(d)
	}
	return out_value(.Set_Visual, cam)
}

@(private)
velocity :: proc(d: ^Drag_Pan, t_release: f32) -> f32 {
	if d.count < 2 {
		return 0
	}
	return speed_between(ring_at(d, 0), ring_at(d, int(d.count) - 1), t_release)
}

// release handles a physical up. button is the released button (absent when
// unsupported). up_out is true when the pointer is outside the strip.
release :: proc(
	d: ^Drag_Pan,
	button: Maybe(Pan_Button),
	pos: Pos,
	t: f32,
	axis: Pan_Axis,
	rel: Pan_Release,
	up_out: bool,
	click_valid: bool,
) -> Outcome {
	if d.phase == .Idle {
		return out(.None)
	}
	if button != d.trigger {
		return out(.Pass)
	}
	if up_out {
		return cancel(d)
	}
	if d.phase == .Gliding {
		return out(.None)
	}
	// A matching release with unusable data cancels so ownership cannot stick.
	if !pos_finite(pos) || !release_valid(rel) {
		return cancel(d)
	}
	if d.phase == .Pending {
		if !crossed(pos, d.press, d.threshold) {
			d.phase = .Idle
			d.trigger = nil
			if click_valid {
				return out(.Replay_Click)
			}
			return out(.Drop_Click)
		}
		if !rebase(d, axis) {
			return cancel(d)
		}
	}
	v := velocity(d, t)
	cam := position(d, pos.x) // the release position is applied but not sampled
	d.trigger = nil
	switch rel {
	case .Free:
		if v != 0 {
			d.glide = Glide{pos = cam, vel = v, min = 0, max = d.max}
			d.phase = .Gliding
			return out(.Start_Glide)
		}
		d.phase = .Idle
		return out_value(.Settle, cam)
	case .Snap_To_Column:
		d.phase = .Idle
		return out_value(.Commit_Snap, clamp(cam + v / GLIDE_DECAY, 0, d.max))
	}
	return out(.None)
}

observe_down :: proc(d: ^Drag_Pan, button: Maybe(Pan_Button), over_strip: bool) -> Outcome {
	if (d.phase == .Pending || d.phase == .Panning) && button != d.trigger || d.phase == .Gliding && over_strip {
		return cancel(d)
	}
	return out(.Pass)
}

// cancel settles at the last panning camera or the current glide position
// without projecting, and always returns to Idle with no trigger, glide or
// history.
cancel :: proc(d: ^Drag_Pan) -> Outcome {
	result := out(.None)
	#partial switch d.phase {
	case .Panning:
		result = out_value(.Settle, d.cam)
	case .Gliding:
		if g, ok := d.glide.?; ok {
			result = out_value(.Settle, g.pos)
		}
	}
	d.phase = .Idle
	d.trigger = nil
	d.glide = nil
	ring_clear(d)
	return result
}

deactivate :: proc(d: ^Drag_Pan) -> Outcome {
	return cancel(d)
}

step_glide :: proc(d: ^Drag_Pan, dt: f32) -> Outcome {
	g, has := d.glide.?
	if !has {
		return out(.None)
	}
	switch glide_step(&g, dt) {
	case .Moving:
		d.glide = g
		return out_value(.Set_Visual, g.pos)
	case .Settled:
		d.glide = nil
		d.phase = .Idle
		return out_value(.Settle, g.pos)
	case .Stopped:
		// Unreachable for a live glide; settle where it stands.
		d.glide = nil
		d.phase = .Idle
		return out_value(.Settle, g.pos)
	case .Invalid:
		d.glide = nil
		d.phase = .Idle
		return out(.None)
	}
	return out(.None)
}

// abandon_glide_for_wheel takes a live glide once and returns its position.
// It changes nothing and reports ok = false when there is none.
abandon_glide_for_wheel :: proc(d: ^Drag_Pan) -> (pos: f32, ok: bool) {
	g, has := d.glide.?
	if !has {
		return 0, false
	}
	d.glide = nil
	d.phase = .Idle
	return g.pos, true
}

// ---------------------------------------------------------------------------
// Up_Ownership

up_claim :: proc(u: ^Up_Ownership, b: Pan_Button) {
	u.owned = b
}

// up_on_down clears stale ownership for the same button.
up_on_down :: proc(u: ^Up_Ownership, b: Maybe(Pan_Button)) {
	if _, has := u.owned.?; has && u.owned == b {
		u.owned = nil
	}
}

up_on_move :: proc(u: ^Up_Ownership, no_button_pressed: bool) {
	if no_button_pressed {
		u.owned = nil
	}
}

// up_on_up consumes the ownership exactly once for a matching physical up and
// never during replay of synthetic events.
up_on_up :: proc(u: ^Up_Ownership, b: Maybe(Pan_Button), replaying: bool) -> bool {
	if _, has := u.owned.?; !replaying && has && u.owned == b {
		u.owned = nil
		return true
	}
	return false
}
