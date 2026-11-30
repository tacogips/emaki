use std::sync::Arc;

use emaki_page_core::RgbaBitmap;
use emaki_pdf_gpui::cache::{
    Admission, AtlasEvictor, CacheConfig, CacheCore, CacheKey, CacheLookup, EvictReason, Lod,
    rgba_to_render_image,
};
use gpui::RenderImage;

fn key(page: u32) -> CacheKey {
    CacheKey {
        source_id: 1,
        page,
        lod: Lod::Thumbnail,
        width_px: 120,
    }
}

fn image() -> Arc<RenderImage> {
    rgba_to_render_image(RgbaBitmap {
        width: 1,
        height: 1,
        pixels: vec![1, 2, 3, 255],
    })
}

#[derive(Default)]
struct Recorder(Vec<(Arc<RenderImage>, EvictReason)>);
impl AtlasEvictor for Recorder {
    fn drop_image(&mut self, image: Arc<RenderImage>, reason: EvictReason) {
        self.0.push((image, reason));
    }
}
fn flush(cache: &mut CacheCore, recorder: &mut Recorder) {
    for (image, reason) in cache.take_pending_drops() {
        recorder.drop_image(image, reason);
    }
}

#[test]
fn cache_spike_scroll_has_bounded_residency_and_one_drop_per_painted_eviction() {
    let mut cache = CacheCore::new(CacheConfig {
        max_entries: 24,
        max_bytes: 96,
    });
    let consumer = cache.register_consumer(1);
    let mut recorder = Recorder::default();
    let mut inserted = 0;
    let mut images = Vec::new();
    for start in (0..=488).chain((0..=488).rev()) {
        let demand: Vec<_> = (start..start + 12).map(key).collect();
        cache.set_demand(consumer, &demand);
        for (k, _, generation) in cache.jobs_to_start() {
            let bitmap = image();
            assert_eq!(
                cache.complete(k, generation, bitmap.clone(), 4),
                Admission::Inserted
            );
            images.push(bitmap);
            inserted += 1;
            cache.mark_painted(k);
            flush(&mut cache, &mut recorder);
        }
        cache.maintain();
        flush(&mut cache, &mut recorder);
        assert!(cache.live_entries() <= 24);
        assert!(cache.live_bytes() <= 96);
        assert_eq!(inserted - recorder.0.len(), cache.live_entries());
    }
    cache.release_consumer(consumer);
    flush(&mut cache, &mut recorder);
    assert_eq!(inserted, recorder.0.len());
    for bitmap in &images {
        assert_eq!(
            recorder
                .0
                .iter()
                .filter(|(dropped, _)| Arc::ptr_eq(dropped, bitmap))
                .count(),
            1
        );
    }
    assert!(
        recorder
            .0
            .iter()
            .any(|(_, reason)| *reason == EvictReason::Lru)
    );
}

#[test]
fn cache_shared_source_release_and_closed_window() {
    let mut cache = CacheCore::new(CacheConfig::default());
    let a = cache.register_consumer(1);
    let b = cache.register_consumer(1);
    let k = key(1);
    cache.set_demand(a, &[k]);
    cache.set_demand(b, &[k]);
    let (_, _, generation) = cache.jobs_to_start().pop().unwrap();
    let bitmap = image();
    assert_eq!(
        cache.complete(k, generation, bitmap.clone(), 4),
        Admission::Inserted
    );
    cache.mark_painted(k);
    let mut recorder = Recorder::default();
    cache.release_consumer(a);
    flush(&mut cache, &mut recorder);
    assert!(matches!(cache.get(k), CacheLookup::Ready(_)));
    assert!(recorder.0.is_empty());
    cache.release_consumer(b);
    flush(&mut cache, &mut recorder);
    assert_eq!(recorder.0.len(), 1);
    assert!(Arc::ptr_eq(&recorder.0[0].0, &bitmap));
    assert_eq!(recorder.0[0].1, EvictReason::SourceReleased);
    assert_eq!(cache.live_entries(), 0);

    let c = cache.register_consumer(1);
    cache.set_demand(c, &[k]);
    let (_, _, generation) = cache.jobs_to_start().pop().unwrap();
    assert_eq!(
        cache.complete(k, generation, image(), 4),
        Admission::Inserted
    );
    cache.mark_painted(k);
    cache.release_consumer(c);
    cache.discard_pending_as_window_closed();
    assert!(cache.take_pending_drops().is_empty());
}

