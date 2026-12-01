use emaki_pdf_hayro::sample;
use hayro::hayro_syntax::Pdf;
use hayro::kurbo::{BezPath, Point, Rect, Shape};
use hayro_interpret::font::{Glyph, GlyphRun};
use hayro_interpret::hayro_cmap::BfString;
use hayro_interpret::util::TransformExt;
use hayro_interpret::{
    BlendMode, ClipPath, Context, Device, DrawMode, DrawProps, Image, ImageDrawProps,
    InterpreterCache, InterpreterSettings, SoftMask, interpret_page,
};
use std::sync::atomic::{AtomicBool, Ordering};

#[derive(Default)]
struct Collector {
    glyphs: Vec<(Point, Option<String>, Option<Rect>)>,
    images: Vec<Rect>,
    clips: usize,
    clip_stack: Vec<Rect>,
}
impl Device<'_> for Collector {
    fn draw_path(&mut self, _: &BezPath, _: DrawProps<'_>, _: &DrawMode) {}
    fn push_clip_path(&mut self, clip: &ClipPath) {
        self.clips += 1;
        self.clip_stack.push(clip.path.bounding_box());
    }
    fn push_transparency_group(&mut self, _: f32, _: Option<SoftMask<'_>>, _: BlendMode) {}
    fn draw_glyph_run(&mut self, run: &GlyphRun<'_, '_>, props: DrawProps<'_>, _: &DrawMode) {
        for glyph in run.glyphs() {
            let transform = props.transform * glyph.transform();
            let unicode = glyph.as_unicode().map(|value| match value {
                BfString::Char(c) => c.to_string(),
                BfString::String(s) => s,
            });
            let bounds = match &**glyph {
                Glyph::Outline(outline) => Some((transform * outline.outline()).bounding_box()),
                Glyph::Type3(_) => None,
            };
            self.glyphs.push((transform * Point::ZERO, unicode, bounds));
        }
    }
    fn draw_image(&mut self, _: Image<'_, '_>, props: ImageDrawProps<'_>) {
        let mut rect = props
            .transform
            .transform_rect_bbox(Rect::new(0.0, 0.0, 8.0, 8.0));
        for clip in &self.clip_stack {
            rect = rect.intersect(*clip);
        }
        self.images.push(rect);
    }
    fn pop_clip(&mut self) {
        self.clip_stack.pop().expect("balanced clip stack");
    }
    fn pop_transparency_group(&mut self) {}
}
fn collect(bytes: Vec<u8>) -> Collector {
    let pdf = Pdf::new(bytes).unwrap();
    let page = &pdf.pages()[0];
    let cache = InterpreterCache::new();
    let mut context = Context::new(
        page.initial_transform(true).to_kurbo(),
        Rect::new(
            0.0,
            0.0,
            f64::from(page.render_dimensions().0),
            f64::from(page.render_dimensions().1),
        ),
        &cache,
        pdf.xref(),
        InterpreterSettings::default(),
    );
    let mut collector = Collector::default();
    interpret_page(page, &mut context, &mut collector);
    collector
}
#[test]
fn s1_interpret_fixtures() {
    for (rotated, expected_x, expected_y, width, height) in [
        (false, 0.10, 0.125, 600.0, 800.0),
        (true, 660.0 / 720.0, 30.0 / 540.0, 720.0, 540.0),
    ] {
        let c = collect(sample::english_two_column(rotated));
        let text: String = c.glyphs[..5]
            .iter()
            .filter_map(|(_, text, _)| text.as_deref())
            .collect();
        assert_eq!(text, "Alpha");
        let alpha = c.glyphs[..5]
            .iter()
            .map(|(_, _, bounds)| bounds.unwrap())
            .reduce(|a, b| a.union(b))
            .unwrap();
        let expected_alpha = if rotated {
            Rect::new(656.688, 30.224, 671.488, 70.496)
        } else {
            Rect::new(60.224, 88.512, 100.496, 103.312)
        };
        for (actual, expected, dimension) in [
            (alpha.x0, expected_alpha.x0, width),
            (alpha.y0, expected_alpha.y0, height),
            (alpha.x1, expected_alpha.x1, width),
            (alpha.y1, expected_alpha.y1, height),
        ] {
            assert!(((actual - expected) / dimension).abs() < 0.01);
        }
        let (origin, unicode, bounds) = &c.glyphs[0];
        assert_eq!(unicode.as_deref(), Some("A"));
        assert!((origin.x / width - expected_x).abs() < 0.01);
        assert!((origin.y / height - expected_y).abs() < 0.01);
        let bounds = bounds.unwrap();
        let expected = if rotated {
            Rect::new(660.0, 30.224, 671.488, 40.464)
        } else {
            Rect::new(60.224, 88.512, 70.464, 100.0)
        };
        for (actual, expected, dimension) in [
            (bounds.x0, expected.x0, width),
            (bounds.y0, expected.y0, height),
            (bounds.x1, expected.x1, width),
            (bounds.y1, expected.y1, height),
        ] {
            assert!(((actual - expected) / dimension).abs() < 0.01);
        }
        assert!(c.glyphs.iter().all(|(_, unicode, _)| unicode.is_some()));
    }
    let c = collect(sample::japanese_cid());
    let mapped: String = c
        .glyphs
        .iter()
        .filter_map(|(_, text, _)| text.as_deref())
        .collect();
    assert_eq!(mapped, "日本語");
    assert_eq!(
        c.glyphs
            .iter()
            .filter(|(_, text, _)| text.is_none())
            .count(),
        3
    );
    assert!((c.glyphs[0].0.x / 600.0 - 0.10).abs() < 0.01);
    assert!((c.glyphs[0].0.y / 800.0 - 0.125).abs() < 0.01);
    let c = collect(sample::repeated_image());
    assert_eq!(c.images.len(), 3);
    for (rect, expected_x) in c.images.iter().zip([0.10, 0.40, 0.70]) {
        assert!((rect.x0 / 600.0 - expected_x).abs() < 0.01);
        assert!((rect.y0 / 800.0 - 0.10).abs() < 0.01);
        assert!((rect.width() / 600.0 - 0.20).abs() < 0.01);
        assert!((rect.height() / 800.0 - 0.20).abs() < 0.01);
    }
    assert!(c.clips > 0);
    assert!(c.clip_stack.is_empty());
}
#[test]
fn s2_pdf_send_sync() {
    fn assert_send_sync<T: Send + Sync>() {}
    assert_send_sync::<Pdf>();
}
fn render_square(pdf: &Pdf, requested: u32) -> hayro::vello_cpu::Pixmap {
    let page = &pdf.pages()[0];
    let side = requested.clamp(1, 8192) as f32;
    let (width, height) = page.render_dimensions();
    hayro::render(
        page,
        &hayro::RenderCache::new(),
        &InterpreterSettings::default(),
        &hayro::RenderSettings::default(),
        &hayro::PixmapSettings {
            x_scale: side / width,
            y_scale: side / height,
            bg_color: hayro::vello_cpu::color::palette::css::WHITE,
        },
    )
}

#[test]
fn s3_white_raster_and_dimension_clamp() {
    let pdf = Pdf::new(sample::english_two_column(false)).unwrap();
    for requested in [8192, 70_000] {
        let pixmap = render_square(&pdf, requested);
        assert_eq!((pixmap.width(), pixmap.height()), (8192, 8192));
        assert!(pixmap.data().iter().all(|p| p.a == 255));
    }
}

#[test]
fn s4_cancellation_at_job_boundaries() {
    #[derive(Debug, PartialEq)]
    struct Cancelled;
    fn job(
        cancel: &AtomicBool,
        cancel_after_parse: bool,
        cancel_after_render: bool,
        renders: &mut usize,
    ) -> Result<hayro::vello_cpu::Pixmap, Cancelled> {
        if cancel.load(Ordering::Relaxed) {
            return Err(Cancelled);
        }
        let pdf = Pdf::new(sample::english_two_column(false)).unwrap();
        if cancel_after_parse {
            cancel.store(true, Ordering::Relaxed);
        }
        *renders += 1;
        let raster = render_square(&pdf, 64);
        if cancel_after_render {
            cancel.store(true, Ordering::Relaxed);
        }
        if cancel.load(Ordering::Relaxed) {
            Err(Cancelled)
        } else {
            Ok(raster)
        }
    }
    let mut renders = 0;
    assert!(job(&AtomicBool::new(true), false, false, &mut renders).is_err());
    assert_eq!(renders, 0);
    assert!(job(&AtomicBool::new(false), true, false, &mut renders).is_err());
    assert_eq!(renders, 1);
    assert!(job(&AtomicBool::new(false), false, true, &mut renders).is_err());
    assert_eq!(renders, 2);
    assert!(job(&AtomicBool::new(false), false, false, &mut renders).is_ok());
    assert_eq!(renders, 3);
}
