use emaki_page_core::{NormRect, TextBlock, TextLayer, WordBox};
use serde::Deserialize;
#[derive(Clone, Debug, PartialEq)]
pub struct OcrPageLayer {
    pub page_width: u32,
    pub page_height: u32,
    pub language: Option<String>,
    pub blocks: Vec<OcrBlock>,
}
#[derive(Clone, Debug, PartialEq)]
pub struct OcrBlock {
    pub text: String,
    pub words: Vec<OcrWord>,
}
#[derive(Clone, Debug, PartialEq)]
pub struct OcrWord {
    pub text: String,
    pub rect: NormRect,
    pub confidence: Option<f32>,
}
#[derive(Debug)]
pub struct OcrError(pub String);
impl std::fmt::Display for OcrError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for OcrError {}
#[derive(Deserialize)]
struct Page {
    version: u32,
    page_width: u32,
    page_height: u32,
    language: Option<String>,
    blocks: Vec<Block>,
}
#[derive(Deserialize)]
struct Block {
    text: String,
    words: Vec<Word>,
}
#[derive(Deserialize)]
struct Word {
    text: String,
    rect: [f64; 4],
    confidence: Option<f64>,
}
pub fn parse_ocr_sidecar(input: &str) -> Result<OcrPageLayer, OcrError> {
    let p: Page = serde_json::from_str(input).map_err(|e| OcrError(e.to_string()))?;
    if p.version != 1 {
        return Err(OcrError("unsupported version".into()));
    }
    let blocks = p
        .blocks
        .into_iter()
        .map(|b| {
            let words = b
                .words
                .into_iter()
                .map(|w| {
                    if w.confidence
                        .is_some_and(|c| !c.is_finite() || !(0.0..=1.0).contains(&c))
                    {
                        return Err(OcrError("invalid confidence".into()));
                    }
                    Ok(OcrWord {
                        text: w.text,
                        rect: NormRect::from_unit(w.rect)
                            .map_err(|_| OcrError("invalid rectangle".into()))?,
                        confidence: w.confidence.map(|c| c as f32),
                    })
                })
                .collect::<Result<Vec<_>, _>>()?;
            Ok(OcrBlock {
                text: b.text,
                words,
            })
        })
        .collect::<Result<Vec<_>, OcrError>>()?;
    Ok(OcrPageLayer {
        page_width: p.page_width,
        page_height: p.page_height,
        language: p.language,
        blocks,
    })
}
pub fn serialize_ocr_sidecar(p: &OcrPageLayer) -> String {
    let blocks = p
        .blocks
        .iter()
        .map(|b| {
            let words = b
                .words
                .iter()
                .map(|w| {
                    let r = w.rect;
                    format!(
                        r#"{{"text":{},"rect":[{},{},{},{}],"confidence":{}}}"#,
                        serde_json::to_string(&w.text).unwrap(),
                        NormRect::to_unit_string(r.x0),
                        NormRect::to_unit_string(r.y0),
                        NormRect::to_unit_string(r.x1),
                        NormRect::to_unit_string(r.y1),
                        serde_json::to_string(&w.confidence).unwrap()
                    )
                })
                .collect::<Vec<_>>()
                .join(",");
            format!(
                r#"{{"text":{},"words":[{}]}}"#,
                serde_json::to_string(&b.text).unwrap(),
                words
            )
        })
        .collect::<Vec<_>>()
        .join(",");
    format!(
        r#"{{"version":1,"page_width":{},"page_height":{},"language":{},"blocks":[{}]}}"#,
        p.page_width,
        p.page_height,
        serde_json::to_string(&p.language).unwrap(),
        blocks
    )
}
impl OcrPageLayer {
    pub fn to_text_layer(&self) -> TextLayer {
        let blocks = self
            .blocks
            .iter()
            .enumerate()
            .map(|(id, b)| {
                let mut cursor = 0;
                let words = b
                    .words
                    .iter()
                    .map(|w| {
                        let range = if let Some(offset) = b.text[cursor..].find(&w.text) {
                            let start = cursor + offset;
                            cursor = start + w.text.len();
                            start..cursor
                        } else {
                            cursor..cursor
                        };
                        WordBox {
                            range,
                            rect: w.rect,
                        }
                    })
                    .collect();
                TextBlock {
                    id: id as u32,
                    text: b.text.clone(),
                    words,
                }
            })
            .collect();
        let mut layer = TextLayer { blocks };
        layer.validate();
        layer
    }
}
