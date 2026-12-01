//! Extract selectable text and image placements in oriented page coordinates.
use emaki_page_core::{ImageRegion, NormRect, TextBlock, TextLayer, WordBox};
use hayro::hayro_syntax::Pdf;
use hayro::kurbo::{BezPath, Point, Rect, Shape, Vec2};
use hayro_interpret::font::{Glyph, GlyphRun};
use hayro_interpret::hayro_cmap::BfString;
use hayro_interpret::util::TransformExt;
use hayro_interpret::{
    BlendMode, ClipPath, Context, Device, DrawMode, DrawProps, Image, ImageDrawProps,
    InterpreterCache, InterpreterSettings, SoftMask, interpret_page,
};
use std::sync::Arc;

struct CharBox {
    text: String,
    rect: Rect,
    x0: f64,
    x1: f64,
    baseline: f64,
    height: f64,
}
#[derive(Default)]
struct Collector {
    chars: Vec<CharBox>,
    images: Vec<Rect>,
    clips: Vec<Rect>,
}
impl Device<'_> for Collector {
    fn draw_path(&mut self, _: &BezPath, _: DrawProps<'_>, _: &DrawMode) {}
    fn push_clip_path(&mut self, clip: &ClipPath) {
        self.clips.push(clip.path.bounding_box());
    }
    fn pop_clip(&mut self) {
        self.clips.pop();
    }
    fn push_transparency_group(&mut self, _: f32, _: Option<SoftMask<'_>>, _: BlendMode) {}
    fn pop_transparency_group(&mut self) {}
    fn draw_glyph_run(&mut self, run: &GlyphRun<'_, '_>, props: DrawProps<'_>, _: &DrawMode) {
        for glyph in run.glyphs() {
            let Some(unicode) = glyph.as_unicode() else {
                continue;
            };
            let text = match unicode {
                BfString::Char(c) => c.to_string(),
                BfString::String(s) => s,
            };
            let advance = match &**glyph {
                Glyph::Outline(g) => g.advance_width(),
                Glyph::Type3(g) => g.advance_width(),
            }
            .unwrap_or(500.0) as f64;
            let transform = props.transform * glyph.transform();
            let origin = transform * Point::ZERO;
            let xvec = transform * Point::new(1000.0, 0.0) - origin;
            let yvec = transform * Point::new(0.0, -1000.0) - origin;
            let xlen = xvec.hypot();
            let ylen = yvec.hypot();
            if xlen <= 0.0 || ylen <= 0.0 {
                continue;
            }
            let xaxis = xvec / xlen;
            let yaxis = yvec / ylen;
            let loc = Vec2::new(origin.x, origin.y);
            let x0 = loc.dot(xaxis);
            let x1 = x0 + advance * xlen / 1000.0;
            let rect =
                transform.transform_rect_bbox(Rect::new(0.0, -200.0, advance.max(1.0), 800.0));
            self.chars.push(CharBox {
                text,
                rect,
                x0,
                x1,
                baseline: loc.dot(yaxis),
                height: ylen,
            });
        }
    }
    fn draw_image(&mut self, image: Image<'_, '_>, props: ImageDrawProps<'_>) {
        let mut rect = props.transform.transform_rect_bbox(Rect::new(
            0.0,
            0.0,
            f64::from(image.width()),
            f64::from(image.height()),
        ));
        for clip in &self.clips {
            rect = rect.intersect(*clip);
        }
        if rect.width() > 0.0 && rect.height() > 0.0 {
            self.images.push(rect);
        }
    }
}

struct Word {
    text: String,
    rect: Rect,
}
struct Line {
    words: Vec<Word>,
    x0: f64,
    x1: f64,
    baseline: f64,
    height: f64,
}
struct Block {
    lines: Vec<Line>,
    x0: f64,
    x1: f64,
}
fn cjk(c: char) -> bool {
    matches!(c as u32, 0x3400..=0x9fff | 0xf900..=0xfaff | 0x3040..=0x30ff | 0xff00..=0xffef | 0x20000..=0x3134f)
}
fn norm(rect: Rect, width: f64, height: f64) -> Option<NormRect> {
    let vals = [
        (rect.x0 / width).clamp(0.0, 1.0),
        (rect.y0 / height).clamp(0.0, 1.0),
        (rect.x1 / width).clamp(0.0, 1.0),
        (rect.y1 / height).clamp(0.0, 1.0),
    ];
    NormRect::from_unit(vals).ok().filter(|r| r.is_pos_area())
}
fn segment(chars: Vec<CharBox>, width: f64, height: f64) -> Option<Arc<TextLayer>> {
    let mut lines: Vec<Line> = Vec::new();
    let mut pending_space = false;
    let mut previous_end = 0.0;
    for ch in chars {
        if ch.text.chars().all(char::is_whitespace) {
            pending_space = true;
            continue;
        }
        let same_line = lines.last().is_some_and(|line| {
            (ch.baseline - line.baseline).abs() <= 0.3 * line.height.max(ch.height)
                && ch.x0 >= previous_end - ch.height
        });
        if !same_line {
            lines.push(Line {
                words: Vec::new(),
                x0: ch.x0,
                x1: ch.x1,
                baseline: ch.baseline,
                height: ch.height,
            });
            pending_space = false;
        }
        let line = lines.last_mut().expect("line was inserted");
        let new_word =
            line.words.is_empty() || pending_space || ch.x0 - previous_end > 0.3 * ch.height;
        if new_word {
            line.words.push(Word {
                text: ch.text,
                rect: ch.rect,
            });
        } else if let Some(word) = line.words.last_mut() {
            word.text.push_str(&ch.text);
            word.rect = word.rect.union(ch.rect);
        }
        line.x0 = line.x0.min(ch.x0);
        line.x1 = line.x1.max(ch.x1);
        line.height = line.height.max(ch.height);
        previous_end = ch.x1;
        pending_space = false;
    }
    let mut blocks: Vec<Block> = Vec::new();
    for line in lines {
        let continues = blocks.last().is_some_and(|block| {
            let prev = block.lines.last().expect("nonempty block");
            let step = line.baseline - prev.baseline;
            let h = line.height.max(prev.height);
            let overlap = (line.x1.min(block.x1) - line.x0.max(block.x0)).max(0.0);
            step >= 0.5 * h
                && step <= 1.6 * h
                && overlap >= 0.5 * (line.x1 - line.x0).min(block.x1 - block.x0)
        });
        if !continues {
            blocks.push(Block {
                lines: Vec::new(),
                x0: line.x0,
                x1: line.x1,
            });
        }
        let block = blocks.last_mut().expect("block was inserted");
        block.x0 = block.x0.min(line.x0);
        block.x1 = block.x1.max(line.x1);
        block.lines.push(line);
    }
    let mut result = TextLayer::default();
    for block in blocks {
        let mut text = String::new();
        let mut words = Vec::new();
        for line in block.lines {
            for (word_index, word) in line.words.into_iter().enumerate() {
                if !text.is_empty()
                    && (word_index > 0
                        || !text
                            .chars()
                            .last()
                            .zip(word.text.chars().next())
                            .is_some_and(|(a, b)| cjk(a) && cjk(b)))
                {
                    text.push(' ');
                }
                let start = text.len();
                text.push_str(&word.text);
                if let Some(rect) = norm(word.rect, width, height) {
                    words.push(WordBox {
                        range: start..text.len(),
                        rect,
                    });
                }
            }
        }
        if !words.is_empty() {
            result.blocks.push(TextBlock {
                id: result.blocks.len() as u32,
                text,
                words,
            });
        }
    }
    result.validate();
    (!result.blocks.is_empty()).then(|| Arc::new(result))
}

pub(crate) fn extract_page(pdf: &Pdf, page: usize) -> (Option<Arc<TextLayer>>, Arc<[ImageRegion]>) {
    let Some(page) = pdf.pages().get(page) else {
        return (None, Arc::from([]));
    };
    let (w, h) = page.render_dimensions();
    let cache = InterpreterCache::new();
    let mut context = Context::new(
        page.initial_transform(true).to_kurbo(),
        Rect::new(0.0, 0.0, f64::from(w), f64::from(h)),
        &cache,
        pdf.xref(),
        InterpreterSettings::default(),
    );
    let mut device = Collector::default();
    interpret_page(page, &mut context, &mut device);
    let images: Arc<[ImageRegion]> = device
        .images
        .into_iter()
        .filter_map(|r| norm(r, f64::from(w), f64::from(h)))
        .enumerate()
        .map(|(id, rect)| ImageRegion {
            id: id as u32,
            rect,
        })
        .collect();
    (segment(device.chars, f64::from(w), f64::from(h)), images)
}
