//! Small, generated PDF fixtures. No font programs or binary PDFs are embedded.

struct PdfWriter {
    objects: Vec<Vec<u8>>,
}

impl PdfWriter {
    fn new() -> Self {
        Self {
            objects: vec![Vec::new(), Vec::new()],
        }
    }

    fn add(&mut self, bytes: impl Into<Vec<u8>>) -> usize {
        self.objects.push(bytes.into());
        self.objects.len()
    }

    fn stream(&mut self, dictionary: &str, data: &[u8]) -> usize {
        let mut object =
            format!("<< {dictionary} /Length {} >>\nstream\n", data.len()).into_bytes();
        object.extend_from_slice(data);
        object.extend_from_slice(b"\nendstream");
        self.add(object)
    }

    fn finish(mut self, pages: &[usize]) -> Vec<u8> {
        self.objects[0] = b"<< /Type /Catalog /Pages 2 0 R >>".to_vec();
        let kids = pages
            .iter()
            .map(|id| format!("{id} 0 R"))
            .collect::<Vec<_>>()
            .join(" ");
        self.objects[1] =
            format!("<< /Type /Pages /Count {} /Kids [{kids}] >>", pages.len()).into_bytes();
        let mut result = b"%PDF-1.4\n%\xE2\xE3\xCF\xD3\n".to_vec();
        let mut offsets = Vec::new();
        for (index, object) in self.objects.iter().enumerate() {
            offsets.push(result.len());
            result.extend_from_slice(format!("{} 0 obj\n", index + 1).as_bytes());
            result.extend_from_slice(object);
            result.extend_from_slice(b"\nendobj\n");
        }
        let xref = result.len();
        result.extend_from_slice(
            format!("xref\n0 {}\n0000000000 65535 f \n", offsets.len() + 1).as_bytes(),
        );
        for offset in offsets {
            result.extend_from_slice(format!("{offset:010} 00000 n \n").as_bytes());
        }
        result.extend_from_slice(
            format!(
                "trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n",
                self.objects.len() + 1
            )
            .as_bytes(),
        );
        result
    }
}

fn english_page(pdf: &mut PdfWriter, rotated: bool) -> usize {
    let font = pdf.add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".to_vec());
    let content = b"BT /F1 16 Tf 60 700 Td (Alpha beta gamma delta epsilon) Tj 0 -24 Td (continues here.) Tj ET\nBT /F1 16 Tf 330 700 Td (Separate column.) Tj ET";
    let stream = pdf.stream("", content);
    let boxes = if rotated {
        "/CropBox [30 40 570 760] /Rotate 90"
    } else {
        ""
    };
    pdf.add(format!("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] {boxes} /Resources << /Font << /F1 {font} 0 R >> >> /Contents {stream} 0 R >>").into_bytes())
}

fn japanese_page(pdf: &mut PdfWriter) -> usize {
    let cmap = b"/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n/CMapName /FixtureUnicode def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n3 beginbfchar\n<0001> <65E5>\n<0002> <672C>\n<0003> <8A9E>\nendbfchar\nendcmap\nCMapName currentdict /CMap defineresource pop\nend end";
    let unicode = pdf.stream("", cmap);
    let descendant = pdf.add(b"<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HeiseiKakuGo-W5 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 0 >> /DW 1000 /W [1 [1000 1000 1000]] >>".to_vec());
    let mapped = pdf.add(format!("<< /Type /Font /Subtype /Type0 /BaseFont /HeiseiKakuGo-W5 /Encoding /Identity-H /DescendantFonts [{descendant} 0 R] /ToUnicode {unicode} 0 R >>").into_bytes());
    let descendant_unmapped = pdf.add(b"<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HeiseiMin-W3 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 0 >> /DW 1000 /W [1 [1000 1000 1000]] >>".to_vec());
    let unmapped = pdf.add(format!("<< /Type /Font /Subtype /Type0 /BaseFont /HeiseiMin-W3 /Encoding /Identity-H /DescendantFonts [{descendant_unmapped} 0 R] >>").into_bytes());
    let stream = pdf.stream(
        "",
        b"BT /F1 24 Tf 60 700 Td <000100020003> Tj ET\nBT /F2 24 Tf 60 650 Td <FFFFFFFFFFFF> Tj ET",
    );
    pdf.add(format!("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << /Font << /F1 {mapped} 0 R /F2 {unmapped} 0 R >> >> /Contents {stream} 0 R >>").into_bytes())
}

fn image_page(pdf: &mut PdfWriter, repeated: bool) -> usize {
    let pixels: Vec<u8> = (0..64)
        .flat_map(|i| {
            if (i / 8 + i % 8) % 2 == 0 {
                [220, 50, 30]
            } else {
                [30, 100, 220]
            }
        })
        .collect();
    let image = pdf.stream("/Type /XObject /Subtype /Image /Width 8 /Height 8 /ColorSpace /DeviceRGB /BitsPerComponent 8", &pixels);
    let form = pdf.stream(&format!("/Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << /XObject << /Im {image} 0 R >> >>"), b"/Im Do");
    let content: &[u8] = if repeated {
        b"q 0 0 600 800 re W n q 120 0 0 160 60 560 cm /Im Do Q q 120 0 0 160 240 560 cm /Fm Do Q q 120 0 0 160 420 560 cm /Fm Do Q Q"
    } else {
        b"q 360 0 0 480 120 160 cm /Im Do Q"
    };
    let stream = pdf.stream("", content);
    pdf.add(format!("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << /XObject << /Im {image} 0 R /Fm {form} 0 R >> >> /Contents {stream} 0 R >>").into_bytes())
}

/// A 600×800 page. Text starts at (0.10, 0.125) from the top, with
/// the second line 0.03 page heights lower and column two at x=0.55.
/// The rotated variant uses CropBox [30,40,570,760] and Rotate 90; its
/// displayed top-left baseline is (660/720, 30/540). The first Helvetica A
/// outline bounds are [60.224,88.512,70.464,100]/[600,800,600,800]
/// unrotated and [660,30.224,671.488,40.464]/[720,540,720,540] rotated.
/// Alpha's combined outline bounds are [60.224,88.512,100.496,103.312]
/// unrotated and [656.688,30.224,671.488,70.496] rotated, normalized
/// by the corresponding dimensions above.
pub fn english_two_column(rotated: bool) -> Vec<u8> {
    let mut pdf = PdfWriter::new();
    let page = english_page(&mut pdf, rotated);
    pdf.finish(&[page])
}

/// A 600×800 page with mapped Japanese glyph origins at x=0.10, y=0.125
/// from the top; the unmapped run starts at x=0.10, y=0.1875.
pub fn japanese_cid() -> Vec<u8> {
    let mut pdf = PdfWriter::new();
    let page = japanese_page(&mut pdf);
    pdf.finish(&[page])
}

/// Three image placements on a 600×800 page, each 0.20×0.20 page units,
/// at top-left (0.10,0.10), (0.40,0.10), and (0.70,0.10).
pub fn repeated_image() -> Vec<u8> {
    let mut pdf = PdfWriter::new();
    let page = image_page(&mut pdf, true);
    pdf.finish(&[page])
}

/// Four pages: English, rotated English, Japanese, and repeated images,
/// followed by a plain image page at (0.20,0.20) with size (0.60,0.60).
pub fn demo_pdf() -> Vec<u8> {
    let mut pdf = PdfWriter::new();
    let pages = [
        english_page(&mut pdf, false),
        english_page(&mut pdf, true),
        japanese_page(&mut pdf),
        image_page(&mut pdf, true),
        image_page(&mut pdf, false),
    ];
    pdf.finish(&pages)
}
