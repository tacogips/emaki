// Compile with the archived machine and trigger definitions, without GPUI.
include!("types.rs");
mod gesture {
    pub mod machine;
}
use gesture::machine::*;

fn main() {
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
