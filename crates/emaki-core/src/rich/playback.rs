//! Slot-authoritative video playback state.

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PlaybackState {
    Unloaded,
    Loading,
    Ready,
    Playing,
    Paused,
    Ended,
    Unavailable(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MediaPlayback {
    pub state: PlaybackState,
    pub position_slot: u64,
    pub rate: u32,
    pub last_slot: u64,
    pub last_slot_exact: bool,
    pub duration_ms: u64,
    resume_state: PlaybackState,
}

impl Default for MediaPlayback {
    fn default() -> Self {
        Self {
            state: PlaybackState::Unloaded,
            position_slot: 0,
            rate: 0,
            last_slot: 0,
            last_slot_exact: false,
            duration_ms: 0,
            resume_state: PlaybackState::Unloaded,
        }
    }
}

impl MediaPlayback {
    pub fn position_ms(&self) -> u64 {
        if self.rate == 0 {
            return 0;
        }
        ((u128::from(self.position_slot) * 1000 / u128::from(self.rate)).min(u128::from(u64::MAX)))
            as u64
    }
    pub fn slot_for_ms(&self, t_ms: u64) -> u64 {
        ((u128::from(t_ms) * u128::from(self.rate) / 1000).min(u128::from(self.last_slot))) as u64
    }
    pub fn loaded(&mut self, duration_ms: u64, rate: u32) {
        self.duration_ms = duration_ms;
        self.rate = rate;
        let slots = (u128::from(duration_ms) * u128::from(rate)).div_ceil(1000);
        self.last_slot = slots.saturating_sub(1).min(u128::from(u64::MAX)) as u64;
        self.last_slot_exact = false;
        self.state = PlaybackState::Ready;
    }
    pub fn play(&mut self) {
        match self.state {
            PlaybackState::Ready | PlaybackState::Paused => self.state = PlaybackState::Playing,
            PlaybackState::Ended => {
                self.position_slot = 0;
                self.state = PlaybackState::Playing;
            }
            _ => {}
        }
    }
    pub fn pause(&mut self) {
        if self.state == PlaybackState::Playing {
            self.state = PlaybackState::Paused;
        }
    }
    pub fn seek(&mut self, t_ms: u64) -> u64 {
        self.position_slot = self.slot_for_ms(t_ms);
        if self.state == PlaybackState::Ended {
            self.state = PlaybackState::Paused;
        }
        self.position_slot
    }
    pub fn begin_loading(&mut self) {
        if self.state != PlaybackState::Loading {
            self.resume_state = self.state.clone();
        }
        self.state = PlaybackState::Loading;
    }
    pub fn presented(&mut self, slot: u64) {
        self.position_slot = slot;
        if self.state == PlaybackState::Loading {
            self.state = self.resume_state.clone();
        }
    }
    pub fn stream_ended(&mut self, last_presented: Option<u64>) {
        if let Some(slot) = last_presented {
            self.position_slot = slot;
            self.last_slot = slot;
            self.last_slot_exact = true;
            self.state = PlaybackState::Ended;
        } else {
            self.state = PlaybackState::Unavailable("no video frames".into());
        }
    }
    pub fn failed(&mut self, reason: String) {
        self.state = PlaybackState::Unavailable(reason);
    }
    pub fn controls_enabled(&self) -> bool {
        !matches!(
            self.state,
            PlaybackState::Unloaded | PlaybackState::Loading | PlaybackState::Unavailable(_)
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rich_playback_transitions() {
        let mut p = MediaPlayback::default();
        p.loaded(1000, 10);
        assert_eq!(p.last_slot, 9);
        assert_eq!(p.seek(1000), 9);
        assert_eq!(p.seek(550), 5);
        p.loaded(1001, 10);
        assert_eq!(p.last_slot, 10);
        assert!(!p.last_slot_exact);
        p.loaded(1000, 3);
        p.play();
        p.presented(1);
        p.pause();
        p.play();
        assert_eq!(p.position_ms(), 333);
        assert_eq!(p.position_slot, 1);
        p.begin_loading();
        assert!(!p.controls_enabled());
        p.presented(1);
        assert_eq!(p.state, PlaybackState::Playing);
        p.stream_ended(Some(9));
        assert_eq!(p.state, PlaybackState::Ended);
        assert_eq!(p.position_slot, 9);
        assert_eq!(p.last_slot, 9);
        assert!(p.last_slot_exact);
        p.play();
        assert_eq!(p.position_slot, 0);
        assert_eq!(p.state, PlaybackState::Playing);
        p.stream_ended(None);
        assert_eq!(
            p.state,
            PlaybackState::Unavailable("no video frames".into())
        );
        assert!(!p.controls_enabled());
    }
}
