use emaki_core::{format::format_document, highlight::LanguageId};
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};

fn compare(family: &str, cases: &[(String, String)]) {
    let path = std::env::var_os("EMAKI_ORACLE_PATH").map_or_else(
        || PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../proofs/.lake/build/bin/oracle"),
        PathBuf::from,
    );
    let mut child = match Command::new(&path)
        .arg(family)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
    {
        Ok(child) => child,
        Err(err)
            if err.kind() == std::io::ErrorKind::NotFound
                && std::env::var("EMAKI_REQUIRE_ORACLE").as_deref() != Ok("1") =>
        {
            eprintln!(
                "lean_oracle: SKIPPED family={family} — proofs/.lake/build/bin/oracle not found; run 'mise run formal:verify'"
            );
            return;
        }
        Err(err) => panic!("cannot start oracle {}: {err}", path.display()),
    };
    let mut stdin = child.stdin.take().unwrap();
    let input = cases
        .iter()
        .map(|(input, _)| format!("{input}\n"))
        .collect::<String>();
    let writer = std::thread::spawn(move || stdin.write_all(input.as_bytes()));
    let output = child.wait_with_output().unwrap();
    writer.join().unwrap().unwrap();
    assert!(
        output.status.success(),
        "oracle {family} exited {}",
        output.status
    );
    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<_> = stdout.lines().collect();
    assert_eq!(lines.len(), cases.len(), "oracle {family} line count");
    for (index, ((input, expected), actual)) in cases.iter().zip(lines).enumerate() {
        assert_eq!(
            actual, expected,
            "family={family} seed=0x123456789abcdef case={index} input={input}"
        );
    }
    assert!(cases.len() >= 200);
    println!(
        "lean_oracle: COMPARED family={family} cases={} mismatches=0",
        cases.len()
    );
}

fn encode(text: &str) -> String {
    let mut values = vec![text.chars().count().to_string()];
    values.extend(text.chars().map(|c| u32::from(c).to_string()));
    values.join(" ")
}

#[test]
fn format() {
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let alphabet = ['a', ' ', '\t', '漢', '😀', '\u{fffc}'];
    let mut texts = vec![String::new(), "漢😀\u{fffc} \t".into()];
    for _ in 0..200 {
        let mut text = String::new();
        for _ in 0..(seed as usize % 24) {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            text.push(alphabet[seed as usize % alphabet.len()]);
        }
        seed = seed.wrapping_add(1);
        texts.push(text);
    }
    let cases: Vec<_> = texts
        .iter()
        .map(|text| {
            (
                encode(text),
                encode(&format_document(LanguageId::PlainText, text)),
            )
        })
        .collect();
    compare("format", &cases);
}

#[test]
fn vim() {
    use emaki_core::doc::{Document, Selection};
    use emaki_core::vim::{CursorShape, VimController, VimMode, clamp_normal_col};
    let modes = [
        VimMode::Normal,
        VimMode::Insert,
        VimMode::Replace,
        VimMode::Visual,
        VimMode::VisualLine,
        VimMode::OperatorPending,
    ];
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..206 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let mode = i % modes.len();
        let col = (seed % 100) as usize;
        let len = if i < 6 {
            0
        } else {
            ((seed >> 8) % 100) as usize
        };
        let shape = match modes[mode].cursor_shape() {
            CursorShape::Bar => 0,
            CursorShape::Block => 1,
            CursorShape::Underline => 2,
        };
        let mut controller = VimController::new();
        if mode != 0 && mode != 2 {
            controller.handle_key(
                ["", "i", "R", "v", "V", "d"][mode],
                false,
                &Document::new("abc"),
                Selection::cursor(0),
            );
        }
        let mut escaped = controller.clone();
        escaped.handle_escape();
        controller.blur();
        let encode_state = |state: &VimController| {
            let snapshot = state.snapshot();
            format!(
                "{} {}",
                modes.iter().position(|m| *m == snapshot.mode).unwrap(),
                usize::from(!snapshot.pending.is_empty())
            )
        };
        cases.push((
            format!("{mode} {col} {len}"),
            format!(
                "{shape} {} {} {}",
                clamp_normal_col(col, len),
                encode_state(&escaped),
                encode_state(&controller)
            ),
        ));
    }
    compare("vim", &cases);
}

#[test]
fn diff() {
    use emaki_core::diff::{DiffOp, Hunk, align_hunk, apply_diff};
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..204 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let v = if i == 0 {
            [0; 4]
        } else {
            [
                seed as usize % 30,
                (seed >> 8) as usize % 30,
                (seed >> 16) as usize % 30,
                (seed >> 24) as usize % 30,
            ]
        };
        let source_head = if i % 2 == 0 { v[0] } else { v[3] };
        let h = Hunk {
            a_from: v[0],
            a_to: v[1],
            b_from: v[2],
            b_to: source_head,
        };
        let a = align_hunk(h);
        let applied = apply_diff(
            &[
                DiffOp::Equal(v[0]),
                DiffOp::Delete(v[1]),
                DiffOp::Insert(v[2]),
            ],
            &[source_head, v[1]],
        );
        let result = applied.map_or_else(
            || "0".to_owned(),
            |values| {
                format!(
                    "1 {} {}",
                    values.len(),
                    values
                        .iter()
                        .map(ToString::to_string)
                        .collect::<Vec<_>>()
                        .join(" ")
                )
            },
        );
        cases.push((
            format!("{} {} {} {}", v[0], v[1], v[2], source_head),
            format!(
                "{} {} {} {} {} {result}",
                a.paired, a.removed, a.added, a.a_fillers, a.b_fillers
            ),
        ));
    }
    compare("diff", &cases);
}

