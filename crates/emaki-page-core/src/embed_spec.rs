use crate::NormRect;
use std::ops::Range;
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PdfEmbedSpec {
    Page {
        src: String,
        page: u32,
        crop: Option<NormRect>,
    },
    Book {
        src: String,
        pages: PageSel,
        view: EmbedView,
    },
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PageSel {
    All,
    Range(u32, u32),
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EmbedView {
    Reader,
    Catalog,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SpecError {
    Invalid,
    OutOfRange,
}
impl PdfEmbedSpec {
    pub fn parse(kind: &str, payload: &str) -> Result<Self, SpecError> {
        let (src, frag) = match payload.split_once('#') {
            Some((s, f)) => (s, Some(f)),
            None => (payload, None),
        };
        if src.is_empty() {
            return Err(SpecError::Invalid);
        }
        let mut page = None;
        let mut crop = None;
        let mut pages = None;
        let mut view = None;
        if let Some(frag) = frag {
            if frag.is_empty() {
                return Err(SpecError::Invalid);
            }
            for part in frag.split('&') {
                let (k, v) = part.split_once('=').ok_or(SpecError::Invalid)?;
                if v.is_empty() {
                    return Err(SpecError::Invalid);
                }
                match k {
                    "page" if page.is_none() => {
                        let n = v.parse::<u32>().map_err(|_| SpecError::Invalid)?;
                        if n == 0 {
                            return Err(SpecError::Invalid);
                        }
                        page = Some(n);
                    }
                    "crop" if crop.is_none() => {
                        let values: Vec<f64> = v
                            .split(',')
                            .map(str::parse)
                            .collect::<Result<_, _>>()
                            .map_err(|_| SpecError::Invalid)?;
                        let vals: [f64; 4] = values.try_into().map_err(|_| SpecError::Invalid)?;
                        if vals[0] >= vals[2] || vals[1] >= vals[3] {
                            return Err(SpecError::Invalid);
                        }
                        let r = NormRect::from_unit(vals).map_err(|_| SpecError::Invalid)?;
                        if !r.is_pos_area() {
                            return Err(SpecError::Invalid);
                        }
                        crop = Some(r);
                    }
                    "pages" if pages.is_none() => {
                        pages = Some(if v == "all" {
                            PageSel::All
                        } else {
                            let (a, b) = v.split_once('-').ok_or(SpecError::Invalid)?;
                            let a = a.parse::<u32>().map_err(|_| SpecError::Invalid)?;
                            let b = b.parse::<u32>().map_err(|_| SpecError::Invalid)?;
                            if a == 0 || a > b {
                                return Err(SpecError::Invalid);
                            }
                            PageSel::Range(a, b)
                        });
                    }
                    "view" if view.is_none() => {
                        view = Some(match v {
                            "reader" => EmbedView::Reader,
                            "catalog" => EmbedView::Catalog,
                            _ => return Err(SpecError::Invalid),
                        });
                    }
                    _ => return Err(SpecError::Invalid),
                }
            }
        }
        match kind {
            "pdf-page" if page.is_some() && pages.is_none() && view.is_none() => Ok(Self::Page {
                src: src.into(),
                page: page.ok_or(SpecError::Invalid)?,
                crop,
            }),
            "pdf-book"
                if page.is_none() && crop.is_none() && (frag.is_none() || pages.is_some()) =>
            {
                Ok(Self::Book {
                    src: src.into(),
                    pages: pages.unwrap_or(PageSel::All),
                    view: view.unwrap_or(EmbedView::Reader),
                })
            }
            _ => Err(SpecError::Invalid),
        }
    }
    pub fn resolve(&self, count: u32) -> Result<Range<u32>, SpecError> {
        let (a, b) = match self {
            Self::Page { page, .. } => (*page, *page),
            Self::Book {
                pages: PageSel::All,
                ..
            } => return Ok(0..count),
            Self::Book {
                pages: PageSel::Range(a, b),
                ..
            } => (*a, *b),
        };
        if a == 0 || a > b || b > count {
            Err(SpecError::OutOfRange)
        } else {
            Ok(a - 1..b)
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parsing_and_resolving() {
        assert!(matches!(
            PdfEmbedSpec::parse("pdf-page", "a.pdf#page=3&crop=0.1,0.1,0.5,0.5"),
            Ok(PdfEmbedSpec::Page { crop: Some(_), .. })
        ));
        assert_eq!(
            PdfEmbedSpec::parse("pdf-book", "a.pdf").unwrap(),
            PdfEmbedSpec::Book {
                src: "a.pdf".into(),
                pages: PageSel::All,
                view: EmbedView::Reader
            }
        );
        assert_eq!(
            PdfEmbedSpec::parse("pdf-book", "a.pdf#pages=2-3&view=catalog")
                .unwrap()
                .resolve(5),
            Ok(1..3)
        );
        assert_eq!(
            PdfEmbedSpec::parse("pdf-page", "a.pdf#page=6")
                .unwrap()
                .resolve(5),
            Err(SpecError::OutOfRange)
        );
        for s in [
            "a.pdf#page=0",
            "a.pdf#page=1&page=2",
            "a.pdf#page=1&crop=-0.2,0.1,0.5,0.8",
            "a.pdf#page=1&crop=0.5,0.1,0.5,0.8",
            "a.pdf#page=1&crop=0,0,1.5,1",
            "a.pdf#page=1&crop=nan,0,1,1",
        ] {
            assert!(PdfEmbedSpec::parse("pdf-page", s).is_err(), "{s}");
        }
        for s in ["a.pdf#", "a.pdf#pages=", "a.pdf#pages=3-1", "a.pdf#foo=1"] {
            assert!(PdfEmbedSpec::parse("pdf-book", s).is_err(), "{s}");
        }
    }
}
