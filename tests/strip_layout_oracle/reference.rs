// Build the original four pure view modules alongside the archived reducer.
extern crate self as emaki_core;
mod strip;
mod stack;
mod spring;
mod overview;
mod tiers;
use strip::{CenterMode, StripCommand::*, StripMode, StripState, WidthSpec};

fn main() {
    for i in 0usize..512 {
        let n = i % 8;
        let width = [73, 300, 811, 1440][i / 8 % 4];
        let gap = [0, 9][i / 32 % 2];
        let camera = [0, 92, 100, 250, 495, 714, 1200, 4000][i / 64];
        let mut state = StripState {
            columns: vec![], focused_col: 0, camera_x: 0, gap, min_col_w: 1,
            center_mode: CenterMode::Never, mode: StripMode::Normal,
        };
        for p in 0..n {
            state.apply(InsertColumnAfter {
                pane: p as u64, width: WidthSpec::Fixed(93 + 31 * (p as u64 % 4))
            }, width);
        }
        let zoom = [25, 45, 80, 100][(i / 11) % 4];
        let overscan = i / 7 % 4;
        let ov = overview::overview_geometry(&state, width, zoom, camera);
        let levels = tiers::column_tiers(&state, width, camera, overscan);
        let snap = tiers::snap_target(&state, width, camera as f32);
        print!("view {i} {snap} {}", ov.extent);
        for (j, &(x, w)) in ov.columns.iter().enumerate() {
            print!(" {} {} {x} {w}", levels[j] as u8, ov.visible.contains(&j) as u8);
        }
        println!();
        let weights: Vec<_> = (0..n).map(|k| [0.25,1.,3.,9.,0.5][(k + i / 17) % 5]).collect();
        let h = [0.,79.,160.,164.,256.,390.,740.,2000.][i / 8 % 8];
        let dy = [-500.,-30.,0.,45.,500.][i / 3 % 5];
        let k = (i / 13) % n.max(1);
        print!("stack {i} {}", stack::join_weight(&weights));
        for v in stack::stack_heights(&weights, h).into_iter().chain(stack::drag_divider(&weights, k, dy, h)) {
            print!(" {v}");
        }
        println!();
    }
    for i in 0..32 {
        let mut s = spring::SpringCamera { position: 25., velocity: 0., target: (100 * i) as f32 };
        for j in 0..96 {
            if j == 12 { s.retarget(31.); }
            if j == 48 { s.set_position(149.); }
            if j == 54 { s.retarget(855.); }
            s.step([0.008, 0.016, 0.033, 0.1][(j+i)%4]);
            println!("spring {i} {j} {} {} {}", s.is_settled() as u8, s.position, s.velocity);
        }
    }
}
