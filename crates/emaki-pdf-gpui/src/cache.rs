//! Per-window page bitmap cache and headless residency policy.
use emaki_page_core::{CancelToken, PageSource, RgbaBitmap};
use gpui::{AnyWindowHandle, Context, RenderImage};
use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
};

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum Lod {
    Thumbnail,
    Page,
}
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub struct CacheKey {
    pub source_id: u64,
    pub page: u32,
    pub lod: Lod,
    pub width_px: u32,
}
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub struct ConsumerId(u64);
#[derive(Clone, Copy, Debug)]
pub struct CacheConfig {
    pub max_entries: usize,
    pub max_bytes: u64,
}
impl Default for CacheConfig {
    fn default() -> Self {
        Self {
            max_entries: 256,
            max_bytes: 512 * 1024 * 1024,
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EvictReason {
    Lru,
    DemandPressure,
    SourceReleased,
    WindowClosed,
}
pub trait AtlasEvictor {
    fn drop_image(&mut self, image: Arc<RenderImage>, reason: EvictReason);
}
impl AtlasEvictor for gpui::Window {
    fn drop_image(&mut self, image: Arc<RenderImage>, reason: EvictReason) {
        if reason != EvictReason::WindowClosed {
            let _ = gpui::Window::drop_image(self, image);
        }
    }
}
pub enum CacheLookup {
    Ready(Arc<RenderImage>),
    Pending,
    Deferred,
    Missing,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Admission {
    Inserted,
    Refused,
    Stale,
}
pub fn rgba_to_render_image(mut bmp: RgbaBitmap) -> Arc<RenderImage> {
    for pixel in bmp.pixels.as_chunks_mut::<4>().0 {
        pixel.swap(0, 2);
    }
    let buffer = image::RgbaImage::from_raw(bmp.width, bmp.height, bmp.pixels)
        .expect("valid RGBA bitmap dimensions");
    Arc::new(RenderImage::new(vec![image::Frame::new(buffer)]))
}
struct Consumer {
    source: u64,
    visible: bool,
    demand: HashSet<CacheKey>,
}
struct Entry {
    image: Arc<RenderImage>,
    bytes: u64,
    painted: bool,
    age: u64,
}
struct Job {
    cancel: CancelToken,
    generation: u64,
    age: u64,
}
pub struct CacheCore {
    config: CacheConfig,
    consumers: HashMap<ConsumerId, Consumer>,
    entries: HashMap<CacheKey, Entry>,
    jobs: HashMap<CacheKey, Job>,
    deferred: HashSet<CacheKey>,
    drops: Vec<(Arc<RenderImage>, EvictReason)>,
    next: u64,
    clock: u64,
    bytes: u64,
}
impl CacheCore {
    pub fn new(config: CacheConfig) -> Self {
        assert!(config.max_entries > 0);
        Self {
            config,
            consumers: HashMap::new(),
            entries: HashMap::new(),
            jobs: HashMap::new(),
            deferred: HashSet::new(),
            drops: Vec::new(),
            next: 0,
            clock: 0,
            bytes: 0,
        }
    }
    fn tick(&mut self) -> u64 {
        self.clock += 1;
        self.clock
    }
    fn union(&self) -> HashSet<CacheKey> {
        self.consumers
            .values()
            .filter(|c| c.visible)
            .flat_map(|c| c.demand.iter().copied())
            .collect()
    }
    pub fn register_consumer(&mut self, source_id: u64) -> ConsumerId {
        self.next += 1;
        let id = ConsumerId(self.next);
        self.consumers.insert(
            id,
            Consumer {
                source: source_id,
                visible: true,
                demand: HashSet::new(),
            },
        );
        id
    }
    fn changed(&mut self, old: HashSet<CacheKey>, own: HashSet<CacheKey>) {
        let union = self.union();
        self.jobs.retain(|k, j| {
            if !union.contains(k) {
                j.cancel.cancel();
                false
            } else {
                true
            }
        });
        self.deferred.retain(|k| union.contains(k));
        for key in own {
            self.deferred.remove(&key);
        }
        if self
            .entries
            .keys()
            .any(|k| old.contains(k) && !union.contains(k))
        {
            self.deferred.clear();
        }
    }
    pub fn set_demand(&mut self, id: ConsumerId, keys: &[CacheKey]) {
        let old = self.union();
        let Some(c) = self.consumers.get_mut(&id) else {
            return;
        };
        let new: HashSet<_> = keys
            .iter()
            .copied()
            .filter(|k| k.source_id == c.source)
            .collect();
        if c.demand == new {
            return;
        }
        let mut own = c.demand.clone();
        own.extend(new.iter().copied());
        c.demand = new;
        self.changed(old, own);
    }
    pub fn set_visible(&mut self, id: ConsumerId, visible: bool) {
        let old = self.union();
        let Some(c) = self.consumers.get_mut(&id) else {
            return;
        };
        if c.visible == visible {
            return;
        }
        c.visible = visible;
        let own = c.demand.clone();
        self.changed(old, own);
    }
    pub fn get(&mut self, key: CacheKey) -> CacheLookup {
        let age = self.tick();
        if let Some(entry) = self.entries.get_mut(&key) {
            entry.age = age;
            CacheLookup::Ready(entry.image.clone())
        } else if self.jobs.contains_key(&key) {
            CacheLookup::Pending
        } else if self.deferred.contains(&key) {
            CacheLookup::Deferred
        } else {
            CacheLookup::Missing
        }
    }
    pub fn mark_painted(&mut self, key: CacheKey) {
        if let Some(entry) = self.entries.get_mut(&key) {
            entry.painted = true;
        }
    }
    pub fn jobs_to_start(&mut self) -> Vec<(CacheKey, CancelToken, u64)> {
        let mut keys: Vec<_> = self
            .union()
            .into_iter()
            .filter(|k| {
                !self.entries.contains_key(k)
                    && !self.jobs.contains_key(k)
                    && !self.deferred.contains(k)
            })
            .collect();
        keys.sort_by_key(|k| (k.source_id, k.page, k.width_px, matches!(k.lod, Lod::Page)));
        keys.into_iter()
            .map(|key| {
                let age = self.tick();
                let cancel = CancelToken::default();
                self.jobs.insert(
                    key,
                    Job {
                        cancel: cancel.clone(),
                        generation: age,
                        age,
                    },
                );
                (key, cancel, age)
            })
            .collect()
    }
    fn remove(&mut self, key: CacheKey, reason: EvictReason) {
        if let Some(entry) = self.entries.remove(&key) {
            self.bytes -= entry.bytes;
            if entry.painted {
                self.drops.push((entry.image, reason));
            }
        }
    }
    fn victim(&self, before: u64) -> Option<(CacheKey, EvictReason)> {
        let demand = self.union();
        self.entries
            .iter()
            .filter(|(_, e)| e.age < before)
            .min_by_key(|(k, e)| {
                (
                    if !demand.contains(k) {
                        0
                    } else if k.lod == Lod::Page {
                        1
                    } else {
                        2
                    },
                    e.age,
                )
            })
            .map(|(k, _)| {
                (
                    *k,
                    if demand.contains(k) {
                        EvictReason::DemandPressure
                    } else {
                        EvictReason::Lru
                    },
                )
            })
    }
    pub fn complete(
        &mut self,
        key: CacheKey,
        generation: u64,
        image: Arc<RenderImage>,
        bytes: u64,
    ) -> Admission {
        let Some(job) = self.jobs.get(&key) else {
            return Admission::Stale;
        };
        if job.generation != generation {
            return Admission::Stale;
        }
        let age = job.age;
        self.jobs.remove(&key);
        if !self.union().contains(&key) {
            return Admission::Stale;
        }
        if bytes > self.config.max_bytes {
            self.deferred.insert(key);
            return Admission::Refused;
        }
        while self.entries.len() >= self.config.max_entries
            || self.bytes.saturating_add(bytes) > self.config.max_bytes
        {
            let Some((victim, reason)) = self.victim(age) else {
                self.deferred.insert(key);
                return Admission::Refused;
            };
            self.remove(victim, reason);
            if reason == EvictReason::DemandPressure {
                self.deferred.insert(victim);
            }
        }
        self.bytes += bytes;
        self.entries.insert(
            key,
            Entry {
                image,
                bytes,
                painted: false,
                age,
            },
        );
        Admission::Inserted
    }
    pub fn release_consumer(&mut self, id: ConsumerId) {
        let old = self.union();
        let Some(c) = self.consumers.remove(&id) else {
            return;
        };
        self.changed(old, c.demand);
        if !self
            .consumers
            .values()
            .any(|other| other.source == c.source)
        {
            let keys: Vec<_> = self
                .entries
                .keys()
                .filter(|k| k.source_id == c.source)
                .copied()
                .collect();
            for key in keys {
                self.remove(key, EvictReason::SourceReleased);
            }
            self.deferred.retain(|k| k.source_id != c.source);
        }
        self.deferred.clear();
    }
    pub fn maintain(&mut self) {
        while self.entries.len() > self.config.max_entries || self.bytes > self.config.max_bytes {
            let Some((key, reason)) = self.victim(u64::MAX) else {
                break;
            };
            self.remove(key, reason);
            if reason == EvictReason::DemandPressure {
                self.deferred.insert(key);
            }
        }
    }
    pub fn take_pending_drops(&mut self) -> Vec<(Arc<RenderImage>, EvictReason)> {
        std::mem::take(&mut self.drops)
    }
    pub fn discard_pending_as_window_closed(&mut self) {
        self.drops.clear();
    }
    pub fn live_entries(&self) -> usize {
        self.entries.len()
    }
    pub fn live_bytes(&self) -> u64 {
        self.bytes
    }
    pub fn deferred_keys(&self) -> &HashSet<CacheKey> {
        &self.deferred
    }
}
pub struct PageBitmapCache {
    core: CacheCore,
    window: AnyWindowHandle,
    sources: HashMap<u64, Arc<dyn PageSource>>,
    consumers: HashMap<ConsumerId, u64>,
}
impl PageBitmapCache {
    pub fn new(window: AnyWindowHandle, config: CacheConfig) -> Self {
        Self {
            core: CacheCore::new(config),
            window,
            sources: HashMap::new(),
            consumers: HashMap::new(),
        }
    }
    pub fn register_consumer(&mut self, source: Arc<dyn PageSource>) -> ConsumerId {
        let id = source.source_id();
        self.sources.insert(id, source);
        let consumer = self.core.register_consumer(id);
        self.consumers.insert(consumer, id);
        consumer
    }
    pub fn set_visible(&mut self, c: ConsumerId, visible: bool) {
        self.core.set_visible(c, visible);
    }
    pub fn request(&mut self, c: ConsumerId, keys: &[CacheKey], cx: &mut Context<Self>) {
        self.core.set_demand(c, keys);
        for (key, cancel, generation) in self.core.jobs_to_start() {
            let Some(source) = self.sources.get(&key.source_id).cloned() else {
                continue;
            };
            cx.spawn(async move |this, cx| {
                let result = cx
                    .background_executor()
                    .spawn(async move {
                        let meta = source.page_meta(key.page)?;
                        if meta.width <= 0.0 || meta.height <= 0.0 {
                            return None;
                        }
                        let height = ((key.width_px as f32 * meta.height / meta.width).round()
                            as u32)
                            .max(1);
                        let bmp = source
                            .render(key.page, key.width_px, height, &cancel)
                            .ok()?;
                        let bytes = bmp.pixels.len() as u64;
                        Some((rgba_to_render_image(bmp), bytes))
                    })
                    .await;
                let _ = this.update(cx, |cache, cx| {
                    if let Some((image, bytes)) = result {
                        cache.core.complete(key, generation, image, bytes);
                    } else {
                        cache.core.fail(key, generation);
                    }
                    cx.notify();
                });
            })
            .detach();
        }
    }
    pub fn get(&mut self, key: CacheKey) -> CacheLookup {
        self.core.get(key)
    }
    pub fn mark_painted(&mut self, key: CacheKey) {
        self.core.mark_painted(key);
    }
    pub fn flush(&mut self, evictor: &mut impl AtlasEvictor) {
        self.core.maintain();
        for (image, reason) in self.core.take_pending_drops() {
            evictor.drop_image(image, reason);
        }
    }
    pub fn release_consumer(&mut self, c: ConsumerId, cx: &mut Context<Self>) {
        self.core.release_consumer(c);
        if let Some(source) = self.consumers.remove(&c)
            && !self.consumers.values().any(|s| *s == source)
        {
            self.sources.remove(&source);
        }
        let window = self.window;
        let entity = cx.entity();
        cx.defer(move |cx| {
            if window
                .update(cx, |_, w, cx| entity.update(cx, |cache, _| cache.flush(w)))
                .is_err()
            {
                entity.update(cx, |cache, _| cache.core.discard_pending_as_window_closed());
            }
        });
    }
}
impl CacheCore {
    fn fail(&mut self, key: CacheKey, generation: u64) {
        if self
            .jobs
            .get(&key)
            .is_some_and(|j| j.generation == generation)
        {
            self.jobs.remove(&key);
            self.deferred.insert(key);
        }
    }
}
