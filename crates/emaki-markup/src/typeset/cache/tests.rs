use super::*;
use std::sync::mpsc::channel;
use std::time::Duration;

fn raster(size: usize) -> Pages {
    Some(vec![BlockKind::Raster {
        png: vec![0; size],
        width: 1,
        height: 1,
    }])
}

#[test]
fn warm_hit_completes_while_cold_compilation_is_parked() {
    let cache = Cache::default();
    let cache = &cache;
    cache.get(Syntax::Typst, "warm", || raster(1));
    std::thread::scope(|scope| {
        let (started, signal) = channel();
        let (resume, paused) = channel();
        let cold = scope.spawn(|| {
            cache.get(Syntax::Typst, "cold", move || {
                started.send(()).expect("started");
                paused.recv().expect("resume");
                raster(2)
            })
        });
        signal.recv().expect("compiling");
        let (result, received) = channel();
        scope.spawn(move || {
            let hit = cache.get(Syntax::Typst, "warm", || None);
            let duplicate = cache
                .entry(Syntax::Typst, "cold", || raster(3))
                .expect("joined");
            assert!(duplicate.pages.get().is_none());
            result.send((hit, duplicate)).expect("send hit");
        });
        // Only a deadlock guard. Completion is ordered by channels, not sleeps.
        let hit = received.recv_timeout(Duration::from_secs(5));
        resume.send(()).expect("resume cold");
        let (warm, duplicate) = hit.expect("hit and join before release");
        assert_eq!(warm, raster(1));
        assert_eq!(duplicate.pages.wait(), &raster(2));
        assert_eq!(cold.join().expect("cold"), raster(2));
    });
}

#[test]
fn failures_are_cached_per_syntax_and_panics_release_the_active_slot() {
    let cache = Cache::default();
    assert_eq!(cache.get(Syntax::Typst, "invalid", || None), None);
    assert_eq!(cache.get(Syntax::Typst, "invalid", || raster(1)), None);
    assert_eq!(cache.get(Syntax::Latex, "invalid", || raster(2)), raster(2));
    let (send, receive) = channel();
    let failed = cache.get(Syntax::Typst, "panic", || {
        let waiter = cache
            .entry(Syntax::Typst, "panic", || raster(1))
            .expect("joined");
        send.send(waiter).expect("capture pending entry");
        panic!("worker error")
    });
    assert_eq!(failed, None);
    let waiter = receive.try_recv().expect("captured pending entry");
    assert_eq!(waiter.pages.get(), Some(&None));
    assert_eq!(cache.get(Syntax::Typst, "panic", || raster(1)), None);
    assert_eq!(cache.get(Syntax::Typst, "other", || raster(1)), raster(1));
}

#[test]
fn cache_enforces_entry_and_total_png_budgets() {
    let cache = Cache::default();
    for source in ["a", "b"] {
        cache.get(Syntax::Typst, source, || raster(MAX_ENTRY_BYTES));
    }
    assert_eq!(cache.0.lock().expect("index").bytes, MAX_TOTAL_BYTES);
    cache.get(Syntax::Typst, "c", || raster(1));
    {
        let index = cache.0.lock().expect("index");
        assert_eq!(index.bytes, MAX_ENTRY_BYTES + 1);
        assert_eq!(&*index.ready[0].0.source, "b");
    }
    assert!(
        cache
            .get(Syntax::Typst, "large", || raster(MAX_ENTRY_BYTES + 1))
            .is_some()
    );
    assert_eq!(cache.get(Syntax::Typst, "large", || None), None);
    for i in 0..MAX_ENTRIES {
        cache.get(Syntax::Typst, &i.to_string(), || None);
    }
    let index = cache.0.lock().expect("index");
    assert_eq!(index.ready.len(), MAX_ENTRIES);
    assert_eq!(index.bytes, 0);
}
