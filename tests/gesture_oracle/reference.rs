// Compile with the archived machine and trigger definitions, without GPUI.
include!("types.rs");
extern crate self as emaki_core;
pub mod strip { pub type PaneId = u64; }
mod stack;
mod gesture {
    pub mod machine;
    pub mod placement;
}
use gesture::machine::*;

fn main() {
    if std::env::args().nth(1).as_deref() == Some("placement") { placement_cases(); return; }
    let trigger = PanTrigger { button: PanButton::Right, modifiers: PanModifiers::default() };
    for case in 0..384 {
        let mut pan = DragPan::new(4.0);
        let axis = PanAxis {
            cam_now: [0., 250., 500.][case % 3],
            scale: [0.5, 1., 2., 4.][case / 3 % 4],
            max: 500.,
        };
        let dx = [-20, -3, -1, 1, 3, 20, 80, -80][case / 12 % 8];
        let moves = [0, 2, 8, 24][case / 96];
        let mut tick = 0;
        let mut emit = |pan: &DragPan, op: &str, x: i32, ms: i32, out: PanOutcome| {
            let (event, value) = match out {
                PanOutcome::SetVisual(x) => ("visual", x),
                PanOutcome::Settle(x) => ("settle", x),
                PanOutcome::CommitSnap { projected_rest } => ("snap", projected_rest),
                PanOutcome::StartGlide => ("glide", 0.),
                PanOutcome::Pass => ("pass", 0.),
                PanOutcome::Claim => ("claim", 0.),
                PanOutcome::ReplayClick => ("replay", 0.),
                PanOutcome::DropClick => ("drop", 0.),
                PanOutcome::None => ("none", 0.),
            };
            println!("{case} {tick} {} {} {op} {x} {ms} {:?} {} {event} {value}",
                axis.cam_now, (axis.scale * 2.) as i32, pan.phase(), pan.trigger_button().is_some() as u8);
            tick += 1;
        };
        let out = pan.begin(trigger, (0., 0.));
        emit(&pan, "begin", 0, 0, out);
        let mut x = 0;
        for i in 1..=moves {
            x += if i > 18 { -dx } else { dx };
            let ms = i * 4;
            let out = pan.move_to((x as f32, 0.), ms as f32 / 1000., axis);
            emit(&pan, "move", x, ms, out);
        }
        let ms = moves * 4 + if case % 11 == 0 { 60 } else { 1 };
        let t = ms as f32 / 1000.;
        let pos = (x as f32, 0.);
        let out = pan.release(Some(PanButton::Left), pos, t, axis, PanRelease::Free, false, true);
        emit(&pan, "wrong", x, ms, out);
        let (op, out) = match case % 8 {
            0 => ("cancel", pan.cancel()),
            1 => ("invalid", pan.release(Some(trigger.button), pos, t, axis, PanRelease::Free, false, false)),
            2 | 3 => ("snap", pan.release(Some(trigger.button), pos, t, axis, PanRelease::SnapToColumn, false, true)),
            _ => ("free", pan.release(Some(trigger.button), pos, t, axis, PanRelease::Free, false, true)),
        };
        emit(&pan, op, x, ms, out);
        for i in 0..320 {
            if pan.phase() == Phase::Idle { break; }
            let dt = [8, 16, 60][i % 3];
            let out = pan.step_glide(dt as f32 / 1000.);
            emit(&pan, "step", 0, dt, out);
            if i == 2 && case % 8 == 4 {
                let out = pan.abandon_glide_for_wheel().map_or(PanOutcome::None, PanOutcome::Settle);
                emit(&pan, "wheel", 0, 0, out);
            }
        }
        assert_eq!(pan.phase(), Phase::Idle);
    }
}

fn placement_cases() {
    use gesture::placement::*;
    use stack::RectF;
    let rects = [(0, RectF{x:0.,y:0.,w:100.,h:50.}),
                 (u64::MAX, RectF{x:80.,y:0.,w:100.,h:50.})];
    let points = [(-1.,0.),(0.,0.),(79.,25.),(80.,49.),(99.,50.),(100.,0.),(179.,49.),(180.,10.)];
    for a in points {
        for b in points {
            for mask in 0..256 {
                let on = |bit| mask & bit != 0;
                let press = PlacementSnapshot {
                    mode: BasisMode::Normal, camera: 10., viewport:(180.,50.), origin:(0.,0.),
                    layout_epoch: 1, target:pane_at(a,&rects), animating:on(1)
                };
                let mut now = press.clone();
                now.target = pane_at(b,&rects);
                if on(2) { now.mode = BasisMode::Overview{zoom_pct:45}; }
                if on(4) { now.camera += 1.; }
                if on(8) { now.layout_epoch += 1; }
                if on(16) { now.origin.0 += 1.; }
                if on(32) { now.viewport.1 += 1.; }
                let moved = placement_moved_step(on(64), &press,&now,on(128),false,false);
                let valid = click_still_valid(&press,&now,moved,a,b,&rects);
                println!("{} {} {} {} {mask} {} {}",a.0,a.1,b.0,b.1,moved as u8,valid as u8);
            }
        }
    }
}
