//! Standalone native demo.
mod app;

use app::{EmakiWorkspace, language_for_path};
use clap::Parser;
use gpui::{AppContext, Application, Bounds, WindowBounds, WindowOptions, px, size};
use std::path::PathBuf;

/// emaki GPUI kit demo: a carousel strip of editor, document, PDF, canvas and diagram panes.
#[derive(Parser, Debug)]
#[command(name = "emaki-gpui", version)]
struct Cli {
    /// Source file to open in the code editor pane.
    file: Option<PathBuf>,
    /// Video file for the document's media block (played through the `ffmpeg` binary).
    #[arg(long, value_name = "PATH")]
    video: Option<String>,
    /// Directory of scanned page images (png/jpg/webp, optional `<stem>.ocr.json`) shown in a Scans pane.
    #[arg(long, value_name = "DIR")]
    images: Option<PathBuf>,
    /// Title of the pane to focus at startup, for example `Diagram` (ASCII case-insensitive).
    #[arg(long, value_name = "TITLE")]
    focus: Option<String>,
    /// Enable Vim modal editing in the code editor pane after start-up (runtime toggle path).
    #[arg(long)]
    vim: bool,
}

fn main() {
    let Cli {
        file,
        video,
        images,
        focus,
        vim,
    } = Cli::parse();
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
                        focus.clone(),
                        vim,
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
