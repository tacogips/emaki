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
