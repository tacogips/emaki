//! Standalone GPUI Kit native binary for emaki.

use std::path::PathBuf;

use emaki_gpui::{EmakiWorkspace, language_for_path};
use gpui::{AppContext, Application, Bounds, WindowBounds, WindowOptions, px, size};
use gpui_component::Root;

const WELCOME_BUFFER: &str = r#"// emaki-gpui — GPUI Kit Editor + Syntax Format + Rich/Media/Canvas + Terminal (Vim + Hop)
//
// Modes:
//   Cmd+1  Code Editor (GPUI Kit Editor + tree-sitter + Syntax Format + Hop)
//   Cmd+2  Rich Text + Embedded Image / Video / Nodetto-style Drawing Canvas
//   Cmd+3  Terminal Emulator (shell-line-only input + Vim + Hop jump)

fn main() {
let greeting = "Hello from emaki on GPUI Kit!";
if !greeting.is_empty() {
println!("{greeting}");
}
}
"#;

fn main() {
    let file_path: Option<PathBuf> = std::env::args().nth(1).map(PathBuf::from);
    let initial_text = match &file_path {
        Some(path) => std::fs::read_to_string(path).unwrap_or_else(|_| String::new()),
        None => WELCOME_BUFFER.to_string(),
    };
    let language = language_for_path(file_path.as_ref());

    Application::with_platform(gpui_platform::current_platform(false)).run(move |cx| {
        gpui_component::init(cx);
        let bounds = Bounds::centered(None, size(px(1200.0), px(800.0)), cx);
        cx.open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(bounds)),
                ..Default::default()
            },
            move |window, cx| {
                let workspace = cx.new(|cx| {
                    EmakiWorkspace::new(
                        initial_text.clone(),
                        language,
                        file_path.clone(),
                        window,
                        cx,
                    )
                });
                cx.new(|cx| Root::new(workspace, window, cx))
            },
        )
        .expect("failed to open emaki-gpui window");
        cx.activate(true);
    });
}