#[test]
fn rich() {
    use emaki_core::doc::Edit;
    use emaki_core::rich::{BlockLayout, ElementMetrics, RichSpan};
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..204 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let v = if i == 0 {
            [0; 7]
        } else {
            [
                seed as usize % 15000,
                (seed >> 9) as usize % 15000,
                (seed >> 18) as usize % 15000,
                (seed >> 27) as usize % 6000,
                (seed >> 36) as usize % 6000,
                (seed >> 44) as usize % 6000,
                (seed >> 52) as usize % 20,
            ]
        };
        let m = ElementMetrics::clamped(v[0] as f32, v[1] as f32, v[2] as f32);
        let l = BlockLayout {
            indent: v[3] as f32,
            space_before: v[4] as f32,
            space_after: v[5] as f32,
            heading_level: v[6] as u8,
            ..Default::default()
        }
        .clamped();
        let edit = Edit::new((v[0] % 5).min(v[1] % 5), (v[0] % 5).max(v[1] % 5), "x");
        let span = RichSpan {
            from: (v[2] % 5).min(v[3] % 5),
            to: (v[2] % 5).max(v[3] % 5),
            inclusive: v[6] % 2 == 1,
            bold: None,
            italic: None,
            underline: None,
            strike: None,
            font_size: None,
            color: None,
            highlight: None,
        };
        let mapped = span
            .map_through(&edit)
            .map_or_else(|| "0".to_owned(), |s| format!("1 {} {}", s.from, s.to));
        cases.push((
            v.iter()
                .map(ToString::to_string)
                .collect::<Vec<_>>()
                .join(" "),
            format!(
                "{} {} {} {} {} {} {} {mapped}",
                m.width,
                m.height,
                m.ascent,
                l.indent,
                l.space_before,
                l.space_after,
                l.heading_level
            ),
        ));
    }
    compare("rich", &cases);
}

#[test]
fn doc() {
    use emaki_core::doc::{Assoc, Document, Edit, Range, Selection};
    let original = "a漢😀b";
    let offsets: Vec<usize> = original
        .char_indices()
        .map(|(i, _)| i)
        .chain([original.len()])
        .collect();
    let alphabet = ['x', '漢', '😀', '\u{fffc}'];
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for _ in 0..240 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let x = seed as usize % 5;
        let y = (seed >> 8) as usize % 5;
        let (from, to) = (x.min(y), x.max(y));
        let pos = (seed >> 16) as usize % 5;
        let ch = alphabet[(seed >> 24) as usize % alphabet.len()];
        let edit = Edit::new(offsets[from], offsets[to], ch.to_string());
        let mut doc = Document::new(original);
        assert!(doc.apply_edit(&edit));
        let mapped = |assoc| {
            doc.as_str()[..edit.map_pos(assoc, offsets[pos])]
                .chars()
                .count()
        };
        let anchor = offsets.get(pos + 2).copied().unwrap_or(original.len() + 1);
        let selection = Selection::new(anchor, offsets[pos]).clamp(original.len());
        let range = Range::new(offsets[from.min(pos)], offsets[to.max(pos)]).map_through(&edit);
        let char_offset = |offset| doc.as_str()[..offset].chars().count();
        cases.push((
            format!("{from} {to} {pos} {}", u32::from(ch)),
            format!(
                "{} {} {} {} {} {} {}",
                mapped(Assoc::Before),
                mapped(Assoc::After),
                original[..selection.anchor].chars().count(),
                original[..selection.head].chars().count(),
                char_offset(range.from),
                char_offset(range.to),
                encode(doc.as_str())
            ),
        ));
    }
    compare("doc", &cases);
}

#[test]
fn canvas() {
    use emaki_core::canvas::{BBox, CanvasCamera, CanvasDoc, Pt, ShapeKind};
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..240 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let v = if i == 0 {
            [0, 0, 10, 10, 12, 5]
        } else {
            std::array::from_fn::<_, 6, _>(|j| ((seed >> (j * 9)) % 41) as i32 - 20)
        };
        let a = Pt::new(v[0] as f32, v[1] as f32);
        let b = Pt::new(v[2] as f32, v[3] as f32);
        let bounds = BBox::from_corners(a, b);
        let mut doc = CanvasDoc::new(1, "test");
        doc.add_shape(ShapeKind::Rect { a, b }, None);
        let hit = doc.hit_test(Pt::new(v[4] as f32, v[5] as f32)).unwrap_or(0);
        let zoom = [0, 100, 500][i % 3];
        let mut camera = CanvasCamera {
            pan_x: a.x,
            pan_y: a.y,
            zoom: 1.0,
        };
        let point = Pt::new(v[4] as f32, v[5] as f32);
        let world = camera.screen_to_world(point);
        let screen = camera.world_to_screen(point);
        camera.set_zoom(zoom as f32 / 100.0);
        cases.push((
            format!(
                "{} {zoom}",
                v.iter()
                    .map(ToString::to_string)
                    .collect::<Vec<_>>()
                    .join(" ")
            ),
            format!(
                "{} {} {} {} {hit} {} {} {} {} {}",
                bounds.min_x,
                bounds.min_y,
                bounds.max_x,
                bounds.max_y,
                (camera.zoom * 100.0).round() as i32,
                world.x,
                world.y,
                screen.x,
                screen.y
            ),
        ));
    }
    compare("canvas", &cases);
}

#[path = "lean_oracle/history_heightmap.rs"]
mod history_heightmap;
#[path = "lean_oracle/hop_decor.rs"]
mod hop_decor;
#[path = "lean_oracle/stream_lasso.rs"]
mod stream_lasso;
#[path = "lean_oracle/strip.rs"]
mod strip;
