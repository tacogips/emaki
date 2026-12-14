#![allow(dead_code, unused_imports)]
mod canvas;
mod doc;
mod palette;
mod rich;

use doc::Edit;
use rich::{ElementDisplay, ElementMetrics, MediaKind, MediaPlayback, PlaybackState,
           RichElement, RichSpan};

fn mappings() {
    for left in 0..=6 {
        for right in left..=6 {
            for insert in ["", "x", "日", "🦀"] {
                let e = Edit::new(left, right, insert);
                let n = insert.len();
                for from in 0..=6 {
                    let el = RichElement {
                        id: u64::MAX, pos: from, display: ElementDisplay::Inline,
                        media: MediaKind::Canvas { canvas_id: 1, title: "図".into() },
                        metrics: ElementMetrics::clamped(100., 60., 50.),
                    };
                    let pos = el.map_through(&e).map_or(0, |a| a.pos + 1);
                    println!("E,{left},{right},{n},{from},{pos}");
                    for to in from+1..=6 {
                        for inclusive in [false, true] {
                            let span = RichSpan {
                                from, to, inclusive, bold: Some(false), italic: Some(true),
                                underline: None, strike: None, font_size: Some(24.),
                                color: None, highlight: None,
                            };
                            let (a, b) = span.map_through(&e).map_or((0, 0), |s| (s.from, s.to));
                            println!("S,{left},{right},{n},{from},{to},{},{a},{b}", inclusive as u8);
                        }
                    }
                }
            }
        }
    }
}

fn metrics() {
    let inputs = [-1., 0., 0.5, 1., 29.25, 4000., 4001., 10000., 10001.];
    for w in inputs {
        for h in inputs {
            for a in inputs {
                let m = ElementMetrics::clamped(w, h, a);
                println!("M,{},{},{},{},{},{}", w.to_bits(), h.to_bits(), a.to_bits(),
                         m.width.to_bits(), m.height.to_bits(), m.ascent.to_bits());
            }
        }
    }
}

fn playback(duration: u64, rate: u32) {
    let mut p = MediaPlayback::default();
    let limit = u64::MAX;
    for (op, arg) in [(0,0), (2,0), (1,duration), (2,0), (4,0), (4,0), (5,5),
                      (3,0), (6,duration/2), (6,limit), (7,123), (2,0), (7,9),
                      (6,1), (4,0), (5,limit), (8,0), (9,0), (1,duration), (6,0)] {
        match op {
            0 => (),
            1 => p.loaded(arg, rate),
            2 => p.play(),
            3 => p.pause(),
            4 => p.begin_loading(),
            5 => p.presented(arg),
            6 => { p.seek(arg); }
            7 => p.stream_ended(Some(arg)),
            8 => p.stream_ended(None),
            9 => p.failed("再生不可".into()),
            _ => unreachable!(),
        }
        let state = match &p.state {
            PlaybackState::Unloaded => 0, PlaybackState::Loading => 1,
            PlaybackState::Ready => 2, PlaybackState::Playing => 3,
            PlaybackState::Paused => 4, PlaybackState::Ended => 5,
            PlaybackState::Unavailable(s) if s == "no video frames" => 6,
            PlaybackState::Unavailable(s) if s == "再生不可" => 7,
            _ => unreachable!(),
        };
        println!("P,{op},{arg},{rate},{state},{},{},{},{},{},{},{},{}", p.position_slot,
                 p.rate, p.last_slot, p.last_slot_exact as u8, p.duration_ms,
                 p.position_ms(), p.slot_for_ms(limit), p.controls_enabled() as u8);
    }
}

fn main() {
    mappings();
    metrics();
    for duration in [0, 1, 999, 1000, 1001, 9007199254740993, u64::MAX/2, u64::MAX-1, u64::MAX] {
        for rate in [0, 1, 3, 60, 1000, u32::MAX] {
            playback(duration, rate);
        }
    }
}
