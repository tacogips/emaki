//! Video frame provider. Command construction follows the ffmpeg CLI and GPUI's
//! `gpui-pre/examples/image.rs` image presentation approach.
use std::{
    fmt,
    io::{Read, Write},
    path::PathBuf,
    process::{Child, ChildStdout, Command, Stdio},
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
    thread,
    time::{Duration, Instant},
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VideoInfo {
    pub w: u32,
    pub h: u32,
    pub rate: u32,
    pub duration_ms: u64,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RgbaFrame {
    pub w: u32,
    pub h: u32,
    pub bytes: Vec<u8>,
    pub slot: u64,
    pub pts_ms: u64,
}
pub trait FrameStream: Send {
    fn next_frame(&mut self) -> Option<Result<RgbaFrame, MediaError>>;
    /// A separate handle can interrupt a blocking read when supported by the provider.
    fn cancel_handle(&self) -> Option<Arc<dyn Fn() + Send + Sync>> {
        None
    }
}
pub trait VideoFrameSource: Send + Sync {
    fn probe(&self, src: &str) -> Result<VideoInfo, MediaError>;
    fn open(
        &self,
        src: &str,
        start_slot: u64,
        rate: u32,
        out: (u32, u32),
    ) -> Result<Box<dyn FrameStream>, MediaError>;
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MediaError {
    BinaryMissing(String),
    ProbeFailed(String),
    DecodeFailed { status: Option<i32>, stderr: String },
    Truncated,
}
impl fmt::Display for MediaError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}
impl std::error::Error for MediaError {}

pub struct FfmpegFrameSource {
    pub ffmpeg: PathBuf,
    pub ffprobe: PathBuf,
    pub output_rate: Option<u32>,
}
impl Default for FfmpegFrameSource {
    fn default() -> Self {
        Self {
            ffmpeg: "ffmpeg".into(),
            ffprobe: "ffprobe".into(),
            output_rate: None,
        }
    }
}
fn args(src: &str, slot: u64, rate: u32, out: (u32, u32)) -> Vec<String> {
    [
        "-nostdin".into(),
        "-v".into(),
        "error".into(),
        "-i".into(),
        src.into(),
        "-map".into(),
        "0:v:0".into(),
        "-an".into(),
        "-vf".into(),
        format!(
            "fps={rate}:round=up,trim=start_frame={slot},setpts=PTS-STARTPTS,scale={}:{}",
            out.0, out.1
        ),
        "-fps_mode".into(),
        "cfr".into(),
        "-f".into(),
        "rawvideo".into(),
        "-pix_fmt".into(),
        "rgba".into(),
        "pipe:1".into(),
    ]
    .into()
}
fn field<'a>(s: &'a str, key: &str) -> Option<&'a str> {
    let s = s
        .split_once(&format!("\"{key}\""))?
        .1
        .split_once(':')?
        .1
        .trim_start();
    if let Some(s) = s.strip_prefix('"') {
        Some(s.split_once('"')?.0)
    } else {
        Some(s.split([',', '}', '\n']).next()?.trim())
    }
}
fn rate(s: Option<&str>) -> u32 {
    let Some((a, b)) = s.and_then(|v| v.split_once('/')) else {
        return 30;
    };
    let Some((a, b)) = a.parse::<u64>().ok().zip(b.parse::<u64>().ok()) else {
        return 30;
    };
    if b == 0 || a == 0 {
        return 30;
    }
    ((a.saturating_add(b / 2) / b).clamp(1, 30)) as u32
}
fn duration_ms(s: &str) -> Option<u64> {
    let (whole, frac) = s.split_once('.').unwrap_or((s, ""));
    let seconds = whole.parse::<u64>().ok()?;
    let digits: String = frac.chars().take(3).collect();
    if !digits.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let ms = if digits.is_empty() {
        0
    } else {
        digits.parse::<u64>().ok()? * 10u64.pow(3 - digits.len() as u32)
    };
    seconds.checked_mul(1000)?.checked_add(ms)
}
fn parse_probe(json: &str, override_rate: Option<u32>) -> Result<VideoInfo, MediaError> {
    let stream = json
        .split_once("\"streams\"")
        .and_then(|(_, s)| s.split_once('{'))
        .and_then(|(_, s)| s.split_once('}'))
        .map(|(s, _)| s)
        .ok_or_else(|| MediaError::ProbeFailed("missing video stream".into()))?;
    let format = json.split_once("\"format\"").map_or("", |(_, s)| s);
    let w = field(stream, "width")
        .and_then(|v| v.parse().ok())
        .filter(|v| *v > 0)
        .ok_or_else(|| MediaError::ProbeFailed("invalid width".into()))?;
    let h = field(stream, "height")
        .and_then(|v| v.parse().ok())
        .filter(|v| *v > 0)
        .ok_or_else(|| MediaError::ProbeFailed("invalid height".into()))?;
    let duration_ms = field(stream, "duration")
        .and_then(duration_ms)
        .or_else(|| field(format, "duration").and_then(duration_ms))
        .ok_or_else(|| MediaError::ProbeFailed("missing duration".into()))?;
    let rate = override_rate.unwrap_or_else(|| rate(field(stream, "avg_frame_rate")));
    if rate == 0 {
        return Err(MediaError::ProbeFailed("zero output rate".into()));
    }
    Ok(VideoInfo {
        w,
        h,
        rate,
        duration_ms,
    })
}
impl VideoFrameSource for FfmpegFrameSource {
    fn probe(&self, src: &str) -> Result<VideoInfo, MediaError> {
        let output = Command::new(&self.ffprobe)
            .args([
                "-v",
                "error",
                "-select_streams",
                "v:0",
                "-show_entries",
                "stream=width,height,avg_frame_rate,duration:format=duration",
                "-of",
                "json",
                src,
            ])
            .output()
            .map_err(|e| MediaError::BinaryMissing(e.to_string()))?;
        if !output.status.success() {
            return Err(MediaError::ProbeFailed(
                String::from_utf8_lossy(&output.stderr).into_owned(),
            ));
        }
        parse_probe(&String::from_utf8_lossy(&output.stdout), self.output_rate)
    }
    fn open(
        &self,
        src: &str,
        start_slot: u64,
        rate: u32,
        out: (u32, u32),
    ) -> Result<Box<dyn FrameStream>, MediaError> {
        if rate == 0 || out.0 == 0 || out.1 == 0 {
            return Err(MediaError::ProbeFailed(
                "invalid output dimensions or rate".into(),
            ));
        }
        let frame_len = (out.0 as usize)
            .checked_mul(out.1 as usize)
            .and_then(|n| n.checked_mul(4))
            .ok_or_else(|| MediaError::ProbeFailed("frame size overflow".into()))?;
        let mut child = Command::new(&self.ffmpeg)
            .args(args(src, start_slot, rate, out))
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| MediaError::BinaryMissing(e.to_string()))?;
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| MediaError::ProbeFailed("missing stdout".into()))?;
        let mut stderr = child
            .stderr
            .take()
            .ok_or_else(|| MediaError::ProbeFailed("missing stderr".into()))?;
        let reader = thread::spawn(move || {
            let mut buf = Vec::new();
            let mut chunk = [0; 4096];
            while let Ok(n) = stderr.read(&mut chunk) {
                if n == 0 {
                    break;
                }
                let remaining = 65536usize.saturating_sub(buf.len());
                let _ = buf.write_all(&chunk[..n.min(remaining)]);
            }
            String::from_utf8_lossy(&buf).into_owned()
        });
        Ok(Box::new(FfmpegStream {
            child: Arc::new(Mutex::new(Some(child))),
            stdout,
            stderr: Some(reader),
            frame_len,
            out,
            rate,
            slot: start_slot,
            ended: false,
        }))
    }
}
struct FfmpegStream {
    child: Arc<Mutex<Option<Child>>>,
    stdout: ChildStdout,
    stderr: Option<thread::JoinHandle<String>>,
    frame_len: usize,
    out: (u32, u32),
    rate: u32,
    slot: u64,
    ended: bool,
}
fn cancel_child(child: &Mutex<Option<Child>>) {
    if let Ok(mut child) = child.lock()
        && let Some(mut child) = child.take()
    {
        let _ = child.kill();
        let _ = child.wait();
    }
}
impl FrameStream for FfmpegStream {
    fn cancel_handle(&self) -> Option<Arc<dyn Fn() + Send + Sync>> {
        let child = self.child.clone();
        Some(Arc::new(move || cancel_child(&child)))
    }
    fn next_frame(&mut self) -> Option<Result<RgbaFrame, MediaError>> {
        if self.ended {
            return None;
        }
        let mut bytes = vec![0; self.frame_len];
        let mut n = 0;
        while n < bytes.len() {
            match self.stdout.read(&mut bytes[n..]) {
                Ok(0) => break,
                Ok(size) => n += size,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                Err(e) => {
                    cancel_child(&self.child);
                    self.ended = true;
                    return Some(Err(MediaError::DecodeFailed {
                        status: None,
                        stderr: e.to_string(),
                    }));
                }
            }
        }
        if n == bytes.len() {
            let slot = self.slot;
            self.slot = self.slot.saturating_add(1);
            return Some(Ok(RgbaFrame {
                w: self.out.0,
                h: self.out.1,
                bytes,
                slot,
                pts_ms: ((u128::from(slot) * 1000 / u128::from(self.rate))
                    .min(u128::from(u64::MAX))) as u64,
            }));
        }
        self.ended = true;
        let status = loop {
            let result = match self.child.lock() {
                Ok(mut child) => match child.as_mut() {
                    Some(child) => child.try_wait(),
                    None => Err(std::io::Error::other("decoder cancelled")),
                },
                Err(_) => Err(std::io::Error::other("decoder lock poisoned")),
            };
            match result {
                Ok(None) => thread::sleep(Duration::from_millis(10)),
                Ok(Some(status)) => break Ok(status),
                Err(error) => break Err(error),
            }
        };
        let stderr = self
            .stderr
            .take()
            .and_then(|h| h.join().ok())
            .unwrap_or_default();
        if n != 0 {
            return Some(Err(MediaError::Truncated));
        }
        match status {
            Ok(s) if s.success() => None,
            Ok(s) => Some(Err(MediaError::DecodeFailed {
                status: s.code(),
                stderr,
            })),
            Err(e) => Some(Err(MediaError::DecodeFailed {
                status: None,
                stderr: e.to_string(),
            })),
        }
    }
}
impl Drop for FfmpegStream {
    fn drop(&mut self) {
        if !self.ended {
            cancel_child(&self.child);
        }
        if let Some(h) = self.stderr.take() {
            let _ = h.join();
        }
    }
}
pub fn recover_final_frame(
    src: &dyn VideoFrameSource,
    path: &str,
    rate: u32,
    out: (u32, u32),
) -> Result<Option<RgbaFrame>, MediaError> {
    let mut stream = src.open(path, 0, rate, out)?;
    let mut last = None;
    while let Some(frame) = stream.next_frame() {
        last = Some(frame?);
    }
    Ok(last)
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Present {
    Show,
    Wait,
    Drop,
}
pub fn present_decision(
    elapsed_ms: u64,
    frame_pts_ms: u64,
    origin_ms: u64,
    resolution_ms: u64,
    is_newest: bool,
) -> Present {
    let due = frame_pts_ms.saturating_sub(origin_ms);
    if elapsed_ms < due {
        Present::Wait
    } else if !is_newest && elapsed_ms.saturating_sub(due) > resolution_ms {
        Present::Drop
    } else {
        Present::Show
    }
}

use emaki_core::rich::{MediaPlayback, PlaybackState};
use gpui::{
    Context, ImageSource, InteractiveElement, IntoElement, ParentElement, Render, RenderImage,
    StatefulInteractiveElement, Styled, Window, div, img, px,
};

type CancelHandle = Arc<dyn Fn() + Send + Sync>;

/// A self-contained video entity; hosts own one entity per video block.
pub struct VideoBlockView {
    element_id: u64,
    src: String,
    poster: Option<String>,
    source: Arc<dyn VideoFrameSource>,
    info: Option<VideoInfo>,
    playback: MediaPlayback,
    image: Option<Arc<RenderImage>>,
    generation: Arc<AtomicU64>,
    cancel: Arc<Mutex<Option<CancelHandle>>>,
    playing: bool,
    shown_slot: Option<u64>,
}

impl VideoBlockView {
    pub fn new(
        element_id: u64,
        src: String,
        poster: Option<String>,
        source: Arc<dyn VideoFrameSource>,
        cx: &mut Context<Self>,
    ) -> Self {
        let probe_source = source.clone();
        let probe_path = src.clone();
        cx.spawn(async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { probe_source.probe(&probe_path) })
                .await;
            let _ = this.update(cx, |view, cx| {
                match result {
                    Ok(info) if info.rate > 0 && info.w > 0 && info.h > 0 => {
                        view.playback.loaded(info.duration_ms, info.rate);
                        view.info = Some(info);
                    }
                    Ok(_) => view.playback.failed("invalid video information".into()),
                    Err(error) => view.playback.failed(error.to_string()),
                }
                cx.notify();
            });
        })
        .detach();
        Self {
            element_id,
            src,
            poster,
            source,
            info: None,
            playback: MediaPlayback::default(),
            image: None,
            generation: Arc::new(AtomicU64::new(0)),
            cancel: Arc::new(Mutex::new(None)),
            playing: false,
            shown_slot: None,
        }
    }
    pub fn playback(&self) -> &MediaPlayback {
        &self.playback
    }
    fn stop(&mut self) {
        self.generation.fetch_add(1, Ordering::SeqCst);
        if let Ok(mut slot) = self.cancel.lock()
            && let Some(cancel) = slot.take()
        {
            cancel();
        }
    }
    pub fn play(&mut self, cx: &mut Context<Self>) {
        if self.info.is_none() || matches!(self.playback.state, PlaybackState::Unavailable(_)) {
            return;
        }
        self.stop();
        if matches!(self.playback.state, PlaybackState::Loading) {
            self.playback.presented(self.playback.position_slot);
        }
        self.playback.play();
        self.playing = true;
        self.start(self.playback.position_slot, true, cx);
    }
    pub fn pause(&mut self, cx: &mut Context<Self>) {
        self.stop();
        if matches!(self.playback.state, PlaybackState::Loading) {
            self.playback.presented(self.shown_slot.unwrap_or(0));
        }
        self.playback.pause();
        self.playing = false;
        cx.notify();
    }
    pub fn seek(&mut self, t_ms: u64, cx: &mut Context<Self>) {
        if self.info.is_none() || matches!(self.playback.state, PlaybackState::Unavailable(_)) {
            return;
        }
        self.stop();
        if matches!(self.playback.state, PlaybackState::Loading) {
            self.playback.presented(self.playback.position_slot);
        }
        let slot = self.playback.seek(t_ms);
        self.start(slot, self.playing, cx);
    }
    fn start(&mut self, slot: u64, playing: bool, cx: &mut Context<Self>) {
        let Some(info) = self.info.clone() else {
            return;
        };
        self.playback.begin_loading();
        let generation = self.generation.load(Ordering::SeqCst);
        let guard = self.generation.clone();
        let cancel = self.cancel.clone();
        let source = self.source.clone();
        let path = self.src.clone();
        let exact = self.playback.last_slot_exact;
        let estimated_end = self.playback.last_slot;
        let clock = Instant::now();
        cx.spawn(async move |this, cx| {
            let mut start = slot;
            let mut recovery = false;
            let mut last: Option<RgbaFrame> = None;
            loop {
                let src = source.clone();
                let path2 = path.clone();
                let opened = cx
                    .background_executor()
                    .spawn(async move { src.open(&path2, start, info.rate, (info.w, info.h)) })
                    .await;
                let mut stream = match opened {
                    Ok(stream) => stream,
                    Err(error) => {
                        if guard.load(Ordering::SeqCst) == generation {
                            let _ = this.update(cx, |v, cx| {
                                v.image = None;
                                v.playback.failed(error.to_string());
                                cx.notify();
                            });
                        }
                        return;
                    }
                };
                if let Ok(mut handle) = cancel.lock() {
                    if guard.load(Ordering::SeqCst) != generation {
                        if let Some(stop) = stream.cancel_handle() {
                            stop();
                        }
                        return;
                    }
                    *handle = stream.cancel_handle();
                }
                let origin = ((u128::from(slot) * 1000 / u128::from(info.rate))
                    .min(u128::from(u64::MAX))) as u64;
                loop {
                    let (next_stream, item) = cx
                        .background_executor()
                        .spawn(async move {
                            let item = stream.next_frame();
                            (stream, item)
                        })
                        .await;
                    stream = next_stream;
                    if guard.load(Ordering::SeqCst) != generation {
                        return;
                    }
                    match item {
                        Some(Ok(frame)) if recovery => {
                            last = Some(frame);
                        }
                        Some(Ok(frame)) => {
                            if !playing && last.is_some() {
                                return;
                            }
                            let due = frame.pts_ms.saturating_sub(origin);
                            let elapsed =
                                clock.elapsed().as_millis().min(u128::from(u64::MAX)) as u64;
                            if playing && due > elapsed {
                                cx.background_executor()
                                    .timer(Duration::from_millis(due - elapsed))
                                    .await;
                            }
                            if guard.load(Ordering::SeqCst) != generation {
                                return;
                            }
                            let shown = frame.clone();
                            let shown_ok = this.update(cx, |v, cx| {
                                let ok = v.show_frame(shown);
                                cx.notify();
                                ok
                            });
                            if !matches!(shown_ok, Ok(true)) {
                                return;
                            }
                            last = Some(frame);
                            if !playing && slot < estimated_end {
                                break;
                            }
                        }
                        Some(Err(error)) => {
                            let _ = this.update(cx, |v, cx| {
                                v.image = None;
                                v.playback.failed(error.to_string());
                                cx.notify();
                            });
                            return;
                        }
                        None => {
                            if !recovery && last.is_none() && start > 0 && !exact {
                                recovery = true;
                                start = 0;
                                break;
                            }
                            let _ = this.update(cx, |v, cx| {
                                if recovery
                                    && let Some(frame) = last.clone()
                                    && !v.show_frame(frame)
                                {
                                    cx.notify();
                                    return;
                                }
                                v.playback.stream_ended(last.as_ref().map(|f| f.slot));
                                v.playing = false;
                                cx.notify();
                            });
                            return;
                        }
                    }
                }
                if !recovery {
                    return;
                }
            }
        })
        .detach();
        cx.notify();
    }
    fn show_frame(&mut self, mut frame: RgbaFrame) -> bool {
        for pixel in frame.bytes.as_chunks_mut::<4>().0 {
            pixel.swap(0, 2);
        }
        if let Some(buffer) = image::RgbaImage::from_raw(frame.w, frame.h, frame.bytes) {
            self.image = Some(Arc::new(RenderImage::new(vec![image::Frame::new(buffer)])));
            self.playback.presented(frame.slot);
            self.shown_slot = Some(frame.slot);
            true
        } else {
            self.image = None;
            self.playback.failed("invalid frame size".into());
            false
        }
    }
}
impl Drop for VideoBlockView {
    fn drop(&mut self) {
        self.stop();
    }
}
impl Render for VideoBlockView {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let mut content = div()
            .id(("video", self.element_id))
            .flex()
            .flex_col()
            .gap(px(4.0));
        if let Some(image) = &self.image {
            content = content.child(img(ImageSource::Render(image.clone())));
        } else if let Some(poster) = &self.poster {
            content = content.child(img(std::path::Path::new(poster).to_path_buf()));
        } else {
            content = content.child(div().child("Video"));
        }
        if let PlaybackState::Unavailable(reason) = &self.playback.state {
            content = content.child(div().child(reason.clone()));
        }
        if self.playback.controls_enabled()
            || (self.playing && self.playback.state == PlaybackState::Loading)
        {
            let label = if self.playing { "Pause" } else { "Play" };
            content = content.child(crate::kit::widgets::button("video-play", label).on_click(
                cx.listener(|v, _, _, cx| {
                    if v.playing {
                        v.pause(cx);
                    } else {
                        v.play(cx);
                    }
                }),
            ));
        }
        content
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn cancellation_interrupts_blocked_read_and_reaps_child() {
        let mut child = Command::new("sleep")
            .arg("30")
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let stdout = child.stdout.take().unwrap();
        let shared = Arc::new(Mutex::new(Some(child)));
        let mut stream = FfmpegStream {
            child: shared.clone(),
            stdout,
            stderr: None,
            frame_len: 4,
            out: (1, 1),
            rate: 1,
            slot: 0,
            ended: false,
        };
        let cancel = stream.cancel_handle().unwrap();
        let worker = thread::spawn(move || stream.next_frame());
        cancel();
        assert!(worker.join().unwrap().unwrap().is_err());
        assert!(shared.lock().unwrap().is_none());
    }
    #[test]
    fn argv_and_rate() {
        assert!(
            args("x", 5, 10, (2, 2))
                .join(" ")
                .contains("fps=10:round=up,trim=start_frame=5")
        );
        assert_eq!(rate(Some("25/1")), 25);
        assert_eq!(rate(Some("60000/1001")), 30);
        assert_eq!(rate(None), 30);
    }
    #[test]
    fn probe_duration() {
        let s = r#"{"streams":[{"width":2,"height":3,"avg_frame_rate":"25/1","duration":"1.000"}],"format":{"duration":"2.200"}}"#;
        assert_eq!(parse_probe(s, None).unwrap().duration_ms, 1000);
        assert_eq!(
            parse_probe(&s.replace(",\"duration\":\"1.000\"", ""), None)
                .unwrap()
                .duration_ms,
            2200
        );
    }
    #[test]
    fn clock() {
        assert_eq!(present_decision(99, 100, 0, 100, false), Present::Wait);
        assert_eq!(present_decision(201, 100, 0, 100, false), Present::Drop);
        assert_eq!(present_decision(201, 100, 0, 100, true), Present::Show);
    }
    #[test]
    fn recovery_stream_results() {
        use std::sync::Mutex;
        struct Fake {
            results: Mutex<Vec<Result<RgbaFrame, MediaError>>>,
            starts: Mutex<Vec<u64>>,
        }
        struct Frames(std::vec::IntoIter<Result<RgbaFrame, MediaError>>);
        impl FrameStream for Frames {
            fn next_frame(&mut self) -> Option<Result<RgbaFrame, MediaError>> {
                self.0.next()
            }
        }
        impl VideoFrameSource for Fake {
            fn probe(&self, _: &str) -> Result<VideoInfo, MediaError> {
                unreachable!()
            }
            fn open(
                &self,
                _: &str,
                start: u64,
                _: u32,
                _: (u32, u32),
            ) -> Result<Box<dyn FrameStream>, MediaError> {
                self.starts.lock().unwrap().push(start);
                Ok(Box::new(Frames(
                    self.results.lock().unwrap().clone().into_iter(),
                )))
            }
        }
        let frame = RgbaFrame {
            w: 1,
            h: 1,
            bytes: vec![1, 2, 3, 4],
            slot: 1,
            pts_ms: 333,
        };
        let source = Fake {
            results: Mutex::new(vec![Ok(frame.clone())]),
            starts: Mutex::new(vec![]),
        };
        assert_eq!(
            recover_final_frame(&source, "x", 3, (1, 1)),
            Ok(Some(frame))
        );
        assert_eq!(*source.starts.lock().unwrap(), vec![0]);
        *source.results.lock().unwrap() = vec![];
        assert_eq!(recover_final_frame(&source, "x", 3, (1, 1)), Ok(None));
        for error in [
            MediaError::Truncated,
            MediaError::DecodeFailed {
                status: Some(1),
                stderr: "error".into(),
            },
        ] {
            *source.results.lock().unwrap() = vec![Err(error.clone())];
            assert_eq!(recover_final_frame(&source, "x", 3, (1, 1)), Err(error));
        }
    }
    #[test]
    fn ffmpeg_cfr_seek_and_recovery() {
        if std::env::var_os("EMAKI_FFMPEG_TESTS").as_deref() != Some(std::ffi::OsStr::new("1")) {
            eprintln!("gated ffmpeg test not requested");
            return;
        }
        let dir = std::env::temp_dir().join(format!("emaki-media-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("cfr.mkv");
        let status = Command::new("ffmpeg")
            .args([
                "-nostdin",
                "-v",
                "error",
                "-y",
                "-f",
                "lavfi",
                "-i",
                "testsrc=size=16x16:rate=10:duration=1",
                "-c:v",
                "ffv1",
            ])
            .arg(&path)
            .status()
            .unwrap();
        assert!(status.success());
        let source = FfmpegFrameSource {
            output_rate: Some(10),
            ..Default::default()
        };
        let path_str = path.to_str().unwrap();
        let info = source.probe(path_str).unwrap();
        assert_eq!((info.w, info.h, info.rate), (16, 16, 10));
        let mut stream = source.open(path_str, 0, 10, (16, 16)).unwrap();
        let mut frames = Vec::new();
        while let Some(frame) = stream.next_frame() {
            frames.push(frame.unwrap());
        }
        assert_eq!(frames.len(), 10);
        for (slot, frame) in frames.iter().enumerate() {
            assert_eq!((frame.slot, frame.pts_ms), (slot as u64, slot as u64 * 100));
        }
        let mut seek = source.open(path_str, 5, 10, (16, 16)).unwrap();
        assert_eq!(seek.next_frame().unwrap().unwrap(), frames[5]);
        assert_eq!(seek.next_frame().unwrap().unwrap(), frames[6]);
        drop(seek);
        let mut playback = emaki_core::rich::MediaPlayback::default();
        playback.loaded(1000, 10);
        assert_eq!(playback.seek(550), 5);
        let end = playback.seek(1000);
        assert_eq!(end, 9);
        let mut end_stream = source.open(path_str, end, 10, (16, 16)).unwrap();
        let end_frame = end_stream.next_frame().unwrap().unwrap();
        assert_eq!(end_frame, frames[9]);
        assert_eq!(end_stream.next_frame(), None);
        playback.presented(end_frame.slot);
        playback.stream_ended(Some(end_frame.slot));
        assert_eq!(playback.position_slot, 9);
        assert_eq!(playback.state, emaki_core::rich::PlaybackState::Ended);
        assert_eq!(
            recover_final_frame(&source, path_str, 10, (16, 16)).unwrap(),
            frames.last().cloned()
        );
        std::fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn ffmpeg_off_grid_vfr() {
        if std::env::var_os("EMAKI_FFMPEG_TESTS").as_deref() != Some(std::ffi::OsStr::new("1")) {
            eprintln!("gated ffmpeg test not requested");
            return;
        }
        let dir = std::env::temp_dir().join(format!("emaki-media-vfr-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("vfr.mkv");
        let status = Command::new("ffmpeg")
            .args([
                "-nostdin",
                "-v",
                "error",
                "-y",
                "-f",
                "lavfi",
                "-i",
                "testsrc=size=16x16:rate=100:duration=1",
                "-vf",
                r"select=eq(n\,0)+eq(n\,14)+eq(n\,90)",
                "-fps_mode",
                "passthrough",
                "-c:v",
                "ffv1",
            ])
            .arg(&path)
            .status()
            .unwrap();
        assert!(status.success());
        let reference = |n: u32| {
            let result = Command::new("ffmpeg")
                .args([
                    "-nostdin",
                    "-v",
                    "error",
                    "-f",
                    "lavfi",
                    "-i",
                    "testsrc=size=16x16:rate=100:duration=1",
                    "-vf",
                    &format!(r"select=eq(n\,{n})"),
                    "-frames:v",
                    "1",
                    "-f",
                    "rawvideo",
                    "-pix_fmt",
                    "rgba",
                    "pipe:1",
                ])
                .output()
                .unwrap();
            assert!(result.status.success());
            result.stdout
        };
        let source = FfmpegFrameSource::default();
        let path_str = path.to_str().unwrap();
        let mut stream = source.open(path_str, 0, 10, (16, 16)).unwrap();
        let first = stream.next_frame().unwrap().unwrap();
        let second = stream.next_frame().unwrap().unwrap();
        let third = stream.next_frame().unwrap().unwrap();
        assert_eq!(first.slot, 0);
        assert_eq!((second.slot, second.pts_ms), (1, 100));
        assert_eq!(second.bytes, reference(0));
        assert_eq!((third.slot, third.pts_ms), (2, 200));
        assert_eq!(third.bytes, reference(14));
        drop(stream);
        let mut seek = source.open(path_str, 1, 10, (16, 16)).unwrap();
        assert_eq!(seek.next_frame().unwrap().unwrap(), second);
        assert_eq!(seek.next_frame().unwrap().unwrap(), third);
        drop(seek);
        std::fs::remove_dir_all(dir).unwrap();
    }
    #[test]
    fn ffmpeg_vfr_gap_seek() {
        if std::env::var_os("EMAKI_FFMPEG_TESTS").as_deref() != Some(std::ffi::OsStr::new("1")) {
            eprintln!("gated ffmpeg test not requested");
            return;
        }
        let dir = std::env::temp_dir().join(format!("emaki-media-gap-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("gap.mkv");
        let status = Command::new("ffmpeg")
            .args([
                "-nostdin",
                "-v",
                "error",
                "-y",
                "-f",
                "lavfi",
                "-i",
                "testsrc=size=16x16:rate=10:duration=1",
                "-vf",
                r"select=eq(n\,0)+eq(n\,1)+eq(n\,9)",
                "-fps_mode",
                "passthrough",
                "-c:v",
                "ffv1",
            ])
            .arg(&path)
            .status()
            .unwrap();
        assert!(status.success());
        let source = FfmpegFrameSource::default();
        let path = path.to_str().unwrap();
        let mut stream = source.open(path, 0, 10, (16, 16)).unwrap();
        let mut frames = Vec::new();
        while let Some(frame) = stream.next_frame() {
            frames.push(frame.unwrap());
        }
        assert_eq!(frames.len(), 10);
        for (slot, frame) in frames.iter().enumerate() {
            assert_eq!((frame.slot, frame.pts_ms), (slot as u64, slot as u64 * 100));
        }
        for frame in &frames[2..9] {
            assert_eq!(frame.bytes, frames[1].bytes);
        }
        assert_ne!(frames[9].bytes, frames[1].bytes);
        let mut seek = source.open(path, 5, 10, (16, 16)).unwrap();
        for expected in &frames[5..] {
            assert_eq!(seek.next_frame().unwrap().unwrap(), *expected);
        }
        assert_eq!(seek.next_frame(), None);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
