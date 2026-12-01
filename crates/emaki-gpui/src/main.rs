//! Standalone native demo.
mod app;

use app::{EmakiWorkspace, language_for_path};
use gpui::{AppContext, Application, Bounds, WindowBounds, WindowOptions, px, size};
use std::path::PathBuf;

fn main() {
    let mut args = std::env::args().skip(1);
    let mut file = None;
    let mut video = None;
    let mut images = None;
    while let Some(arg) = args.next() {
        if arg == "--video" {
            video = args.next();
        } else if arg == "--images" {
            images = args.next().map(PathBuf::from);
        } else {
            file = Some(PathBuf::from(arg));
        }
    }
    let text = file
        .as_ref()
        .and_then(|p| std::fs::read_to_string(p).ok())
        .unwrap_or_else(|| "// Welcome to emaki\nfn main() {}\n".to_owned());
    let language = language_for_path(file.as_ref());
    Application::with_platform(gpui_platform::current_platform(false)).run(move |cx| {
        emaki_gpui::kit::bind_default_keys(cx);
        let bounds = Bounds::centered(None, size(px(1200.0), px(800.0)), cx);
        cx.open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                ..Default::default()
            },
            move |window, cx| {
                cx.new(|cx| {
                    EmakiWorkspace::new(
                        text.clone(),
                        language,
                        video.clone(),
                        images.clone(),
                        window,
                        cx,
                    )
                })
            },
        )
        .expect("failed to open emaki-gpui window");
        cx.activate(true);
    });
}
