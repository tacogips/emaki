use std::sync::Arc;

use emaki_page_core::{CancelToken, PageSource, RenderError};
use emaki_pdf_hayro::{HayroPdfSource, sample};

#[test]
fn raster_and_shared_source() {
    let source = Arc::new(HayroPdfSource::open(sample::english_two_column(false).into()).unwrap());
    let token = CancelToken::default();
    let bitmap = source.render(0, 120, 200, &token).unwrap();
    assert_eq!((bitmap.width, bitmap.height), (120, 160));
    assert!(bitmap.pixels.as_chunks::<4>().0.iter().all(|p| p[3] == 255));
    assert!(bitmap.pixels.as_chunks::<4>().0.iter().any(|p| p[0] < 255));
    token.cancel();
    assert_eq!(
        source.render(0, 120, 200, &token),
        Err(RenderError::Cancelled)
    );
    assert_eq!(
        source.render(1, 120, 200, &CancelToken::default()),
        Err(RenderError::PageOutOfRange)
    );
    let threads: Vec<_> = (0..4)
        .map(|_| {
            let source = source.clone();
            std::thread::spawn(move || source.render(0, 120, 200, &CancelToken::default()).unwrap())
        })
        .collect();
    for thread in threads {
        assert_eq!(thread.join().unwrap().width, 120);
    }
}

#[test]
fn raster_lod_limits() {
    let source = HayroPdfSource::open(sample::english_two_column(false).into()).unwrap();
    let token = CancelToken::default();
    let bitmap = source.render(0, 2400, 4000, &token).unwrap();
    assert_eq!((bitmap.width, bitmap.height), (2400, 3200));
    drop(bitmap);
    let bitmap = source.render(0, 20000, 20000, &token).unwrap();
    assert_eq!((bitmap.width, bitmap.height), (6144, 8192));
}

#[test]
fn text_selection_and_regions() {
    use emaki_page_core::{NormPt, SelectionCtx, select_lasso};
    for rotated in [false, true] {
        let source = HayroPdfSource::open(sample::english_two_column(rotated).into()).unwrap();
        let layer = source.text_layer(0).unwrap();
        assert!(Arc::ptr_eq(&layer, &source.text_layer(0).unwrap()));
        let block = layer
            .blocks
            .iter()
            .find(|b| b.text.contains("Alpha"))
            .unwrap();
        let other = layer
            .blocks
            .iter()
            .find(|b| b.text.contains("Separate"))
            .unwrap();
        assert_ne!(block.id, other.id);
        let alpha = block
            .words
            .iter()
            .find(|w| &block.text[w.range.clone()] == "Alpha")
            .unwrap()
            .rect;
        if rotated {
            assert!((i32::from(alpha.x0) - 9100).abs() < 250);
            assert!((i32::from(alpha.y0) - 550).abs() < 150);
        } else {
            assert!((i32::from(alpha.x0) - 1000).abs() < 100);
            assert!((i32::from(alpha.y0) - 1090).abs() < 200);
        }
        assert_eq!(block.text, "Alpha beta gamma delta epsilon continues here.");
        for word in ["Alpha", "continues"] {
            let rect = block
                .words
                .iter()
                .find(|w| &block.text[w.range.clone()] == word)
                .unwrap()
                .rect;
            let poly = [
                NormPt {
                    x: rect.x0,
                    y: rect.y0,
                },
                NormPt {
                    x: rect.x1,
                    y: rect.y0,
                },
                NormPt {
                    x: rect.x1,
                    y: rect.y1,
                },
                NormPt {
                    x: rect.x0,
                    y: rect.y1,
                },
            ];
            let selected = select_lasso(
                Some(&layer),
                &[],
                &poly,
                SelectionCtx {
                    source_rev: 1,
                    abs_page: 0,
                    embed_id: None,
                },
            )
            .unwrap();
            assert_eq!(selected.expanded_text, block.text);
            assert!(selected.expanded.iter().all(|(id, _)| *id == block.id));
            assert!(
                selected
                    .sentence_rects
                    .iter()
                    .all(|r| block.words.iter().any(|w| w.rect == *r))
            );
        }
    }
    let source = HayroPdfSource::open(sample::japanese_cid().into()).unwrap();
    let text = source.text_layer(0).unwrap();
    assert_eq!(
        text.blocks
            .iter()
            .map(|b| b.text.as_str())
            .collect::<String>(),
        "日本語"
    );
    assert!(
        text.blocks
            .iter()
            .flat_map(|b| &b.words)
            .all(|w| w.rect.is_pos_area())
    );
    let image_source = HayroPdfSource::open(sample::repeated_image().into()).unwrap();
    assert!(image_source.text_layer(0).is_none());
    let images = image_source.image_regions(0);
    assert_eq!(images.len(), 3);
    for (region, x) in images.iter().zip([1000i32, 4000, 7000]) {
        assert!((i32::from(region.rect.x0) - x).abs() < 100);
        assert!((i32::from(region.rect.y0) - 1000).abs() < 100);
        assert!((i32::from(region.rect.x1) - x - 2000).abs() < 100);
        assert!((i32::from(region.rect.y1) - 3000).abs() < 100);
    }
}
