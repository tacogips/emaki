//! GPUI host for carousel panes.
mod pan;
use super::{
    gesture::{
        machine::{DragPan, Phase, UpOwnership},
        placement::{self, BasisMode, PlacementSnapshot, Pos},
    },
    input::{self, Action},
    overview,
    spring::SpringCamera,
    stack::{self, RectF},
    tiers::{self, VisibilityTier},
    *,
};
use emaki_core::strip::{
    PaneId, StripCommand, StripEvent, StripMode, StripState, WidthSpec, col_left, col_width,
    strip_width,
};
use gpui::{
    App, Context, EventEmitter, FocusHandle, Focusable, Hitbox, HitboxBehavior, MouseButton,
    MouseDownEvent, Render, ScrollEvent, Subscription, Window, canvas, div, prelude::*, px,
};
use std::{
    cell::RefCell,
    collections::HashMap,
    rc::Rc,
    time::{Duration, Instant},
};

pub struct CarouselStripView {
    state: StripState,
    config: StripConfig,
    panes: HashMap<PaneId, StripPaneEntry>,
    weights: HashMap<PaneId, f32>,
    next_id: PaneId,
    focus: FocusHandle,
    vw: u64,
    measured: bool,
    applied_vw: Option<u64>,
    height: f32,
    camera: SpringCamera,
    overview_pos: f32,
    drag: DragPan,
    owned_up: UpOwnership,
    buttons_down: Vec<MouseButton>,
    replaying: bool,
    stored_down: Option<MouseDownEvent>,
    press: Option<(PlacementSnapshot, Pos)>,
    placement_moved: bool,
    layout_epoch: u64,
    origin: Pos,
    sentinel: Rc<RefCell<Option<Hitbox>>>,
    basis_mode: BasisMode,
    rendered_rects: Vec<(PaneId, RectF)>,
    chrome_rects: Vec<RectF>,
    activation_sub: Option<Subscription>,
    pan_start: Instant,
    wheel_pending: bool,
    previous_tiers: HashMap<PaneId, VisibilityTier>,
    bounds: HashMap<PaneId, RectF>,
    transitions: HashMap<PaneId, (RectF, RectF)>,
    transition_start: Option<Instant>,
    layout_changed: bool,
    last_frame: Instant,
    left_down: bool,
    pinch_scale: f32,
    wheel_serial: u64,
    divider_drag: Option<(usize, usize, f32)>,
    header_drag: Option<(usize, f32)>,
    header_reordered: bool,
}
impl EventEmitter<CarouselStripEvent> for CarouselStripView {}
impl Focusable for CarouselStripView {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}

