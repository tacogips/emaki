//! Synchronous playback decisions, independent of the UI executor.
use super::{MediaError, Present, RgbaFrame, VideoFrameSource, VideoInfo, present_decision};
use std::sync::Arc;

pub(crate) type CancelHandle = Arc<dyn Fn() + Send + Sync>;

pub(crate) struct DriveRequest {
    pub slot: u64,
    pub playing: bool,
    pub exact: bool,
    pub estimated_end: u64,
}
pub(crate) enum DriveOutcome {
    Failed(String),
    Ended { last_slot: Option<u64> },
    Stopped,
}
pub(crate) trait DriveEnv {
    fn now_ms(&self) -> u64;
    fn wait_ms(&mut self, ms: u64);
    fn cancelled(&self) -> bool;
    fn set_cancel(&mut self, handle: Option<CancelHandle>);
    fn present(&mut self, frame: RgbaFrame) -> bool;
}
fn recover_on_eof(recovery: bool, last: Option<u64>, start: u64, exact: bool) -> bool {
    !recovery && last.is_none() && start > 0 && !exact
}
fn drop_if_newer(next: &Option<Result<RgbaFrame, MediaError>>) -> bool {
    matches!(next, Some(Ok(_)))
}
pub(crate) fn drive(
    source: &dyn VideoFrameSource,
    path: &str,
    info: &VideoInfo,
    req: DriveRequest,
    env: &mut dyn DriveEnv,
) -> DriveOutcome {
    let mut start = req.slot;
    let mut recovery = false;
    let mut last: Option<RgbaFrame> = None;
    let origin =
        ((u128::from(req.slot) * 1000 / u128::from(info.rate)).min(u128::from(u64::MAX))) as u64;
    loop {
        let mut stream = match source.open(path, start, info.rate, (info.w, info.h)) {
            Ok(stream) => stream,
            Err(error) => return DriveOutcome::Failed(error.to_string()),
        };
        let handle = stream.cancel_handle();
        if env.cancelled() {
            if let Some(stop) = handle {
                stop();
            }
            return DriveOutcome::Stopped;
        }
        env.set_cancel(handle);
        let mut pending = None;
        loop {
            let item = pending.take().unwrap_or_else(|| stream.next_frame());
            if env.cancelled() {
                return DriveOutcome::Stopped;
            }
            match item {
                Some(Ok(frame)) if recovery => last = Some(frame),
                Some(Ok(frame)) => {
                    if !req.playing && last.is_some() {
                        return DriveOutcome::Stopped;
                    }
                    let due = frame.pts_ms.saturating_sub(origin);
                    let elapsed = env.now_ms();
                    if req.playing
                        && present_decision(
                            elapsed,
                            frame.pts_ms,
                            origin,
                            1000_u64.div_ceil(u64::from(info.rate)),
                            false,
                        ) == Present::Drop
                    {
                        let next = stream.next_frame();
                        if env.cancelled() {
                            return DriveOutcome::Stopped;
                        }
                        let newer = drop_if_newer(&next);
                        pending = Some(next);
                        if newer {
                            continue;
                        }
                    }
                    if req.playing && due > elapsed {
                        env.wait_ms(due - elapsed);
                    }
                    if env.cancelled() || !env.present(frame.clone()) {
                        return DriveOutcome::Stopped;
                    }
                    last = Some(frame);
                    if !req.playing && req.slot < req.estimated_end {
                        return DriveOutcome::Stopped;
                    }
                }
                Some(Err(error)) => return DriveOutcome::Failed(error.to_string()),
                None => {
                    if recover_on_eof(recovery, last.as_ref().map(|f| f.slot), start, req.exact) {
                        recovery = true;
                        start = 0;
                        break;
                    }
                    if recovery
                        && let Some(frame) = last.clone()
                        && !env.present(frame)
                    {
                        return DriveOutcome::Stopped;
                    }
                    return DriveOutcome::Ended {
                        last_slot: last.as_ref().map(|f| f.slot),
                    };
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn eof_recovery_is_limited_to_uncertain_immediate_eof() {
        assert!(recover_on_eof(false, None, 21, false));
        assert!(!recover_on_eof(false, Some(9), 9, false));
        assert!(!recover_on_eof(false, None, 0, false));
        assert!(!recover_on_eof(false, None, 9, true));
        assert!(!recover_on_eof(true, None, 0, false));
    }

    #[test]
    fn late_frame_is_kept_if_lookahead_ends_or_fails() {
        let frame = RgbaFrame {
            w: 1,
            h: 1,
            bytes: vec![0; 4],
            slot: 1,
            pts_ms: 333,
        };
        assert!(drop_if_newer(&Some(Ok(frame))));
        assert!(!drop_if_newer(&None));
        assert!(!drop_if_newer(&Some(Err(MediaError::Truncated))));
        assert!(!drop_if_newer(&Some(Err(MediaError::DecodeFailed {
            status: Some(1),
            stderr: String::new()
        }))));
        assert_eq!(present_decision(667, 333, 0, 334, false), Present::Show);
        assert_eq!(present_decision(668, 333, 0, 334, false), Present::Drop);
    }
}

#[cfg(test)]
mod driver_tests {
    use super::*;
    use crate::kit::media::FrameStream;
    use emaki_core::rich::MediaPlayback;
    use std::collections::VecDeque;
    use std::sync::{
        Mutex,
        atomic::{AtomicBool, Ordering},
    };

    fn frame(slot: u64) -> RgbaFrame {
        RgbaFrame {
            w: 1,
            h: 1,
            bytes: vec![0; 4],
            slot,
            pts_ms: slot * 100,
        }
    }
    struct Stream {
        items: VecDeque<Result<RgbaFrame, MediaError>>,
        cancelled: Arc<AtomicBool>,
    }
    impl FrameStream for Stream {
        fn next_frame(&mut self) -> Option<Result<RgbaFrame, MediaError>> {
            self.items.pop_front()
        }
        fn cancel_handle(&self) -> Option<CancelHandle> {
            let cancelled = self.cancelled.clone();
            Some(Arc::new(move || {
                cancelled.store(true, Ordering::SeqCst);
            }))
        }
    }
    type StreamItems = Option<Vec<Result<RgbaFrame, MediaError>>>;
    struct Source {
        streams: Mutex<VecDeque<StreamItems>>,
        opens: Mutex<Vec<u64>>,
        cancelled: Arc<AtomicBool>,
    }
    impl Source {
        fn new(streams: Vec<Option<Vec<Result<RgbaFrame, MediaError>>>>) -> Self {
            Self {
                streams: Mutex::new(streams.into()),
                opens: Mutex::new(Vec::new()),
                cancelled: Arc::new(AtomicBool::new(false)),
            }
        }
    }
    impl VideoFrameSource for Source {
        fn probe(&self, _: &str) -> Result<VideoInfo, MediaError> {
            Ok(info())
        }
        fn open(
            &self,
            _: &str,
            slot: u64,
            _: u32,
            _: (u32, u32),
        ) -> Result<Box<dyn FrameStream>, MediaError> {
            self.opens.lock().unwrap().push(slot);
            match self.streams.lock().unwrap().pop_front().unwrap() {
                Some(items) => Ok(Box::new(Stream {
                    items: items.into(),
                    cancelled: self.cancelled.clone(),
                })),
                None => Err(MediaError::Truncated),
            }
        }
    }
    fn info() -> VideoInfo {
        VideoInfo {
            w: 1,
            h: 1,
            rate: 10,
            duration_ms: 1000,
        }
    }
    #[derive(Default)]
    struct Env {
        now: u64,
        shown: Vec<u64>,
        waits: Vec<u64>,
        cancel_after: Option<usize>,
        cancelled: bool,
        reject: bool,
    }
    impl DriveEnv for Env {
        fn now_ms(&self) -> u64 {
            self.now
        }
        fn wait_ms(&mut self, ms: u64) {
            self.waits.push(ms);
            self.now += ms;
        }
        fn cancelled(&self) -> bool {
            self.cancelled || self.cancel_after.is_some_and(|n| self.shown.len() >= n)
        }
        fn set_cancel(&mut self, _: Option<CancelHandle>) {}
        fn present(&mut self, f: RgbaFrame) -> bool {
            if self.reject {
                false
            } else {
                self.shown.push(f.slot);
                true
            }
        }
    }
    fn run(source: &Source, slot: u64, playing: bool, exact: bool, env: &mut Env) -> DriveOutcome {
        drive(
            source,
            "fake",
            &info(),
            DriveRequest {
                slot,
                playing,
                exact,
                estimated_end: 9,
            },
            env,
        )
    }
    fn frames(a: u64, b: u64) -> Option<Vec<Result<RgbaFrame, MediaError>>> {
        Some((a..=b).map(|n| Ok(frame(n))).collect())
    }
    #[test]
    fn paused_seek_and_clamp_present_one_slot() {
        let mut playback = MediaPlayback::default();
        playback.loaded(1000, 10);
        for (time, expected) in [(500, 5), (5000, 9)] {
            let slot = playback.seek(time);
            assert_eq!(slot, expected);
            let source = Source::new(vec![frames(slot, slot)]);
            let mut env = Env::default();
            let out = run(&source, slot, false, false, &mut env);
            assert_eq!(env.shown, vec![slot]);
            if slot < 9 {
                assert!(matches!(out, DriveOutcome::Stopped));
            } else {
                assert!(matches!(out, DriveOutcome::Ended { last_slot: Some(9) }));
            }
        }
    }
    #[test]
    fn pause_then_resume_from_presented_slot() {
        let source = Source::new(vec![frames(0, 5), frames(2, 5)]);
        let mut first = Env {
            cancel_after: Some(3),
            ..Env::default()
        };
        assert!(matches!(
            run(&source, 0, true, false, &mut first),
            DriveOutcome::Stopped
        ));
        assert_eq!(first.shown, vec![0, 1, 2]);
        let mut resumed = Env::default();
        assert!(matches!(
            run(&source, 2, true, false, &mut resumed),
            DriveOutcome::Ended { last_slot: Some(5) }
        ));
        assert_eq!(resumed.shown, vec![2, 3, 4, 5]);
    }
    #[test]
    fn late_frame_drops_only_with_newer_frame() {
        let source = Source::new(vec![frames(0, 1)]);
        let mut env = Env {
            now: 201,
            ..Env::default()
        };
        assert!(matches!(
            run(&source, 0, true, true, &mut env),
            DriveOutcome::Ended { .. }
        ));
        assert_eq!(env.shown, vec![1]);
        for tail in [None, Some(Err(MediaError::Truncated))] {
            let mut items = vec![Ok(frame(0))];
            if let Some(item) = tail {
                items.push(item);
            }
            let source = Source::new(vec![Some(items)]);
            let mut env = Env {
                now: 201,
                ..Env::default()
            };
            let _ = run(&source, 0, true, true, &mut env);
            assert_eq!(env.shown, vec![0]);
        }
    }
    #[test]
    fn immediate_eof_recovers_once_and_presents_last() {
        let source = Source::new(vec![Some(vec![]), frames(0, 3)]);
        let mut env = Env::default();
        assert!(matches!(
            run(&source, 8, false, false, &mut env),
            DriveOutcome::Ended { last_slot: Some(3) }
        ));
        assert_eq!(env.shown, vec![3]);
        assert_eq!(*source.opens.lock().unwrap(), vec![8, 0]);
        let source = Source::new(vec![Some(vec![]), Some(vec![])]);
        let mut env = Env::default();
        assert!(matches!(
            run(&source, 8, false, false, &mut env),
            DriveOutcome::Ended { last_slot: None }
        ));
        assert_eq!(*source.opens.lock().unwrap(), vec![8, 0]);
    }
    #[test]
    fn failures_and_rejected_presentation_stop() {
        let source = Source::new(vec![None]);
        let mut env = Env::default();
        assert!(matches!(
            run(&source, 0, true, true, &mut env),
            DriveOutcome::Failed(_)
        ));
        assert!(env.shown.is_empty());
        let source = Source::new(vec![Some(vec![Ok(frame(0)), Err(MediaError::Truncated)])]);
        let mut env = Env::default();
        assert!(matches!(
            run(&source, 0, true, true, &mut env),
            DriveOutcome::Failed(_)
        ));
        assert_eq!(env.shown, vec![0]);
        let source = Source::new(vec![frames(0, 1)]);
        let mut env = Env {
            reject: true,
            ..Env::default()
        };
        assert!(matches!(
            run(&source, 0, true, true, &mut env),
            DriveOutcome::Stopped
        ));
    }
    #[test]
    fn cancellation_after_open_calls_handle() {
        let source = Source::new(vec![frames(0, 1)]);
        let mut env = Env {
            cancelled: true,
            ..Env::default()
        };
        assert!(matches!(
            run(&source, 0, true, true, &mut env),
            DriveOutcome::Stopped
        ));
        assert!(source.cancelled.load(Ordering::SeqCst));
        assert!(env.shown.is_empty());
    }
}
