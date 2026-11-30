pub mod deck;
pub mod ocr;
pub use deck::{DeckError, ImagePageSource};
pub use ocr::{
    OcrBlock, OcrError, OcrPageLayer, OcrWord, parse_ocr_sidecar, serialize_ocr_sidecar,
};
