//! Video frame provider. Command construction follows the ffmpeg CLI and GPUI's
//! `gpui-pre/examples/image.rs` image presentation approach.
use std::{
    fmt,
    io::{Read, Write},
    path::PathBuf,
    process::{Child, ChildStdout, Command, Stdio},
    sync::{Arc, Mutex},
    thread,
    time::Duration,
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

mod driver;
mod view;
pub use view::VideoBlockView;
#[cfg(test)]
mod tests;

#[cfg(test)]
mod ffmpeg_extra_tests;
