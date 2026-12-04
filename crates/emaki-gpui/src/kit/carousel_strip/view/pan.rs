//! Window-level adapter for the display-free pan state machine.
use super::super::gesture::{
    machine::{self, PanAxis, PanOutcome, Phase},
    placement::{self, BasisMode, PlacementSnapshot},
};
use super::*;
use gpui::{DispatchPhase, MouseDownEvent, MouseMoveEvent, MouseUpEvent, PlatformInput};

fn button(b: MouseButton) -> Option<PanButton> {
    match b {
        MouseButton::Left => Some(PanButton::Left),
        MouseButton::Right => Some(PanButton::Right),
        MouseButton::Middle => Some(PanButton::Middle),
        _ => None,
    }
}
fn position(p: gpui::Point<gpui::Pixels>) -> (f32, f32) {
    (p.x.into(), p.y.into())
}

impl CarouselStripView {
    fn pan_axis(&self) -> PanAxis {
        let width = strip_width(
            &self.state.columns,
            self.vw,
            self.state.min_col_w,
            self.state.gap,
        );
        match self.state.mode {
            StripMode::Normal => PanAxis {
                cam_now: self.camera.position,
                scale: 1.0,
                max: width.saturating_sub(self.vw) as f32,
            },
            StripMode::Overview { zoom_pct } => {
                let extent = self.vw.saturating_mul(100) / u64::from(zoom_pct);
                PanAxis {
                    cam_now: self.overview_pos,
                    scale: 100.0 / zoom_pct as f32,
                    max: width.saturating_sub(extent) as f32,
                }
            }
        }
    }
    pub(super) fn pan_snapshot(&self, pos: (f32, f32)) -> PlacementSnapshot {
        let mode = match self.state.mode {
            StripMode::Normal => BasisMode::Normal,
            StripMode::Overview { zoom_pct } => BasisMode::Overview { zoom_pct },
        };
        PlacementSnapshot {
            mode,
            camera: self.pan_axis().cam_now,
            viewport: (self.vw as f32, self.height),
            origin: self.origin,
            layout_epoch: self.layout_epoch,
            target: placement::pane_at(pos, &self.rendered_rects),
            animating: self.transition_start.is_some()
                || !self.camera.is_settled()
                || self.drag.phase() == Phase::Gliding,
        }
    }
    pub(super) fn apply_pan_outcome(
        &mut self,
        outcome: PanOutcome,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        match outcome {
            PanOutcome::SetVisual(p) => match self.state.mode {
                StripMode::Normal => self.camera.set_position(p),
                StripMode::Overview { .. } => self.overview_pos = p,
            },
            PanOutcome::Settle(p) => match self.state.mode {
                StripMode::Normal => self.apply_command(
                    StripCommand::SetCameraX(p.round().max(0.0) as u64),
                    window,
                    cx,
                ),
                StripMode::Overview { .. } => self.overview_pos = p,
            },
            PanOutcome::CommitSnap { projected_rest } => {
                if matches!(self.state.mode, StripMode::Normal) {
                    let i = tiers::snap_target(&self.state, self.vw, projected_rest);
                    self.apply_command(StripCommand::FocusColumn(i), window, cx);
                }
            }
            // Event handlers must not call `window.request_animation_frame()` (it is
            // only valid during layout/prepaint/paint and panics here); `cx.notify()`
            // below re-renders, and render keeps requesting frames while gliding.
            PanOutcome::StartGlide => {}
            _ => {}
        }
        cx.notify();
    }
    pub(super) fn on_deactivate(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let outcome = self.drag.deactivate();
        self.apply_pan_outcome(outcome, window, cx);
        self.buttons_down.clear();
        self.press = None;
        self.stored_down = None;
        self.left_down = false;
    }
    pub(super) fn pan_listener(cx: &mut Context<Self>) -> impl IntoElement {
        let weak = cx.entity().downgrade();
        canvas(
            |_, _, _| (),
            move |_, (), window, _| {
                let down = weak.clone();
                window.on_mouse_event::<MouseDownEvent>(move |e, phase, window, cx| {
                    if phase != DispatchPhase::Capture {
                        return;
                    }
                    let _ = down.update(cx, |this, cx| {
                        if this.replaying {
                            return;
                        }
                        let btn = button(e.button);
                        let other = this.buttons_down.iter().any(|b| *b != e.button);
                        if !this.buttons_down.contains(&e.button) {
                            this.buttons_down.push(e.button);
                        }
                        this.owned_up.on_down(btn);
                        let over = this
                            .sentinel
                            .borrow()
                            .as_ref()
                            .is_some_and(|h| h.is_hovered_at(e.position, window));
                        if this.drag.phase() == Phase::Gliding && over {
                            let outcome = this.drag.observe_down(btn, over);
                            this.apply_pan_outcome(outcome, window, cx);
                        }
                        let pos = position(e.position);
                        let chrome = placement::hits_chrome(pos, &this.chrome_rects);
                        let m = e.modifiers;
                        let matched = machine::match_trigger(
                            &this.config.pan_triggers,
                            btn,
                            PanModifiers {
                                alt: m.alt,
                                shift: m.shift,
                                control: m.control,
                                platform: m.platform,
                            },
                        );
                        let active = matches!(
                            this.drag.phase(),
                            Phase::Pending | Phase::Panning | Phase::Gliding
                        );
                        if machine::claim_gate(
                            over,
                            chrome,
                            machine::press_eligible(other, chrome, active),
                            matched.is_some(),
                        ) {
                            if this.wheel_pending {
                                this.wheel_pending = false;
                                this.wheel_serial += 1;
                                this.commit_scroll(window, cx);
                            }
                            if let Some(trigger) = matched {
                                this.drag.begin(trigger, pos);
                                this.owned_up.claim(trigger.button);
                                this.stored_down = Some(e.clone());
                                this.press = Some((this.pan_snapshot(pos), pos));
                                this.placement_moved = false;
                                if e.button == MouseButton::Left {
                                    this.left_down = false;
                                }
                                cx.stop_propagation();
                            }
                        } else {
                            let outcome = this.drag.observe_down(btn, over);
                            this.apply_pan_outcome(outcome, window, cx);
                        }
                    });
                });
                let movement = weak.clone();
                window.on_mouse_event::<MouseMoveEvent>(move |e, phase, window, cx| {
                    if phase != DispatchPhase::Capture {
                        return;
                    }
                    let _ = movement.update(cx, |this, cx| {
                        if this.replaying {
                            return;
                        }
                        let no_button = e.pressed_button.is_none();
                        this.owned_up.on_move(no_button);
                        if no_button {
                            this.buttons_down.clear();
                        }
                        if matches!(this.drag.phase(), Phase::Pending | Phase::Panning) {
                            if no_button {
                                let outcome = this.drag.cancel();
                                this.apply_pan_outcome(outcome, window, cx);
                                this.press = None;
                                this.stored_down = None;
                            } else {
                                let axis = this.pan_axis();
                                let outcome = this.drag.move_to(
                                    position(e.position),
                                    this.pan_start.elapsed().as_secs_f32(),
                                    axis,
                                );
                                this.apply_pan_outcome(outcome, window, cx);
                                cx.stop_propagation();
                            }
                        }
                    });
                });
                let up = weak.clone();
                window.on_mouse_event::<MouseUpEvent>(move |e, phase, window, cx| {
                    if phase != DispatchPhase::Capture {
                        return;
                    }
                    let mut replay = None;
                    let _ = up.update(cx, |this, cx| {
                        if this.replaying {
                            return;
                        }
                        this.buttons_down.retain(|b| *b != e.button);
                        if !this.owned_up.on_up(button(e.button), false) {
                            return;
                        }
                        cx.stop_propagation();
                        if matches!(this.drag.phase(), Phase::Pending | Phase::Panning) {
                            let pos = position(e.position);
                            let current = this.pan_snapshot(pos);
                            let valid = this.press.as_ref().is_some_and(|(snapshot, start)| {
                                placement::click_still_valid(
                                    snapshot,
                                    &current,
                                    this.placement_moved,
                                    *start,
                                    pos,
                                    &this.rendered_rects,
                                )
                            });
                            let outside = pos.0 < this.origin.0
                                || pos.0 >= this.origin.0 + this.vw as f32
                                || pos.1 < this.origin.1
                                || pos.1 >= this.origin.1 + this.height;
                            let release = if matches!(this.state.mode, StripMode::Normal) {
                                this.config.pan_release
                            } else {
                                PanRelease::Free
                            };
                            let axis = this.pan_axis();
                            let outcome = this.drag.release(
                                button(e.button),
                                pos,
                                this.pan_start.elapsed().as_secs_f32(),
                                axis,
                                release,
                                outside,
                                valid,
                            );
                            if outcome == PanOutcome::ReplayClick {
                                replay = this.stored_down.take();
                            }
                            this.apply_pan_outcome(outcome, window, cx);
                        }
                        this.press = None;
                        this.stored_down = None;
                    });
                    if let Some(down_event) = replay {
                        let weak = up.clone();
                        let up_event = e.clone();
                        window.defer(cx, move |window, cx| {
                            let _ = weak.update(cx, |this, _| this.replaying = true);
                            window.dispatch_event(PlatformInput::MouseDown(down_event), cx);
                            window.dispatch_event(PlatformInput::MouseUp(up_event), cx);
                            let _ = weak.update(cx, |this, _| this.replaying = false);
                        });
                    }
                });
            },
        )
        .absolute()
        .size(px(0.0))
    }
}
