# User Q&A: GPUI Port (`design-gpui-port.md`)

## Q1 (non-blocking): Runtime `ffmpeg`/`ffprobe` for the default video provider

- **Context**: `design-gpui-port.md` §3.5 uses `FfmpegFrameSource` as the default `VideoFrameSource`.
  It spawns `ffprobe` and `ffmpeg` through `std::process`, which needs no `unsafe` or FFI crate. In-process
  AVFoundation decoding would need `unsafe` FFI, and that conflicts with `unsafe_code = deny`.
- **Default (applied unless changed)**: the binaries are looked up on `PATH`, and a host can override the
  path. When they are missing, the video block shows its poster and an `Unavailable` reason, and its
  controls are disabled. Hosts can plug in their own `VideoFrameSource`. Audio is not played.
- **Question**: Is the runtime dependency on `ffmpeg` for the demo and the default provider acceptable?
  Or should a different provider (for example an in-process native decoder, which would need a scoped
  exception to the `unsafe` lint) be designed instead?
- **Status**: Open, non-blocking. Implementation proceeds with the default.

## Q2 (non-blocking): Vim status bar placement

- **Context**: `design-gpui-port.md` §3.7.3 adds `vim_status_bar(&VimSnapshot, VimStatusTheme)` and
  `CodeEditorEvent::VimStateChanged`.
- **Default (applied unless changed)**: the host composes the bar below its `CodeEditorPart`. It listens for
  `VimStateChanged` and reads `vim_snapshot()`. `CodeEditorConfig` gets no `show_vim_status` flag, and the
  part's own layout is unchanged.
- **Question**: Should `CodeEditorPart` also be able to render the bar itself behind a
  `CodeEditorConfig::show_vim_status` flag?
- **Status**: Open, non-blocking. Implementation proceeds with the default.
