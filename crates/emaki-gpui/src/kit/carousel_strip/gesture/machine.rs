//! Display-free drag-pan decisions and momentum.

use super::super::{PanButton, PanModifiers, PanRelease, PanTrigger};

pub const GLIDE_DECAY: f32 = 4.0;
pub const VELOCITY_WINDOW_S: f32 = 0.100;
pub const PAUSE_S: f32 = 0.050;
pub const MAX_SPEED: f32 = 8000.0;
pub const MIN_SPEED: f32 = 50.0;
pub const MAX_SAMPLES: usize = 16;
pub const MAX_DT: f32 = 1.0 / 30.0;
pub const SETTLE_TRAVEL: f32 = 0.25;
pub type Pos = (f32, f32);

pub fn match_trigger(
    triggers: &[PanTrigger],
    button: Option<PanButton>,
    mods: PanModifiers,
) -> Option<PanTrigger> {
    triggers
        .iter()
        .copied()
        .find(|trigger| Some(trigger.button) == button && trigger.modifiers == mods)
}
pub fn press_eligible(other_button_down: bool, on_chrome: bool, gesture_active: bool) -> bool {
    !other_button_down && !on_chrome && !gesture_active
}
pub fn claim_gate(over_strip: bool, on_chrome: bool, eligible: bool, matched: bool) -> bool {
    over_strip && !on_chrome && eligible && matched
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PanAxis {
    pub cam_now: f32,
    pub scale: f32,
    pub max: f32,
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PanOutcome {
    Pass,
    Claim,
    SetVisual(f32),
    ReplayClick,
    DropClick,
    StartGlide,
    CommitSnap { projected_rest: f32 },
    Settle(f32),
    None,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Idle,
    Pending,
    Panning,
    Gliding,
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Glide {
    pub pos: f32,
    pub vel: f32,
    pub min: f32,
    pub max: f32,
}
impl Glide {
    pub fn projected_rest(&self) -> f32 {
        (self.pos + self.vel / GLIDE_DECAY).clamp(self.min, self.max)
    }
    pub fn step(&mut self, dt: f32) -> Option<f32> {
        if self.vel == 0.0 {
            return None;
        }
        let decay = (-GLIDE_DECAY * dt.clamp(0.0, MAX_DT)).exp();
        self.pos += self.vel * (1.0 - decay) / GLIDE_DECAY;
        self.vel *= decay;
        if self.pos < self.min || self.pos > self.max {
            self.pos = self.pos.clamp(self.min, self.max);
            self.vel = 0.0;
        }
        if self.vel == 0.0 || self.vel.abs() / GLIDE_DECAY < SETTLE_TRAVEL {
            self.pos = self.projected_rest();
            self.vel = 0.0;
            Some(self.pos)
        } else {
            None
        }
    }
}
pub fn estimate_velocity(samples: &[(f32, f32)], t_release: f32) -> f32 {
    let Some(&(last_t, last_cam)) = samples.last() else {
        return 0.0;
    };
    let Some(&(first_t, first_cam)) = samples.first() else {
        return 0.0;
    };
    if samples.len() < 2 || last_t <= first_t || t_release - last_t > PAUSE_S {
        return 0.0;
    }
    let v = ((last_cam - first_cam) / (last_t - first_t)).clamp(-MAX_SPEED, MAX_SPEED);
    if v.abs() < MIN_SPEED { 0.0 } else { v }
}

pub struct DragPan {
    threshold: f32,
    phase: Phase,
    trigger: Option<PanButton>,
    press: Pos,
    anchor_x: f32,
    anchor_cam: f32,
    cam: f32,
    scale: f32,
    max: f32,
    samples: Vec<(f32, f32)>,
    glide: Option<Glide>,
}
impl DragPan {
    pub fn new(threshold: f32) -> Self {
        Self {
            threshold: if threshold.is_finite() {
                threshold.max(0.0)
            } else {
                4.0
            },
            phase: Phase::Idle,
            trigger: None,
            press: (0.0, 0.0),
            anchor_x: 0.0,
            anchor_cam: 0.0,
            cam: 0.0,
            scale: 1.0,
            max: 0.0,
            samples: Vec::new(),
            glide: None,
        }
    }
    pub fn phase(&self) -> Phase {
        self.phase
    }
    pub fn trigger_button(&self) -> Option<PanButton> {
        self.trigger
    }
    pub fn begin(&mut self, trigger: PanTrigger, press_pos: Pos) -> PanOutcome {
        if self.phase != Phase::Idle {
            return PanOutcome::Pass;
        }
        self.trigger = Some(trigger.button);
        self.press = press_pos;
        self.samples.clear();
        self.phase = Phase::Pending;
        PanOutcome::Claim
    }
    fn crossed(&self, pos: Pos) -> bool {
        (pos.0 - self.press.0).hypot(pos.1 - self.press.1) >= self.threshold
    }
    fn rebase(&mut self, axis: PanAxis) {
        self.anchor_x = self.press.0;
        self.anchor_cam = axis.cam_now;
        self.scale = axis.scale;
        self.max = axis.max.max(0.0);
        self.phase = Phase::Panning;
    }
    fn position(&mut self, x: f32) -> f32 {
        let raw = self.anchor_cam + (self.anchor_x - x) * self.scale;
        self.cam = raw.clamp(0.0, self.max);
        if raw != self.cam {
            self.anchor_x = x;
            self.anchor_cam = self.cam;
        }
        self.cam
    }
    pub fn move_to(&mut self, pos: Pos, t: f32, axis: PanAxis) -> PanOutcome {
        if self.phase == Phase::Pending {
            if !self.crossed(pos) {
                return PanOutcome::None;
            }
            self.rebase(axis);
        }
        if self.phase != Phase::Panning {
            return PanOutcome::Pass;
        }
        let cam = self.position(pos.0);
        self.samples
            .retain(|(sample_t, _)| t - *sample_t <= VELOCITY_WINDOW_S);
        self.samples.push((t, cam));
        if self.samples.len() > MAX_SAMPLES {
            self.samples.remove(0);
        }
        PanOutcome::SetVisual(cam)
    }
    // The cross-plan event adapter contract pins these arguments.
    #[allow(clippy::too_many_arguments)]
    pub fn release(
        &mut self,
        button: Option<PanButton>,
        pos: Pos,
        t: f32,
        axis: PanAxis,
        release: PanRelease,
        up_out: bool,
        click_valid: bool,
    ) -> PanOutcome {
        if self.phase == Phase::Idle {
            return PanOutcome::None;
        }
        if button != self.trigger {
            return PanOutcome::Pass;
        }
        if up_out {
            return self.cancel();
        }
        if self.phase == Phase::Pending {
            if !self.crossed(pos) {
                self.phase = Phase::Idle;
                self.trigger = None;
                return if click_valid {
                    PanOutcome::ReplayClick
                } else {
                    PanOutcome::DropClick
                };
            }
            self.rebase(axis);
        }
        if self.phase != Phase::Panning {
            return PanOutcome::None;
        }
        let v = estimate_velocity(&self.samples, t);
        let cam = self.position(pos.0);
        self.trigger = None;
        match release {
            PanRelease::Free if v != 0.0 => {
                self.glide = Some(Glide {
                    pos: cam,
                    vel: v,
                    min: 0.0,
                    max: self.max,
                });
                self.phase = Phase::Gliding;
                PanOutcome::StartGlide
            }
            PanRelease::Free => {
                self.phase = Phase::Idle;
                PanOutcome::Settle(cam)
            }
            PanRelease::SnapToColumn => {
                self.phase = Phase::Idle;
                PanOutcome::CommitSnap {
                    projected_rest: (cam + v / GLIDE_DECAY).clamp(0.0, self.max),
                }
            }
        }
    }
    pub fn observe_down(&mut self, button: Option<PanButton>, over_strip: bool) -> PanOutcome {
        if matches!(self.phase, Phase::Pending | Phase::Panning) && button != self.trigger
            || self.phase == Phase::Gliding && over_strip
        {
            self.cancel()
        } else {
            PanOutcome::Pass
        }
    }
    pub fn cancel(&mut self) -> PanOutcome {
        let outcome = match self.phase {
            Phase::Panning => PanOutcome::Settle(self.cam),
            Phase::Gliding => self
                .glide
                .map_or(PanOutcome::None, |glide| PanOutcome::Settle(glide.pos)),
            _ => PanOutcome::None,
        };
        self.phase = Phase::Idle;
        self.trigger = None;
        self.glide = None;
        self.samples.clear();
        outcome
    }
    pub fn deactivate(&mut self) -> PanOutcome {
        self.cancel()
    }
    pub fn step_glide(&mut self, dt: f32) -> PanOutcome {
        let Some(glide) = self.glide.as_mut() else {
            return PanOutcome::None;
        };
        if let Some(rest) = glide.step(dt) {
            self.glide = None;
            self.phase = Phase::Idle;
            PanOutcome::Settle(rest)
        } else {
            PanOutcome::SetVisual(glide.pos)
        }
    }
    pub fn abandon_glide_for_wheel(&mut self) -> Option<f32> {
        let pos = self.glide.take()?.pos;
        self.phase = Phase::Idle;
        Some(pos)
    }
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct UpOwnership {
    pub owned: Option<PanButton>,
}
impl UpOwnership {
    pub fn claim(&mut self, b: PanButton) {
        self.owned = Some(b);
    }
    pub fn on_down(&mut self, b: Option<PanButton>) {
        if self.owned.is_some() && self.owned == b {
            self.owned = None;
        }
    }
    pub fn on_move(&mut self, no_button_pressed: bool) {
        if no_button_pressed {
            self.owned = None;
        }
    }
    pub fn on_up(&mut self, b: Option<PanButton>, replaying: bool) -> bool {
        if !replaying && self.owned.is_some() && self.owned == b {
            self.owned = None;
            true
        } else {
            false
        }
    }
}
#[cfg(test)]
mod tests;
