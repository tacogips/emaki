use super::driver::{CancelHandle, DriveEnv, DriveOutcome, DriveRequest, drive};
use super::*;
use emaki_core::rich::{MediaPlayback, PlaybackState};
use gpui::{
    Context, ImageSource, InteractiveElement, IntoElement, ParentElement, Render, RenderImage,
    StatefulInteractiveElement, Styled, Window, div, img, px,
};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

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
        // Decode and waits run on the background executor; the channel bridges
        // presentation to the foreground and acknowledges each update in order.
        cx.spawn(async move |this, cx| {
            let (tx, rx) = std::sync::mpsc::channel();
            let worker_guard = guard.clone();
            cx.background_executor()
                .spawn(async move {
                    let mut env = ViewEnv {
                        guard: worker_guard,
                        generation,
                        cancel,
                        clock,
                        tx: tx.clone(),
                    };
                    let outcome = drive(
                        source.as_ref(),
                        &path,
                        &info,
                        DriveRequest {
                            slot,
                            playing,
                            exact,
                            estimated_end,
                        },
                        &mut env,
                    );
                    let _ = tx.send(ViewEvent::Finished(outcome));
                })
                .detach();
            loop {
                if guard.load(Ordering::SeqCst) != generation {
                    return;
                }
                match rx.try_recv() {
                    Ok(ViewEvent::Frame(frame, reply)) => {
                        let result = this.update(cx, |v, cx| {
                            let ok = v.show_frame(frame);
                            cx.notify();
                            ok
                        });
                        let _ = reply.send(matches!(result, Ok(true)));
                    }
                    Ok(ViewEvent::Finished(outcome)) => {
                        let _ = this.update(cx, |v, cx| {
                            if apply_outcome(&mut v.playback, &mut v.playing, outcome) {
                                v.image = None;
                            }
                            cx.notify();
                        });
                        return;
                    }
                    Err(std::sync::mpsc::TryRecvError::Disconnected) => return,
                    Err(std::sync::mpsc::TryRecvError::Empty) => {
                        cx.background_executor()
                            .timer(Duration::from_millis(1))
                            .await;
                    }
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

enum ViewEvent {
    Frame(RgbaFrame, std::sync::mpsc::SyncSender<bool>),
    Finished(DriveOutcome),
}
struct ViewEnv {
    guard: Arc<AtomicU64>,
    generation: u64,
    cancel: Arc<Mutex<Option<CancelHandle>>>,
    clock: Instant,
    tx: std::sync::mpsc::Sender<ViewEvent>,
}
impl DriveEnv for ViewEnv {
    fn now_ms(&self) -> u64 {
        self.clock.elapsed().as_millis().min(u128::from(u64::MAX)) as u64
    }
    fn wait_ms(&mut self, ms: u64) {
        let end = Instant::now() + Duration::from_millis(ms);
        while !self.cancelled() && Instant::now() < end {
            std::thread::sleep(
                end.saturating_duration_since(Instant::now())
                    .min(Duration::from_millis(10)),
            );
        }
    }
    fn cancelled(&self) -> bool {
        self.guard.load(Ordering::SeqCst) != self.generation
    }
    fn set_cancel(&mut self, handle: Option<CancelHandle>) {
        if let Ok(mut slot) = self.cancel.lock() {
            if self.cancelled() {
                if let Some(stop) = handle {
                    stop();
                }
            } else {
                *slot = handle;
            }
        }
    }
    fn present(&mut self, frame: RgbaFrame) -> bool {
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        if self.tx.send(ViewEvent::Frame(frame, tx)).is_err() {
            return false;
        }
        loop {
            if self.cancelled() {
                return false;
            }
            match rx.recv_timeout(Duration::from_millis(10)) {
                Ok(ok) => return ok,
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => return false,
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
            }
        }
    }
}

// Returns whether the poster should replace a failed frame.
pub(super) fn apply_outcome(
    playback: &mut MediaPlayback,
    playing: &mut bool,
    outcome: DriveOutcome,
) -> bool {
    match outcome {
        DriveOutcome::Failed(reason) => {
            playback.failed(reason);
            true
        }
        DriveOutcome::Ended { last_slot } => {
            playback.stream_ended(last_slot);
            *playing = false;
            false
        }
        DriveOutcome::Stopped => false,
    }
}

#[cfg(test)]
mod outcome_tests {
    use super::*;

    #[test]
    fn finished_outcomes_update_view_playback() {
        let mut playback = MediaPlayback::default();
        playback.loaded(2200, 10);
        playback.play();
        playback.presented(9);
        let mut playing = true;
        assert!(!apply_outcome(
            &mut playback,
            &mut playing,
            DriveOutcome::Ended { last_slot: Some(9) }
        ));
        assert_eq!(playback.state, PlaybackState::Ended);
        assert_eq!(playback.position_slot, 9);
        assert_eq!(playback.last_slot, 9);
        assert!(playback.last_slot_exact);
        assert!(!playing);

        let mut empty = MediaPlayback::default();
        empty.loaded(1000, 10);
        let mut playing = true;
        assert!(!apply_outcome(
            &mut empty,
            &mut playing,
            DriveOutcome::Ended { last_slot: None }
        ));
        assert!(matches!(empty.state, PlaybackState::Unavailable(_)));
        assert!(!playing);

        let mut failed = MediaPlayback::default();
        failed.loaded(1000, 10);
        let mut playing = true;
        assert!(apply_outcome(
            &mut failed,
            &mut playing,
            DriveOutcome::Failed("decode failed".into())
        ));
        assert!(
            matches!(failed.state, PlaybackState::Unavailable(ref reason) if reason == "decode failed")
        );
        let state = failed.state.clone();
        assert!(!apply_outcome(
            &mut failed,
            &mut playing,
            DriveOutcome::Stopped
        ));
        assert_eq!(failed.state, state);
    }
}
