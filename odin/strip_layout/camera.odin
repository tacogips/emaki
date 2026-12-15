package emaki_strip_layout

import "core:math"

// Camera is the display spring. It stores the target as an exact Position and
// the displacement from it as a local float, so the position is
// target + offset without ever forming one large absolute float.
//
// The reducer owns the logical target (Camera_Target events and the snapshot
// camera_x); the spring only supplies continuous visual motion towards it.
Camera :: struct {
	target:   Position,
	offset:   f64, // position - target
	velocity: f64,
}

camera_valid :: proc "contextless" (c: Camera) -> bool {
	return position_valid(c.target) && is_finite(c.offset) && abs(c.offset) <= POSITION_LIMIT && is_finite(c.velocity)
}

// camera_position is target + offset; ok is false only for an invalid camera.
camera_position :: proc "contextless" (c: Camera) -> (Position, bool) {
	if !camera_valid(c) {
		return {}, false
	}
	return pos_add(c.target, c.offset)
}

// camera_set_position sets position and target together and zeroes velocity.
camera_set_position :: proc "contextless" (c: ^Camera, p: Position) -> Status {
	if c == nil || !position_valid(p) {
		return .Invalid_Input
	}
	c^ = Camera {
		target = p,
	}
	return .Ok
}

// camera_retarget changes only the target; position and velocity continue,
// including a mid-flight reversal.
camera_retarget :: proc "contextless" (c: ^Camera, target: Position) -> Status {
	if c == nil || !position_valid(target) || !camera_valid(c^) {
		return .Invalid_Input
	}
	off := c.offset + pos_diff(c.target, target)
	if !is_finite(off) || abs(off) > POSITION_LIMIT {
		return .Unrepresentable
	}
	c.target = target
	c.offset = off
	return .Ok
}

// camera_settled is strict: distance < 0.5 and speed < 5 together.
camera_settled :: proc "contextless" (c: Camera) -> bool {
	return abs(c.offset) < 0.5 && abs(c.velocity) < 5
}

// camera_step advances the critically damped spring by dt seconds, clamped to
// [0, 1/30]. Uses the closed form with the old values throughout:
//
//   d = offset, b = v + 28 d, a = exp(-28 h)
//   offset' = (d + b h) a,  v' = (v - 28 b h) a
//
// A settled result is snapped to the exact target with zero velocity. A
// nonfinite dt or result leaves the camera unchanged.
camera_step :: proc "contextless" (c: ^Camera, dt: f64) -> Status {
	if c == nil || !is_finite(dt) || !camera_valid(c^) {
		return .Invalid_Input
	}
	h := clamp(dt, 0, MAX_SPRING_DT)
	off, vel := c.offset, c.velocity
	if h > 0 { // dt == 0 preserves a valid camera even for huge velocity
		d := c.offset
		b := c.velocity + OMEGA * d
		a := math.exp(-OMEGA * h)
		off = (d + b * h) * a
		vel = (c.velocity - OMEGA * b * h) * a
		if !is_finite(off) || !is_finite(vel) || abs(off) > POSITION_LIMIT {
			return .Unrepresentable
		}
	}
	if abs(off) < 0.5 && abs(vel) < 5 {
		off = 0
		vel = 0
	}
	c.offset = off
	c.velocity = vel
	return .Ok
}
