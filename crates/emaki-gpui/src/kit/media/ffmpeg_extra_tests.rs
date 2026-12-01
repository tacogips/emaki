use super::driver::{CancelHandle, DriveEnv, DriveOutcome, DriveRequest, drive};
use super::view::apply_outcome;
use super::*;
use emaki_core::rich::{MediaPlayback, PlaybackState};

struct PlaybackEnv {
    playback: MediaPlayback,
    playing: bool,
    now: u64,
    shown: Vec<RgbaFrame>,
    stop_after: Option<usize>,
}
impl DriveEnv for PlaybackEnv {
    fn now_ms(&self) -> u64 {
        self.now
    }
    fn wait_ms(&mut self, ms: u64) {
        self.now += ms;
    }
    fn cancelled(&self) -> bool {
        self.stop_after.is_some_and(|n| self.shown.len() >= n)
    }
    fn set_cancel(&mut self, _: Option<CancelHandle>) {}
    fn present(&mut self, frame: RgbaFrame) -> bool {
        self.playback.presented(frame.slot);
        self.shown.push(frame);
        true
    }
}
impl PlaybackEnv {
    fn run(
        &mut self,
        source: &dyn VideoFrameSource,
        path: &str,
        info: &VideoInfo,
        slot: u64,
    ) -> bool {
        let req = DriveRequest {
            slot,
            playing: self.playing,
            exact: self.playback.last_slot_exact,
            estimated_end: self.playback.last_slot,
        };
        self.playback.begin_loading();
        let outcome = drive(source, path, info, req, self);
        let ended = matches!(outcome, DriveOutcome::Ended { .. });
        assert!(!apply_outcome(
            &mut self.playback,
            &mut self.playing,
            outcome
        ));
        ended
    }
}

fn enabled() -> bool {
    if std::env::var_os("EMAKI_FFMPEG_TESTS").as_deref() == Some(std::ffi::OsStr::new("1")) {
        true
    } else {
        eprintln!("gated ffmpeg test not requested");
        false
    }
}

