// Reference only. The typed corpus is independent of either wire format.
use emaki_core::lasso::{HitBox, LassoTarget, SurfacePt, TargetKind};
use emaki_core::protocol::{BackendEngine, FrontendCommand as Cmd, MediaKindWire as Media,
                          StatePatch as Patch, decode, encode};
use std::io::{self, BufRead};

fn hex(s: &str) -> String {
    s.bytes().map(|b| format!("{b:02x}")).collect()
}

fn command(op: &str, a: u64, b: u64, value: String) -> Cmd {
    let anchor = a as usize;
    match op {
        "insert" => Cmd::InsertText(value),
        "back" => Cmd::DeleteBackward,
        "delete" => Cmd::DeleteForward,
        "select" => Cmd::SetSelection { anchor, head: b as usize },
        "undo" => Cmd::Undo,
        "redo" => Cmd::Redo,
        "scroll" => Cmd::ScrollTo(a as i64),
        "image" => Cmd::InsertElement { anchor, media: Media::Image { src: value, alt: "画像".into() } },
        "video" => Cmd::InsertElement { anchor, media: Media::Video {
            src: value, poster: (b != 0).then(String::new), duration_ms: 1000,
            playing: false, position_ms: 0,
        }},
        "custom" => Cmd::InsertElement { anchor, media: Media::Custom { kind: "図".into(), payload: value } },
        "seek" => Cmd::SeekVideo { id: a, t_ms: b },
        "rect" => Cmd::CanvasAddRect { x0: a as i32, y0: b as i32, x1: 100, y1: 90 },
        "remove" => Cmd::CanvasDelete(a),
        "unrect" => Cmd::CanvasUndo,
        "rerect" => Cmd::CanvasRedo,
        "compose" => Cmd::ComposerInsert(value),
        "submit" => Cmd::Submit,
        "start" => Cmd::StartStream,
        "append" => Cmd::AppendStream { id: a, chunk: value },
        "finish" => Cmd::FinishStream(a),
        "history" => Cmd::NavigateHistory(anchor),
        "lasso" => Cmd::LassoSelect {
            poly: [(0, 0), (20, 0), (20, 20), (0, 20)].into_iter()
                .map(|(x,y)| SurfacePt{x,y}).collect(),
            targets: vec![LassoTarget {
                hit_box: HitBox { x0: 1, y0: 1, x1: 5, y1: 5 },
                kind: TargetKind::TextSpan { block_id: 0, from: anchor, to: b as usize },
            }],
        },
        _ => panic!("unknown test operation {op}"),
    }
}

fn main() {
    let mut direct = BackendEngine::new("");
    let mut coded = BackendEngine::new("");
    for input in io::stdin().lock().lines() {
        let input = input.unwrap();
        let mut fields = input.split('\t');
        let op = fields.next().unwrap();
        let a = fields.next().unwrap().parse().unwrap();
        let b = fields.next().unwrap().parse().unwrap();
        let raw = fields.next().unwrap();
        let value = String::from_utf8((0..raw.len()).step_by(2)
            .map(|i| u8::from_str_radix(&raw[i..i+2],16).unwrap()).collect()).unwrap();
        let patch = if op == "reset" {
            direct = BackendEngine::new(&value);
            coded = BackendEngine::new(&value);
            Patch::None
        } else {
            let cmd = command(op, a, b, value);
            let decoded = decode(&encode(&cmd)).expect("Rust command encoding");
            assert_eq!(cmd, decoded);
            let p = direct.dispatch(cmd);
            assert_eq!(p, coded.dispatch(decoded));
            p
        };
        let f = direct.snapshot();
        assert_eq!(f, coded.snapshot());
        let tag = match patch {
            Patch::None => "none", Patch::SelectionChanged => "selection",
            Patch::DocChanged { revision } => {assert_eq!(revision, f.revision); "document"},
            Patch::CanvasChanged => "canvas", Patch::StreamChanged => "stream",
            Patch::LassoSelected => "lasso",
        };
        let stream = f.stream_entries.iter().map(|(id,s,on)| format!("{id}:{}:{}",u8::from(*on),hex(s)))
            .collect::<Vec<_>>().join(",");
        let shapes = f.canvas_shape_ids.iter().map(u64::to_string).collect::<Vec<_>>().join(",");
        let last = f.last_selection_text.as_deref().map(hex).unwrap_or_else(|| "-".into());
        println!("{tag}\t{}\t{}\t{}\t{}\t{stream}\t{shapes}\t{last}",
                 f.revision, f.selection.0, f.selection.1, hex(&f.text));
    }
}
