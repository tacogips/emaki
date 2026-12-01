use emaki_diagram_core::camera::{DiagramCamera, FpPt, FpRect};
use emaki_diagram_core::formula::{GuideOp, eval_op};
use emaki_diagram_core::port::{lerp_span, transform_dir, transform_port};
use std::io::Write;
use std::process::{Command, Stdio};

fn compare(family: &str, cases: &[(String, String)]) {
    let path = std::env::var_os("EMAKI_ORACLE_PATH").map_or_else(
        || {
            std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .join("../../proofs/.lake/build/bin/oracle")
        },
        std::path::PathBuf::from,
    );
    let mut attempt = 0;
    let mut child = loop {
        match Command::new(&path)
            .arg(family)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
        {
            Ok(child) => break child,
            Err(e)
                if attempt < 2
                    && matches!(
                        e.kind(),
                        std::io::ErrorKind::NotFound | std::io::ErrorKind::ExecutableFileBusy
                    ) =>
            {
                attempt += 1;
                std::thread::sleep(std::time::Duration::from_millis(200));
            }
            Err(e)
                if e.kind() == std::io::ErrorKind::NotFound
                    && std::env::var("EMAKI_REQUIRE_ORACLE").as_deref() != Ok("1") =>
            {
                eprintln!("SKIPPED family={family}: oracle missing");
                return;
            }
            Err(e) => panic!("cannot start oracle {}: {e}", path.display()),
        }
    };
    let mut stdin = child.stdin.take().unwrap();
    let input = cases
        .iter()
        .map(|(s, _)| format!("{s}\n"))
        .collect::<String>();
    let writer = std::thread::spawn(move || stdin.write_all(input.as_bytes()));
    let output = child.wait_with_output().unwrap();
    writer.join().unwrap().unwrap();
    assert!(output.status.success());
    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<_> = stdout.lines().collect();
    assert_eq!(lines.len(), cases.len());
    for ((input, expected), actual) in cases.iter().zip(lines) {
        assert_eq!(&actual, expected, "family={family} input={input}");
    }
    assert!(cases.len() >= 250);
    println!(
        "COMPARED family={family} cases={} mismatches=0",
        cases.len()
    );
}
#[test]
fn diagram_formula() {
    let ops = [
        GuideOp::MulDiv,
        GuideOp::AddSub,
        GuideOp::AddDiv,
        GuideOp::IfElse,
        GuideOp::Abs,
        GuideOp::At2,
        GuideOp::Cat2,
        GuideOp::Cos,
        GuideOp::Max,
        GuideOp::Min,
        GuideOp::Mod,
        GuideOp::Pin,
        GuideOp::Sat2,
        GuideOp::Sin,
        GuideOp::Sqrt,
        GuideOp::Tan,
        GuideOp::Val,
    ];
    let mut cases = Vec::new();
    for i in 0..510_i64 {
        let tag = (i % 17) as usize;
        let (x, y, z) = if i < 91 {
            (1000, i * 60_000, 0)
        } else if i < 156 {
            (64, i - 91, 0)
        } else {
            (
                i - 300,
                (i * 79) % 1000 - 500,
                if i % 5 == 0 { 0 } else { i % 73 - 36 },
            )
        };
        cases.push((
            format!("100 200 0 1 50 {tag} 0 {x} 0 {y} 0 {z} 50"),
            eval_op(ops[tag], x, y, z).to_string(),
        ));
    }
    // Explicitly cover every sine degree and atan octant entry through the oracle.
    for i in 0..91 {
        cases.push((
            format!("1 1 0 1 50 13 0 1000000 0 {} 0 0 50", i * 60_000),
            eval_op(GuideOp::Sin, 1_000_000, i * 60_000, 0).to_string(),
        ));
    }
    for i in 0..65 {
        cases.push((
            format!("1 1 0 1 50 5 0 64 0 {i} 0 0 50"),
            eval_op(GuideOp::At2, 64, i, 0).to_string(),
        ));
    }
    let mut seed = 0x1234_5678_9abc_def0_u64;
    for i in 0..300 {
        let mut next = || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            (seed % 2_000_001) as i64 - 1_000_000
        };
        let (x, y, z) = (next(), next(), next());
        let tag = i % 17;
        cases.push((
            format!("100 200 0 1 50 {tag} 0 {x} 0 {y} 0 {z} 50"),
            eval_op(ops[tag], x, y, z).to_string(),
        ));
    }
    cases.push((
        "10 20 1 60 3 2 50 1 1 16 1 60 0 1 51 16 1 50 0 0 0 0 51".into(),
        "7".into(),
    ));
    compare("diagram_formula", &cases);
}
#[test]
fn diagram_camera() {
    let mut seed = 1234567_u64;
    let mut cases = Vec::new();
    for i in 0..300_i64 {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        let z = [500, 10000, 160000][i as usize % 3];
        let nz = [0, 500, 10000, 160000, 200000][i as usize % 5];
        let c = DiagramCamera::new(i - 150, 150 - i, z);
        let s = FpPt {
            x: i - 100,
            y: 80 - i,
        };
        let w = FpPt {
            x: (seed % 2001) as i64 - 1000,
            y: 200 - i,
        };
        let b = FpRect {
            min_x: -i,
            min_y: -100,
            max_x: i + 1,
            max_y: 200,
        };
        let (vw, vh, m) = (800, 600, i % 30);
        let a = c.world_to_screen(w);
        let q = c.screen_to_world(s);
        let t = c.zoom_at(s, nz);
        let f = DiagramCamera::fit_to_bounds(b, vw, vh, m);
        cases.push((
            format!(
                "{} {} {z} {} {} {} {} {nz} {} {} {} {} {vw} {vh} {m}",
                c.pan_x, c.pan_y, s.x, s.y, w.x, w.y, b.min_x, b.min_y, b.max_x, b.max_y
            ),
            format!(
                "{} {} {} {} {} {} {} {} {} {}",
                a.x, a.y, q.x, q.y, t.pan_x, t.pan_y, t.zoom, f.pan_x, f.pan_y, f.zoom
            ),
        ));
    }
    compare("diagram_camera", &cases);
}
#[test]
fn diagram_port() {
    let mut seed = 7654321_u64;
    let mut cases = Vec::new();
    for i in 0..300_i64 {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        let (ex, ey, w, h) = ((seed % 2001) as i64 - 1000, 100 - i, 101, 79);
        let rot = (i - 150) * 60_000;
        let fx = i % 2 != 0;
        let fy = i % 3 == 0;
        let span = i % 2;
        let pos = [0, 5000, 10000][i as usize % 3];
        let p = if span == 0 {
            FpPt { x: -5, y: 37 }
        } else {
            lerp_span(70, -10, -30, 50, pos)
        };
        let q = transform_port(ex, ey, w, h, rot, fx, fy, p.x, p.y);
        let d = transform_dir(-300000, rot, fx, fy);
        cases.push((
            format!(
                "{ex} {ey} {w} {h} {rot} {} {} -5 37 -300000 {span} 70 -10 -30 50 {pos}",
                i64::from(fx),
                i64::from(fy)
            ),
            format!("{} {} {d}", q.x, q.y),
        ));
    }
    compare("diagram_port", &cases);
}