struct FixtureDir(std::path::PathBuf);
impl FixtureDir {
    fn new(name: &str) -> Self {
        let path = std::env::temp_dir().join(format!("emaki-media-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&path).unwrap();
        Self(path)
    }
}
impl Drop for FixtureDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[test]
fn ffmpeg_rate_three_resume_from_presented_slot() {
    if !enabled() {
        return;
    }
    let dir = FixtureDir::new("rate-three");
    let path = dir.0.join("video.mkv");
    let status = Command::new("ffmpeg")
        .args([
            "-nostdin",
            "-v",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "testsrc=size=16x16:rate=3:duration=2",
            "-c:v",
            "ffv1",
        ])
        .arg(&path)
        .status()
        .unwrap();
    assert!(status.success());
    let path = path.to_str().unwrap();
    let source = FfmpegFrameSource {
        output_rate: Some(3),
        ..Default::default()
    };
    let mut original = source.open(path, 0, 3, (16, 16)).unwrap();
    let _first = original.next_frame().unwrap().unwrap();
    let slot_one = original.next_frame().unwrap().unwrap();
    let slot_two = original.next_frame().unwrap().unwrap();
    drop(original);
    let mut playback = MediaPlayback::default();
    playback.loaded(2000, 3);
    playback.play();
    playback.presented(slot_one.slot);
    playback.pause();
    playback.play();
    assert_eq!(playback.position_slot, 1);
    let mut resumed = source
        .open(path, playback.position_slot, 3, (16, 16))
        .unwrap();
    let first = resumed.next_frame().unwrap().unwrap();
    assert_eq!((first.slot, first.pts_ms), (1, 333));
    assert_eq!(first, slot_one);
    assert_eq!(resumed.next_frame().unwrap().unwrap(), slot_two);

    let info = VideoInfo {
        w: 16,
        h: 16,
        rate: 3,
        duration_ms: 2000,
    };
    let mut playback = MediaPlayback::default();
    playback.loaded(2000, 3);
    playback.play();
    let mut env = PlaybackEnv {
        playback,
        playing: true,
        now: 0,
        shown: Vec::new(),
        stop_after: Some(2),
    };
    assert!(!env.run(&source, path, &info, 0));
    assert_eq!(
        env.shown.iter().map(|f| f.slot).collect::<Vec<_>>(),
        vec![0, 1]
    );
    env.playback.pause();
    env.playback.play();
    env.stop_after = None;
    env.shown.clear();
    env.now = 0;
    let slot = env.playback.position_slot;
    assert!(env.run(&source, path, &info, slot));
    assert_eq!(env.shown[0], slot_one);
    assert_eq!(env.shown[1], slot_two);
    assert_eq!(env.playback.state, PlaybackState::Ended);
    assert_eq!(env.playback.position_slot, 5);
    assert!(!env.playing);
}

struct CountedSource {
    inner: FfmpegFrameSource,
    starts: Mutex<Vec<u64>>,
}
impl VideoFrameSource for CountedSource {
    fn probe(&self, src: &str) -> Result<VideoInfo, MediaError> {
        self.inner.probe(src)
    }
    fn open(
        &self,
        src: &str,
        start: u64,
        rate: u32,
        out: (u32, u32),
    ) -> Result<Box<dyn FrameStream>, MediaError> {
        self.starts.lock().unwrap().push(start);
        self.inner.open(src, start, rate, out)
    }
}

#[test]
fn ffmpeg_audio_tail_exact_final_slot_and_cached_seek() {
    if !enabled() {
        return;
    }
    let dir = FixtureDir::new("audio-tail");
    let path = dir.0.join("video.mkv");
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
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:duration=2.2",
            "-map",
            "0:v:0",
            "-map",
            "1:a:0",
            "-c:v",
            "ffv1",
            "-c:a",
            "pcm_s16le",
        ])
        .arg(&path)
        .status()
        .unwrap();
    assert!(status.success());
    let path = path.to_str().unwrap();
    let source = CountedSource {
        inner: FfmpegFrameSource {
            output_rate: Some(10),
            ..Default::default()
        },
        starts: Mutex::new(Vec::new()),
    };
    let mut playback = MediaPlayback::default();
    // Simulate a probe with only the longer container duration available.
    playback.loaded(2200, 10);
    let estimate = playback.seek(2200);
    assert_eq!(estimate, 21);
    let mut seek = source.open(path, estimate, 10, (16, 16)).unwrap();
    assert_eq!(seek.next_frame(), None);
    drop(seek);
    let final_frame = recover_final_frame(&source, path, 10, (16, 16))
        .unwrap()
        .unwrap();
    assert_eq!((final_frame.slot, final_frame.pts_ms), (9, 900));
    playback.presented(final_frame.slot);
    playback.stream_ended(Some(final_frame.slot));
    assert_eq!(playback.state, PlaybackState::Ended);
    assert!(playback.last_slot_exact);
    assert_eq!(playback.last_slot, 9);
    let cached = playback.seek(2200);
    assert_eq!(cached, 9);
    let mut seek_again = source.open(path, cached, 10, (16, 16)).unwrap();
    assert_eq!(seek_again.next_frame().unwrap().unwrap(), final_frame);
    assert_eq!(seek_again.next_frame(), None);
    assert_eq!(*source.starts.lock().unwrap(), vec![21, 0, 9]);

    source.starts.lock().unwrap().clear();
    let mut playback = MediaPlayback::default();
    playback.loaded(2200, 10);
    let estimate = playback.seek(2200);
    let info = VideoInfo {
        w: 16,
        h: 16,
        rate: 10,
        duration_ms: 2200,
    };
    let mut env = PlaybackEnv {
        playback,
        playing: false,
        now: 0,
        shown: Vec::new(),
        stop_after: None,
    };
    assert!(env.run(&source, path, &info, estimate));
    assert_eq!(env.shown, vec![final_frame.clone()]);
    assert_eq!(env.playback.state, PlaybackState::Ended);
    assert_eq!(env.playback.position_slot, 9);
    assert_eq!(env.playback.last_slot, 9);
    assert!(env.playback.last_slot_exact);
    let cached = env.playback.seek(2200);
    assert_eq!(cached, 9);
    env.shown.clear();
    assert!(env.run(&source, path, &info, cached));
    assert_eq!(env.shown, vec![final_frame]);
    assert_eq!(env.playback.state, PlaybackState::Ended);
    assert_eq!(*source.starts.lock().unwrap(), vec![21, 0, 9]);
}
