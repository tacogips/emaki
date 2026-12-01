//! Space-separated wire format; `\e` represents an empty string.
use super::{FrontendCommand as C, MediaKindWire as M};
use crate::lasso::{HitBox, LassoTarget, SurfacePt, TargetKind};
fn esc(s: &str) -> String {
    if s.is_empty() {
        return "\\e".into();
    }
    let mut out = String::new();
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            ' ' => out.push_str("\\s"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            _ => out.push(c),
        }
    }
    out
}
fn unesc(s: &str) -> Option<String> {
    if s == "\\e" {
        return Some(String::new());
    }
    if s.is_empty() {
        return None;
    }
    let mut out = String::new();
    let mut chars = s.chars();
    while let Some(c) = chars.next() {
        if c == '\\' {
            out.push(match chars.next()? {
                '\\' => '\\',
                's' => ' ',
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                _ => return None,
            });
        } else if matches!(c, '\n' | '\r' | '\t') {
            return None;
        } else {
            out.push(c);
        }
    }
    Some(out)
}
pub fn encode(cmd: &C) -> String {
    let mut v: Vec<String> = Vec::new();
    macro_rules! fields { ($tag:expr $(, $x:expr)*) => {{ v.push($tag.into()); $(v.push($x.to_string());)* }} }
    match cmd {
        C::InsertText(s) => fields!("InsertText", esc(s)),
        C::DeleteBackward => fields!("DeleteBackward"),
        C::DeleteForward => fields!("DeleteForward"),
        C::SetSelection { anchor, head } => fields!("SetSelection", anchor, head),
        C::Undo => fields!("Undo"),
        C::Redo => fields!("Redo"),
        C::ScrollTo(x) => fields!("ScrollTo", x),
        C::InsertElement { anchor, media } => {
            fields!("InsertElement", anchor);
            match media {
                M::Image { src, alt } => fields!("Image", esc(src), esc(alt)),
                M::Custom { kind, payload } => fields!("Custom", esc(kind), esc(payload)),
                M::Video {
                    src,
                    poster,
                    duration_ms,
                    playing,
                    position_ms,
                } => {
                    fields!("Video", esc(src));
                    match poster {
                        Some(p) => fields!("Some", esc(p)),
                        None => fields!("None"),
                    };
                    v.extend([
                        duration_ms.to_string(),
                        playing.to_string(),
                        position_ms.to_string(),
                    ]);
                }
            }
        }
        C::SeekVideo { id, t_ms } => fields!("SeekVideo", id, t_ms),
        C::CanvasAddRect { x0, y0, x1, y1 } => fields!("CanvasAddRect", x0, y0, x1, y1),
        C::CanvasDelete(id) => fields!("CanvasDelete", id),
        C::CanvasUndo => fields!("CanvasUndo"),
        C::CanvasRedo => fields!("CanvasRedo"),
        C::ComposerInsert(s) => fields!("ComposerInsert", esc(s)),
        C::Submit => fields!("Submit"),
        C::StartStream => fields!("StartStream"),
        C::AppendStream { id, chunk } => fields!("AppendStream", id, esc(chunk)),
        C::FinishStream(id) => fields!("FinishStream", id),
        C::NavigateHistory(i) => fields!("NavigateHistory", i),
        C::LassoSelect { poly, targets } => {
            fields!("LassoSelect", poly.len());
            for p in poly {
                v.extend([p.x.to_string(), p.y.to_string()]);
            }
            v.push(targets.len().to_string());
            for t in targets {
                let b = t.hit_box;
                v.extend([
                    b.x0.to_string(),
                    b.y0.to_string(),
                    b.x1.to_string(),
                    b.y1.to_string(),
                ]);
                match t.kind {
                    TargetKind::TextSpan { block_id, from, to } => {
                        fields!("TextSpan", block_id, from, to)
                    }
                    TargetKind::MediaElement { id } => fields!("MediaElement", id),
                }
            }
        }
    }
    v.join(" ")
}
pub fn decode(line: &str) -> Option<C> {
    let mut it = line.split(' ');
    macro_rules! n {
        () => {
            it.next()?.parse().ok()?
        };
    }
    macro_rules! s {
        () => {
            unesc(it.next()?)?
        };
    }
    let cmd = match it.next()? {
        "InsertText" => C::InsertText(s!()),
        "DeleteBackward" => C::DeleteBackward,
        "DeleteForward" => C::DeleteForward,
        "SetSelection" => C::SetSelection {
            anchor: n!(),
            head: n!(),
        },
        "Undo" => C::Undo,
        "Redo" => C::Redo,
        "ScrollTo" => C::ScrollTo(n!()),
        "InsertElement" => {
            let anchor = n!();
            let media = match it.next()? {
                "Image" => M::Image {
                    src: s!(),
                    alt: s!(),
                },
                "Custom" => M::Custom {
                    kind: s!(),
                    payload: s!(),
                },
                "Video" => {
                    let src = s!();
                    let poster = match it.next()? {
                        "Some" => Some(s!()),
                        "None" => None,
                        _ => return None,
                    };
                    M::Video {
                        src,
                        poster,
                        duration_ms: n!(),
                        playing: n!(),
                        position_ms: n!(),
                    }
                }
                _ => return None,
            };
            C::InsertElement { anchor, media }
        }
        "SeekVideo" => C::SeekVideo {
            id: n!(),
            t_ms: n!(),
        },
        "CanvasAddRect" => C::CanvasAddRect {
            x0: n!(),
            y0: n!(),
            x1: n!(),
            y1: n!(),
        },
        "CanvasDelete" => C::CanvasDelete(n!()),
        "CanvasUndo" => C::CanvasUndo,
        "CanvasRedo" => C::CanvasRedo,
        "ComposerInsert" => C::ComposerInsert(s!()),
        "Submit" => C::Submit,
        "StartStream" => C::StartStream,
        "AppendStream" => C::AppendStream {
            id: n!(),
            chunk: s!(),
        },
        "FinishStream" => C::FinishStream(n!()),
        "NavigateHistory" => C::NavigateHistory(n!()),
        "LassoSelect" => {
            let count: usize = n!();
            if count > line.len() / 2 {
                return None;
            }
            let mut poly = Vec::new();
            for _ in 0..count {
                poly.push(SurfacePt { x: n!(), y: n!() });
            }
            let count: usize = n!();
            if count > line.len() / 2 {
                return None;
            }
            let mut targets = Vec::new();
            for _ in 0..count {
                let hit_box = HitBox {
                    x0: n!(),
                    y0: n!(),
                    x1: n!(),
                    y1: n!(),
                };
                let kind = match it.next()? {
                    "TextSpan" => TargetKind::TextSpan {
                        block_id: n!(),
                        from: n!(),
                        to: n!(),
                    },
                    "MediaElement" => TargetKind::MediaElement { id: n!() },
                    _ => return None,
                };
                targets.push(LassoTarget { hit_box, kind });
            }
            C::LassoSelect { poly, targets }
        }
        _ => return None,
    };
    if it.next().is_some() { None } else { Some(cmd) }
}
