use emaki_page_core::{
    CancelToken, NormPt, NormRect, PageSource, RenderError, SelectionCtx, find_text, select_lasso,
};
use emaki_page_images::{
    ImagePageSource, OcrBlock, OcrPageLayer, OcrWord, parse_ocr_sidecar, serialize_ocr_sidecar,
};
fn model(r: NormRect) -> OcrPageLayer {
    OcrPageLayer {
        page_width: 12,
        page_height: 16,
        language: None,
        blocks: vec![OcrBlock {
            text: "word".into(),
            words: vec![OcrWord {
                text: "word".into(),
                rect: r,
                confidence: Some(0.5),
            }],
        }],
    }
}
#[test]
fn exhaustive_round_trip_and_validation() {
    for n in 0..=10000 {
        for r in [
            NormRect {
                x0: n,
                y0: n,
                x1: 10000,
                y1: 10000,
            },
            NormRect {
                x0: 0,
                y0: 0,
                x1: n,
                y1: n,
            },
        ] {
            let m = model(r);
            assert_eq!(parse_ocr_sidecar(&serialize_ocr_sidecar(&m)).unwrap(), m);
        }
    }
    let input = |r: &str, c: &str| {
        format!(
            r#"{{"version":1,"page_width":1,"page_height":1,"extra":true,"blocks":[{{"text":"x","words":[{{"text":"x","rect":{r},"confidence":{c}}}]}}]}}"#
        )
    };
    let m = parse_ocr_sidecar(&input("[0.00074,0,0.00074,1]", "1")).unwrap();
    assert_eq!(
        (m.blocks[0].words[0].rect.x0, m.blocks[0].words[0].rect.x1),
        (7, 8)
    );
    let s = serialize_ocr_sidecar(&m);
    assert!(s.contains("0.0007,0.0000,0.0008"));
    assert_eq!(parse_ocr_sidecar(&s).unwrap(), m);
    for r in [
        "[-0.0001,0,1,1]",
        "[0,0,1.00001,1]",
        "[1,0,0,1]",
        "[\"NaN\",0,1,1]",
    ] {
        assert!(parse_ocr_sidecar(&input(r, "1")).is_err());
    }
    assert!(parse_ocr_sidecar(&input("[0,0,1,1]", "1.5")).is_err());
    assert!(
        parse_ocr_sidecar(&input("[0,0,1,1]", "1").replace("\"version\":1", "\"version\":2"))
            .is_err()
    );
    assert!(parse_ocr_sidecar(r#"{"version":1,"page_width":1,"page_height":1}"#).is_err());
}
#[test]
fn deck_search_and_selection() {
    let dir = std::env::temp_dir().join(format!(
        "emaki-deck-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    std::fs::create_dir_all(&dir).unwrap();
    let img = image::RgbImage::from_pixel(12, 16, image::Rgb([12, 34, 56]));
    let paths = ["png", "jpg", "webp"]
        .map(|ext| {
            let p = dir.join(format!("page.{ext}"));
            img.save(&p).unwrap();
            p
        })
        .to_vec();
    let mut deck = ImagePageSource::from_paths(paths).unwrap();
    assert_eq!(deck.page_count(), 3);
    for i in 0..3 {
        let m = deck.page_meta(i).unwrap();
        assert_eq!((m.width, m.height), (12.0, 16.0));
        assert!(!m.kind.supports_text_selection());
    }
    assert!(find_text(&deck, "猫").is_empty());
    let bmp = deck.render(0, 120, 160, &CancelToken::default()).unwrap();
    assert_eq!(
        (bmp.width, bmp.height, bmp.pixels.len()),
        (120, 160, 120 * 160 * 4)
    );
    let cancel = CancelToken::default();
    cancel.cancel();
    assert_eq!(deck.render(0, 1, 1, &cancel), Err(RenderError::Cancelled));
    let repeated = parse_ocr_sidecar(include_str!("fixtures/repeated_words.ocr.json")).unwrap();
    let layer = repeated.to_text_layer();
    assert_eq!(
        layer.blocks[0]
            .words
            .iter()
            .map(|w| w.range.clone())
            .collect::<Vec<_>>(),
        vec![0..3, 4..7]
    );
    deck.attach_ocr(0, repeated).unwrap();
    let matches = find_text(&deck, "猫");
    assert_eq!(matches.len(), 2);
    assert!(matches[0].range.end < matches[1].range.start);
    let layer = parse_ocr_sidecar(include_str!("fixtures/two_column.ocr.json"))
        .unwrap()
        .to_text_layer();
    let poly = [
        NormPt { x: 1100, y: 1100 },
        NormPt { x: 1900, y: 1100 },
        NormPt { x: 1900, y: 1900 },
        NormPt { x: 1100, y: 1900 },
    ];
    let ctx = SelectionCtx {
        source_rev: 0,
        abs_page: 0,
        embed_id: None,
    };
    assert_eq!(
        select_lasso(Some(&layer), &[], &poly, ctx)
            .unwrap()
            .expanded_text,
        "Alpha one."
    );
    let empty = select_lasso(None, &[], &poly, ctx).unwrap();
    assert!(empty.crop_rect.is_some());
    assert!(empty.raw_ranges.is_empty());
    std::fs::remove_dir_all(dir).unwrap();
}