#[test]
fn cache_offscreen_withdraws_only_its_union_demand() {
    let mut cache = CacheCore::new(CacheConfig::default());
    let a = cache.register_consumer(1);
    let b = cache.register_consumer(1);
    let (k, j) = (key(1), key(2));
    cache.set_demand(a, &[k, j]);
    cache.set_demand(b, &[k]);
    let jobs = cache.jobs_to_start();
    let (_, k_token, k_generation) = jobs.iter().find(|(item, _, _)| *item == k).unwrap();
    let (_, j_token, _) = jobs.iter().find(|(item, _, _)| *item == j).unwrap();
    cache.set_visible(a, false);
    assert!(!k_token.is_cancelled());
    assert!(j_token.is_cancelled());
    assert_eq!(
        cache.complete(k, *k_generation, image(), 4),
        Admission::Inserted
    );
    assert!(matches!(cache.get(k), CacheLookup::Ready(_)));
    cache.set_visible(a, true);
    cache.set_demand(a, &[k, j]);
    assert_eq!(
        cache
            .jobs_to_start()
            .iter()
            .map(|(item, _, _)| *item)
            .collect::<Vec<_>>(),
        vec![j]
    );
}

#[test]
fn cache_entry_and_byte_pressure_defer_without_retry_loop() {
    for config in [
        CacheConfig {
            max_entries: 256,
            max_bytes: 4096,
        },
        CacheConfig {
            max_entries: 300,
            max_bytes: 1024,
        },
    ] {
        let mut cache = CacheCore::new(config);
        let c = cache.register_consumer(1);
        let demand: Vec<_> = (0..257).map(key).collect();
        cache.set_demand(c, &demand);
        let mut recorder = Recorder::default();
        for (k, _, generation) in cache.jobs_to_start() {
            assert_eq!(
                cache.complete(k, generation, image(), 4),
                Admission::Inserted
            );
            cache.mark_painted(k);
            flush(&mut cache, &mut recorder);
        }
        assert_eq!(cache.live_entries(), 256);
        assert_eq!(cache.live_bytes(), 1024);
        assert_eq!(cache.deferred_keys().len(), 1);
        assert!(cache.deferred_keys().contains(&key(0)));
        assert_eq!(recorder.0.len(), 1);
        assert_eq!(recorder.0[0].1, EvictReason::DemandPressure);
        for _ in 0..10 {
            cache.set_demand(c, &demand);
            assert!(cache.jobs_to_start().is_empty());
        }
    }
}

#[test]
fn cache_retry_when_other_consumer_withdraws_and_stale_jobs_are_discarded() {
    let mut cache = CacheCore::new(CacheConfig {
        max_entries: 1,
        max_bytes: 4,
    });
    let a = cache.register_consumer(1);
    let b = cache.register_consumer(1);
    let (ka, kb) = (key(1), key(2));
    cache.set_demand(a, &[ka]);
    let (_, _, generation) = cache.jobs_to_start().pop().unwrap();
    let first = image();
    assert_eq!(
        cache.complete(ka, generation, first.clone(), 4),
        Admission::Inserted
    );
    cache.mark_painted(ka);
    cache.set_demand(b, &[kb]);
    let (_, _, generation) = cache.jobs_to_start().pop().unwrap();
    // A request made since the job began is newer than B, so B is refused.
    assert!(matches!(cache.get(ka), CacheLookup::Ready(_)));
    assert_eq!(
        cache.complete(kb, generation, image(), 4),
        Admission::Refused
    );
    cache.set_visible(a, false);
    let (_, _, generation) = cache.jobs_to_start().pop().unwrap();
    assert_eq!(
        cache.complete(kb, generation, image(), 4),
        Admission::Inserted
    );
    let mut recorder = Recorder::default();
    flush(&mut cache, &mut recorder);
    assert_eq!(recorder.0.len(), 1);
    assert!(Arc::ptr_eq(&recorder.0[0].0, &first));
    assert_eq!(recorder.0[0].1, EvictReason::Lru);
    for _ in 0..10 {
        assert!(cache.jobs_to_start().is_empty());
    }
    assert_eq!(cache.complete(kb, generation, image(), 4), Admission::Stale);
}

#[test]
fn cache_refuses_oversized_item_and_stale_generation() {
    let mut cache = CacheCore::new(CacheConfig {
        max_entries: 1,
        max_bytes: 3,
    });
    let c = cache.register_consumer(1);
    let k = key(1);
    cache.set_demand(c, &[k]);
    let (_, cancel, generation) = cache.jobs_to_start().pop().unwrap();
    cache.set_demand(c, &[]);
    assert!(cancel.is_cancelled());
    assert_eq!(cache.complete(k, generation, image(), 4), Admission::Stale);
    cache.set_demand(c, &[k]);
    let (_, _, generation) = cache.jobs_to_start().pop().unwrap();
    assert_eq!(
        cache.complete(k, generation, image(), 4),
        Admission::Refused
    );
    assert_eq!(cache.live_entries(), 0);
    assert_eq!(cache.live_bytes(), 0);
}