fn notify_plan(
    prev: &HashMap<PaneId, VisibilityTier>,
    state: &StripState,
    vw: u64,
    cam: u64,
    overscan: usize,
) -> Vec<(PaneId, VisibilityTier)> {
    let mut next = HashMap::new();
    for (column, tier) in state
        .columns
        .iter()
        .zip(tiers::column_tiers(state, vw, cam, overscan))
    {
        for pane in &column.panes {
            next.insert(*pane, tier);
        }
    }
    tiers::tier_changes(prev, &next)
}
impl CarouselStripView {
    pub fn new(config: StripConfig, cx: &mut Context<Self>) -> Self {
        let drag = DragPan::new(config.pan_threshold);
        Self {
            state: StripState {
                columns: vec![],
                focused_col: 0,
                camera_x: 0,
                gap: config.gap,
                min_col_w: config.min_col_w.max(1),
                center_mode: config.center_mode,
                mode: StripMode::Normal,
            },
            config,
            panes: HashMap::new(),
            weights: HashMap::new(),
            next_id: 0,
            focus: cx.focus_handle(),
            vw: 1,
            measured: false,
            applied_vw: None,
            height: 0.0,
            camera: SpringCamera {
                position: 0.0,
                velocity: 0.0,
                target: 0.0,
            },
            overview_pos: 0.0,
            drag,
            owned_up: UpOwnership::default(),
            buttons_down: Vec::new(),
            replaying: false,
            stored_down: None,
            press: None,
            placement_moved: false,
            layout_epoch: 0,
            origin: (0.0, 0.0),
            sentinel: Rc::new(RefCell::new(None)),
            basis_mode: BasisMode::Normal,
            rendered_rects: Vec::new(),
            chrome_rects: Vec::new(),
            activation_sub: None,
            pan_start: Instant::now(),
            wheel_pending: false,
            previous_tiers: HashMap::new(),
            bounds: HashMap::new(),
            transitions: HashMap::new(),
            transition_start: None,
            layout_changed: false,
            last_frame: Instant::now(),
            left_down: false,
            pinch_scale: 1.0,
            wheel_serial: 0,
            divider_drag: None,
            header_drag: None,
            header_reordered: false,
        }
    }
    pub fn state(&self) -> &StripState {
        &self.state
    }
    /// Index of the first column holding a pane titled `title` (ASCII case-insensitive).
    pub fn column_of_title(&self, title: &str) -> Option<usize> {
        self.state.columns.iter().position(|col| {
            col.panes.iter().any(|id| {
                self.panes
                    .get(id)
                    .is_some_and(|e| e.title.eq_ignore_ascii_case(title))
            })
        })
    }
    pub fn add_pane(
        &mut self,
        entry: StripPaneEntry,
        width: WidthSpec,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> PaneId {
        let id = self.next_id;
        self.next_id = self
            .next_id
            .checked_add(1)
            .expect("pane ID space exhausted");
        self.panes.insert(id, entry);
        self.weights.insert(id, 1.0);
        self.dispatch(
            StripCommand::InsertColumnAfter { pane: id, width },
            window,
            cx,
        );
        id
    }
    pub fn remove_pane(&mut self, id: PaneId, window: &mut Window, cx: &mut Context<Self>) {
        self.dispatch(StripCommand::ClosePane(id), window, cx);
        self.panes.remove(&id);
        self.weights.remove(&id);
        self.previous_tiers.remove(&id);
    }
    pub fn dispatch(&mut self, cmd: StripCommand, window: &mut Window, cx: &mut Context<Self>) {
        if matches!(self.drag.phase(), Phase::Panning | Phase::Gliding) {
            let outcome = self.drag.cancel();
            self.apply_pan_outcome(outcome, window, cx);
        }
        self.apply_command(cmd, window, cx);
    }
    fn apply_command(&mut self, cmd: StripCommand, _: &mut Window, cx: &mut Context<Self>) {
        if cmd == StripCommand::ConsumeRightIntoFocused {
            let i = self.state.focused_col;
            if let (Some(col), Some(right)) =
                (self.state.columns.get(i), self.state.columns.get(i + 1))
                && let Some(id) = right.panes.first()
            {
                let weights: Vec<_> = col
                    .panes
                    .iter()
                    .map(|p| *self.weights.get(p).unwrap_or(&1.0))
                    .collect();
                self.weights.insert(*id, stack::join_weight(&weights));
            }
        }
        let old_mode = self.state.mode;
        let events = self.state.apply(cmd, self.vw);
        if !events.is_empty() {
            self.layout_epoch = self.layout_epoch.wrapping_add(1);
        }
        for event in events {
            if matches!(event, StripEvent::LayoutChanged) {
                self.layout_changed = true;
            }
            cx.emit(CarouselStripEvent::Strip(event));
        }
        if let (StripMode::Normal, StripMode::Overview { zoom_pct }) = (old_mode, self.state.mode) {
            let extent = self.vw.saturating_mul(100) / u64::from(zoom_pct);
            self.overview_pos = overview::initial_overview_cam(
                self.state.camera_x,
                self.vw,
                extent,
                strip_width(
                    &self.state.columns,
                    self.vw,
                    self.state.min_col_w,
                    self.state.gap,
                ),
            ) as f32;
        }
        self.camera.retarget(self.state.camera_x as f32);
        cx.notify();
    }
    fn scroll(&mut self, event: &ScrollEvent, window: &mut Window, cx: &mut Context<Self>) {
        if self.left_down {
            return;
        }
        if matches!(self.drag.phase(), Phase::Pending | Phase::Panning) {
            return;
        }
        let delta = event.delta.pixel_delta(px(40.0));
        let dx = f32::from(delta.x);
        let dy = f32::from(delta.y);
        let d = if matches!(self.state.mode, StripMode::Overview { .. }) {
            if dx.abs() > dy.abs() { dx } else { dy }
        } else if let Some(d) = tiers::wheel_axis(dx, dy, event.modifiers.shift, false) {
            d
        } else {
            return;
        };
        let d = input::wheel_delta(d, self.config.wheel_direction);
        if self.drag.phase() == Phase::Gliding {
            self.drag.abandon_glide_for_wheel();
        }
        let width = strip_width(
            &self.state.columns,
            self.vw,
            self.state.min_col_w,
            self.state.gap,
        );
        match self.state.mode {
            StripMode::Normal => {
                self.camera.set_position(
                    (self.camera.position - d).clamp(0.0, width.saturating_sub(self.vw) as f32),
                );
                if event.touch_phase == gpui::TouchPhase::Ended {
                    self.wheel_serial += 1;
                    self.wheel_pending = false;
                    self.commit_scroll(window, cx);
                } else {
                    self.wheel_serial += 1;
                    let serial = self.wheel_serial;
                    self.wheel_pending = true;
                    cx.spawn_in(window, async move |this, cx| {
                        cx.background_executor()
                            .timer(Duration::from_millis(150))
                            .await;
                        let _ = this.update_in(cx, |this, window, cx| {
                            if this.wheel_serial == serial
                                && matches!(this.state.mode, StripMode::Normal)
                            {
                                this.wheel_pending = false;
                                this.commit_scroll(window, cx);
                            }
                        });
                    })
                    .detach();
                }
            }
            StripMode::Overview { zoom_pct } => {
                let extent = self.vw.saturating_mul(100) / u64::from(zoom_pct);
                self.overview_pos = overview::clamp_overview_cam(
                    (self.overview_pos - d * 100.0 / zoom_pct as f32).max(0.0) as u64,
                    extent,
                    width,
                ) as f32;
            }
        }
        cx.stop_propagation();
        cx.notify();
    }
    fn exit_overview(&mut self, i: usize, window: &mut Window, cx: &mut Context<Self>) {
        if let StripMode::Overview { zoom_pct } = self.state.mode {
            let extent = self.vw.saturating_mul(100) / u64::from(zoom_pct);
            let start =
                overview::exit_spring_start(self.overview_pos.floor() as u64, self.vw, extent)
                    + self.overview_pos.fract();
            for cmd in overview::click_exit_commands(i) {
                self.dispatch(cmd, window, cx);
            }
            self.camera.set_position(start);
            self.camera.retarget(self.state.camera_x as f32);
        }
    }
    fn commit_scroll(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let cmd = match self.config.snap {
            SnapMode::Free => {
                StripCommand::SetCameraX(self.camera.position.round().max(0.0) as u64)
            }
            SnapMode::SnapToColumn => StripCommand::FocusColumn(tiers::snap_target(
                &self.state,
                self.vw,
                self.camera.position,
            )),
        };
        self.dispatch(cmd, window, cx);
    }
}
impl Render for CarouselStripView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        if self.activation_sub.is_none() {
            self.activation_sub = Some(cx.observe_window_activation(window, |this, window, cx| {
                if !window.is_window_active() {
                    this.on_deactivate(window, cx);
                }
            }));
        }
        if self.measured && self.applied_vw != Some(self.vw) {
            let first_measurement = self.applied_vw.is_none();
            self.applied_vw = Some(self.vw);
            if !self.state.columns.is_empty() {
                self.dispatch(
                    StripCommand::FocusColumn(self.state.focused_col),
                    window,
                    cx,
                );
                if first_measurement {
                    self.camera.set_position(self.state.camera_x as f32);
                }
            }
        }
        let now = Instant::now();
        let dt = now.duration_since(self.last_frame).as_secs_f32();
        if self.drag.phase() == Phase::Gliding {
            let outcome = self.drag.step_glide(dt);
            self.apply_pan_outcome(outcome, window, cx);
        } else if self.drag.phase() != Phase::Panning {
            self.camera.step(dt);
        }
        self.last_frame = now;
        let cam = self.camera.position.round().max(0.0) as u64;
        let overview_geometry = match self.state.mode {
            StripMode::Overview { zoom_pct } => Some(overview::overview_geometry(
                &self.state,
                self.vw,
                zoom_pct,
                self.overview_pos.floor() as u64,
            )),
            StripMode::Normal => None,
        };
        let changes = if let Some(g) = &overview_geometry {
            let mut next = HashMap::new();
            for (i, col) in self.state.columns.iter().enumerate() {
                let tier = if g.visible.contains(&i) {
                    VisibilityTier::Active
                } else if g
                    .visible
                    .iter()
                    .any(|&v| v.abs_diff(i) <= self.config.overscan_cols)
                {
                    VisibilityTier::Overscan
                } else {
                    VisibilityTier::Offscreen
                };
                for id in &col.panes {
                    next.insert(*id, tier);
                }
            }
            tiers::tier_changes(&self.previous_tiers, &next)
        } else {
            notify_plan(
                &self.previous_tiers,
                &self.state,
                self.vw,
                cam,
                self.config.overscan_cols,
            )
        };
        for (id, tier) in changes {
            self.previous_tiers.insert(id, tier);
            if let Some(callback) = self.panes.get(&id).and_then(|p| p.on_visibility.as_ref()) {
                callback(tier, window, cx);
            }
        }
        let mode = match self.state.mode {
            StripMode::Normal => BasisMode::Normal,
            StripMode::Overview { zoom_pct } => BasisMode::Overview { zoom_pct },
        };
        if self.basis_mode != mode {
            for rect in self.bounds.values_mut() {
                *rect = placement::convert_basis(*rect, self.basis_mode, mode);
            }
            for (from, to) in self.transitions.values_mut() {
                *from = placement::convert_basis(*from, self.basis_mode, mode);
                *to = placement::convert_basis(*to, self.basis_mode, mode);
            }
            self.basis_mode = mode;
        }
        let mut rects = HashMap::new();
        for (i, col) in self.state.columns.iter().enumerate() {
            let (x, w) = if let Some(g) = &overview_geometry {
                let (x, w) = g.columns[i];
                let StripMode::Overview { zoom_pct } = self.state.mode else {
                    unreachable!()
                };
                (
                    placement::overview_basis_x(x, self.overview_pos.floor() as u64, zoom_pct),
                    w,
                )
            } else {
                (
                    col_left(
                        &self.state.columns,
                        self.vw,
                        self.state.min_col_w,
                        self.state.gap,
                        i,
                    ) as f32,
                    col_width(col, self.vw, self.state.min_col_w) as f32,
                )
            };
            let weights: Vec<_> = col
                .panes
                .iter()
                .map(|p| *self.weights.get(p).unwrap_or(&1.0))
                .collect();
            let heights = stack::stack_heights(&weights, (self.height - 24.0).max(0.0));
            let mut y = 24.0;
            for (id, h) in col.panes.iter().zip(heights) {
                rects.insert(*id, RectF { x, y, w, h });
                y += h + stack::DIVIDER;
            }
        }
        if self.layout_changed {
            if let Some(start) = self.transition_start {
                let progress = now.duration_since(start).as_secs_f32()
                    / (stack::TRANSITION_MS as f32 / 1000.0);
                for (id, (from, to)) in &self.transitions {
                    self.bounds
                        .insert(*id, stack::interpolate_rect(*from, *to, progress));
                }
            }
            self.transitions = stack::transition_set(&self.bounds, &rects)
                .into_iter()
                .map(|(id, from, to)| (id, (from, to)))
                .collect();
            self.transition_start = (!self.transitions.is_empty()).then_some(now);
            if self.transition_start.is_some() {
                self.layout_epoch = self.layout_epoch.wrapping_add(1);
            }
            self.layout_changed = false;
        }
        let t = self.transition_start.map_or(1.0, |start| {
            now.duration_since(start).as_secs_f32() / (stack::TRANSITION_MS as f32 / 1000.0)
        });
        if t >= 1.0 {
            self.transitions.clear();
            self.transition_start = None;
        }
        self.bounds = rects.clone();
        if let Some((snapshot, pos)) = &self.press {
            let current = self.pan_snapshot(*pos);
            self.placement_moved = placement::placement_moved_step(
                self.placement_moved,
                snapshot,
                &current,
                self.transition_start.is_some(),
                !self.camera.is_settled(),
                self.drag.phase() == Phase::Gliding,
            );
        }
        let display_x = |x| match mode {
            BasisMode::Normal => placement::normal_display_x(x, self.camera.position),
            BasisMode::Overview { zoom_pct } => {
                placement::overview_display_x(x, self.overview_pos, zoom_pct)
            }
        };
        let origin = self.origin;
        let mut rendered_rects = Vec::new();
        let mut chrome_rects = Vec::new();
        let mut root = div()
            .relative()
            .size_full()
            .overflow_hidden()
            .key_context("CarouselStrip")
            .track_focus(&self.focus)
            .capture_any_mouse_down(cx.listener(|this, e: &gpui::MouseDownEvent, _, _| {
                if e.button == MouseButton::Left {
                    this.left_down = true;
                }
            }))
            .capture_any_mouse_up(cx.listener(|this, e: &gpui::MouseUpEvent, _, _| {
                if e.button == MouseButton::Left {
                    this.left_down = false;
                    this.divider_drag = None;
                    this.header_drag = None;
                }
            }))
            .on_mouse_up_out(
                MouseButton::Left,
                cx.listener(|this, _, _, _| {
                    this.left_down = false;
                    this.divider_drag = None;
                    this.header_drag = None;
                }),
            )
            .on_scroll(cx.listener(Self::scroll))
            .on_pinch(cx.listener(|this, e: &gpui::PinchEvent, w, cx| {
                if e.phase == gpui::TouchPhase::Started {
                    this.pinch_scale = 1.0;
                }
                this.pinch_scale *= 1.0 + e.delta;
                if this.pinch_scale < 0.85 && matches!(this.state.mode, StripMode::Normal) {
                    this.dispatch(StripCommand::ToggleOverview { zoom_pct: 45 }, w, cx);
                    this.pinch_scale = 1.0;
                } else if this.pinch_scale > 1.15
                    && matches!(this.state.mode, StripMode::Overview { .. })
                {
                    this.exit_overview(this.state.focused_col, w, cx);
                    this.pinch_scale = 1.0;
                }
            }))
            .on_mouse_move(cx.listener(|this, e: &gpui::MouseMoveEvent, w, cx| {
                if let Some((i, k, last)) = this.divider_drag
                    && let Some(col) = this.state.columns.get(i)
                {
                    let ids = col.panes.clone();
                    let weights: Vec<_> = ids
                        .iter()
                        .map(|id| *this.weights.get(id).unwrap_or(&1.0))
                        .collect();
                    let y = f32::from(e.position.y);
                    let new =
                        stack::drag_divider(&weights, k, y - last, (this.height - 24.0).max(0.0));
                    for (id, weight) in ids.into_iter().zip(new) {
                        this.weights.insert(id, weight);
                    }
                    this.divider_drag = Some((i, k, y));
                    cx.notify();
                }
                if let Some((i, start)) = this.header_drag {
                    let x = f32::from(e.position.x);
                    let right = x > start;
                    let neighbour = if right {
                        i.checked_add(1).filter(|j| *j < this.state.columns.len())
                    } else {
                        i.checked_sub(1)
                    };
                    if let (Some(j), StripMode::Overview { zoom_pct }) =
                        (neighbour, this.state.mode)
                    {
                        let threshold =
                            col_width(&this.state.columns[j], this.vw, this.state.min_col_w) as f32
                                * zoom_pct as f32
                                / 200.0;
                        if (x - start).abs() >= threshold {
                            this.dispatch(StripCommand::FocusColumn(i), w, cx);
                            this.dispatch(StripCommand::SwapColumns { right }, w, cx);
                            this.header_drag = Some((j, x));
                            this.header_reordered = true;
                        }
                    }
                }
            }))
            .on_action(cx.listener(|this, _: &FocusLeft, w, cx| {
                this.dispatch(input::command(Action::FocusLeft), w, cx)
            }))
            .on_action(cx.listener(|this, _: &FocusRight, w, cx| {
                this.dispatch(input::command(Action::FocusRight), w, cx)
            }))
            .on_action(cx.listener(|this, _: &FocusPaneUp, w, cx| {
                this.dispatch(input::command(Action::FocusPaneUp), w, cx)
            }))
            .on_action(cx.listener(|this, _: &FocusPaneDown, w, cx| {
                this.dispatch(input::command(Action::FocusPaneDown), w, cx)
            }))
            .on_action(cx.listener(|this, _: &MoveColumnLeft, w, cx| {
                this.dispatch(input::command(Action::MoveColumnLeft), w, cx)
            }))
            .on_action(cx.listener(|this, _: &MoveColumnRight, w, cx| {
                this.dispatch(input::command(Action::MoveColumnRight), w, cx)
            }))
            .on_action(cx.listener(|this, _: &CycleColumnWidth, w, cx| {
                this.dispatch(input::command(Action::CycleColumnWidth), w, cx)
            }))
            .on_action(cx.listener(|this, _: &ToggleMaximizeColumn, w, cx| {
                this.dispatch(input::command(Action::ToggleMaximizeColumn), w, cx)
            }))
            .on_action(cx.listener(|this, _: &ConsumeIntoColumn, w, cx| {
                this.dispatch(input::command(Action::ConsumeIntoColumn), w, cx)
            }))
            .on_action(cx.listener(|this, _: &ExpelFromColumn, w, cx| {
                this.dispatch(input::command(Action::ExpelFromColumn), w, cx)
            }))
            .on_action(cx.listener(|this, _: &ToggleOverview, w, cx| {
                this.dispatch(input::command(Action::ToggleOverview), w, cx)
            }));
        root = root.child(Self::pan_listener(cx));
        for (i, col) in self.state.columns.iter().enumerate() {
            let mounted = col
                .panes
                .iter()
                .any(|id| self.previous_tiers.get(id) != Some(&VisibilityTier::Offscreen));
            if !mounted {
                continue;
            }
            for (j, id) in col.panes.iter().enumerate() {
                let Some(entry) = self.panes.get(id) else {
                    continue;
                };
                let Some(mut rect) = rects.get(id).copied() else {
                    continue;
                };
                if let Some((from, to)) = self.transitions.get(id) {
                    rect = stack::interpolate_rect(*from, *to, t);
                }
                rect.x = display_x(rect.x);
                rendered_rects.push((
                    *id,
                    RectF {
                        x: rect.x + origin.0,
                        y: rect.y + origin.1,
                        ..rect
                    },
                ));
                let border = if i == self.state.focused_col && j == col.active_pane {
                    gpui::rgb(0x5288ff)
                } else {
                    gpui::rgb(0x333333)
                };
                root = root.child(
                    div()
                        .absolute()
                        .left(px(rect.x))
                        .top(px(rect.y))
                        .w(px(rect.w))
                        .h(px(rect.h))
                        .border_2()
                        .border_color(border)
                        .child(entry.view.clone()),
                );
            }
            for (k, id) in col
                .panes
                .iter()
                .enumerate()
                .take(col.panes.len().saturating_sub(1))
            {
                if let Some(rect) = rects.get(id) {
                    let rect = self
                        .transitions
                        .get(id)
                        .map_or(*rect, |(from, to)| stack::interpolate_rect(*from, *to, t));
                    let x = display_x(rect.x);
                    chrome_rects.push(RectF {
                        x: x + origin.0,
                        y: rect.y + rect.h + origin.1,
                        w: rect.w,
                        h: stack::DIVIDER,
                    });
                    root = root.child(
                        div()
                            .id(("strip-divider", *id))
                            .absolute()
                            .left(px(x))
                            .top(px(rect.y + rect.h))
                            .w(px(rect.w))
                            .h(px(stack::DIVIDER))
                            .cursor_row_resize()
                            .bg(gpui::rgb(0x777777))
                            .on_mouse_down(
                                MouseButton::Left,
                                cx.listener(move |this, e: &gpui::MouseDownEvent, _, _| {
                                    this.divider_drag = Some((i, k, f32::from(e.position.y)));
                                }),
                            ),
                    );
                }
            }
            if let Some(id) = col.panes.first()
                && let (Some(entry), Some(rect)) = (self.panes.get(id), rects.get(id))
            {
                let title = entry.title.clone();
                let rect = self
                    .transitions
                    .get(id)
                    .map_or(*rect, |(from, to)| stack::interpolate_rect(*from, *to, t));
                let x = display_x(rect.x);
                let w = rect.w;
                chrome_rects.push(RectF {
                    x: x + origin.0,
                    y: origin.1,
                    w,
                    h: 24.0,
                });
                root = root.child(
                    div()
                        .id(("strip-header", i))
                        .absolute()
                        .left(px(x))
                        .top(px(0.0))
                        .w(px(w))
                        .h(px(24.0))
                        .bg(if i == self.state.focused_col {
                            gpui::rgb(0x555577)
                        } else {
                            gpui::rgb(0x333333)
                        })
                        .child(title)
                        .on_mouse_down(
                            MouseButton::Left,
                            cx.listener(move |this, e: &gpui::MouseDownEvent, _, _| {
                                if matches!(this.state.mode, StripMode::Overview { .. }) {
                                    this.header_drag = Some((i, f32::from(e.position.x)));
                                    this.header_reordered = false;
                                }
                            }),
                        )
                        .on_click(cx.listener(move |this, _, window, cx| {
                            if this.header_reordered {
                                this.header_reordered = false;
                                return;
                            }
                            if matches!(this.state.mode, StripMode::Overview { .. }) {
                                this.exit_overview(i, window, cx);
                            } else {
                                this.dispatch(StripCommand::FocusColumn(i), window, cx);
                            }
                        })),
                );
            }
        }
        self.rendered_rects = rendered_rects;
        self.chrome_rects = chrome_rects;
        let entity = cx.entity();
        let sentinel = self.sentinel.clone();
        root = root.child(
            canvas(
                move |bounds, window, cx| {
                    entity.update(cx, |this, cx| {
                        this.origin = (f32::from(bounds.origin.x), f32::from(bounds.origin.y));
                        let vw = f32::from(bounds.size.width).max(1.0) as u64;
                        let h = f32::from(bounds.size.height);
                        if !this.measured || this.vw != vw || this.height != h {
                            this.measured = true;
                            this.vw = vw;
                            this.height = h;
                            cx.notify();
                        }
                    });
                    window.insert_hitbox(bounds, HitboxBehavior::Normal)
                },
                move |_, hitbox, _, _| {
                    *sentinel.borrow_mut() = Some(hitbox);
                },
            )
            .absolute()
            .size_full(),
        );
        if !self.camera.is_settled()
            || self.transition_start.is_some()
            || self.drag.phase() == Phase::Gliding
        {
            window.request_animation_frame();
        }
        root
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn measured_viewport_recenters_focused_column() {
        let mut state = StripState {
            columns: vec![],
            focused_col: 0,
            camera_x: 0,
            gap: 8,
            min_col_w: 1,
            center_mode: Default::default(),
            mode: StripMode::Normal,
        };
        for pane in 0..4 {
            state.apply(
                StripCommand::InsertColumnAfter {
                    pane,
                    width: WidthSpec::Proportion { num: 1, den: 2 },
                },
                1,
            );
        }
        assert_eq!(state.camera_x, 27);
        for vw in [1200, 800] {
            state.apply(StripCommand::FocusColumn(state.focused_col), vw);
            let left = col_left(
                &state.columns,
                vw,
                state.min_col_w,
                state.gap,
                state.focused_col,
            );
            let right = left + col_width(&state.columns[state.focused_col], vw, state.min_col_w);
            assert!(left >= state.camera_x && right <= state.camera_x + vw);
        }
    }
    #[test]
    fn offscreen_notifies_once() {
        let mut s = StripState {
            columns: vec![],
            focused_col: 0,
            camera_x: 0,
            gap: 0,
            min_col_w: 1,
            center_mode: Default::default(),
            mode: StripMode::Normal,
        };
        for pane in 0..2 {
            s.apply(
                StripCommand::InsertColumnAfter {
                    pane,
                    width: WidthSpec::Fixed(600),
                },
                600,
            );
        }
        let prev = HashMap::from([(0, VisibilityTier::Active), (1, VisibilityTier::Offscreen)]);
        let changes = notify_plan(&prev, &s, 600, 600, 0);
        assert_eq!(
            changes,
            vec![(0, VisibilityTier::Offscreen), (1, VisibilityTier::Active)]
        );
        let next = HashMap::from([(0, VisibilityTier::Offscreen), (1, VisibilityTier::Active)]);
        assert!(notify_plan(&next, &s, 600, 600, 0).is_empty());
    }
}
