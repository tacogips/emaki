use super::*;

fn verify_rasters(blocks: &[Block], count: usize) {
    let mut found = 0;
    for block in blocks {
        if let BlockKind::Raster { png, width, height } = &block.kind {
            assert!(png.starts_with(b"\x89PNG") && *width > 0 && *height > 0);
            found += 1;
        }
    }
    assert_eq!(
        found,
        count,
        "{:#?}",
        blocks
            .iter()
            .map(|b| (b.text(), matches!(b.kind, BlockKind::Raster { .. })))
            .collect::<Vec<_>>()
    );
}

#[test]
fn djot_structure_anchors_and_styles() {
    let source = "# 日本語\n\n*Strong* _emphasis_ [label](https://example.org).\n\n- item\n- another\n\n![photo](photo.png){width=\"80%\"}";
    let blocks = parse(Format::Djot, source);
    assert_eq!(blocks[0].kind, BlockKind::Heading(1));
    assert_eq!(blocks[0].text(), "日本語");
    assert_eq!(blocks[1].source_line, 2);
    assert!(blocks[1].runs.iter().any(|r| r.bold && r.text == "Strong"));
    assert!(
        blocks[1]
            .runs
            .iter()
            .any(|r| r.italic && r.text == "emphasis")
    );
    assert!(
        blocks[1]
            .runs
            .iter()
            .any(|r| r.link_href.as_deref() == Some("https://example.org"))
    );
    assert_eq!(
        blocks
            .iter()
            .filter(|b| matches!(b.kind, BlockKind::ListItem { .. }))
            .count(),
        2
    );
    assert_eq!(
        blocks[4].kind,
        BlockKind::Image {
            src: "photo.png".into()
        }
    );
    assert_eq!(image_targets(Format::Djot, source), ["photo.png"]);
}

#[test]
fn standalone_typeset_pages() {
    verify_rasters(
        &parse(
            Format::Typst,
            "= Test\n\n$ x^2 $\n\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)",
        ),
        1,
    );
    verify_rasters(
        &parse(
            Format::Latex,
            r"\documentclass{article}
\begin{document}
\section{Orbit}
A \textbf{command} and \emph{environment}.
\subsection{Gravity}
The acceleration is $a = v^2/r$.
\[F = G\frac{m_1 m_2}{r^2}\]
\end{document}",
        ),
        1,
    );
}

#[test]
fn rejected_inputs_remain_visible() {
    for source in [
        r#"#read("private.txt")"#,
        r#"#import "@preview/example:1.0.0""#,
        "#while true {}",
        r#"#eval("1+1")"#,
        "#rect(",
    ] {
        let result = parse(Format::Typst, source);
        assert_eq!(result[0].kind, BlockKind::Code);
        assert_eq!(result[0].text(), source);
    }
    assert_eq!(
        parse(Format::Latex, r"\newcommand{\foo}{\foo}")[0].kind,
        BlockKind::Code
    );
    let result = parse(Format::Djot, "::: typst\n#rect(\n:::\n\nAfter\n");
    assert_eq!(result[0].kind, BlockKind::Code);
    assert_eq!(result[1].text(), "After");
}
#[test]
fn djot_embeds_and_literal_code() {
    let source = r#"The acceleration is $`a = v^2/r`.

$$`F = G\frac{m_1 m_2}{r^2}`

::: typst-math
T = 2 pi sqrt(r^3 / (G M))
:::

::: typst
#rect(width: 68pt, height: 18pt, fill: blue)
#circle(radius: 12pt, fill: orange)
:::

::: latex
\frac{1}{2} m v^2
:::

```text
::: typst
#circle(radius: 100pt)
:::
```
"#;
    let blocks = parse_with_inline_math(Format::Djot, source, |_| "formula".into());
    assert_eq!(blocks[0].text(), "The acceleration is formula.");
    verify_rasters(&blocks, 4);
    assert!(
        blocks
            .iter()
            .any(|b| b.kind == BlockKind::Code && b.text().contains("100pt"))
    );
    verify_rasters(&parse(Format::Djot, source), 5);
}

#[test]
fn fenced_math_has_compact_dimensions_and_unclosed_source_is_visible() {
    let source = "\x60\x60\x60typst-math\nx^2\n\x60\x60\x60\n\n::: latex\n\\frac{1}{";
    let blocks = parse(Format::Djot, source);
    assert!(matches!(
        blocks[0].kind,
        BlockKind::Raster { width: 1..=300, .. }
    ));
    assert!(blocks[1].text().contains(r"\frac{1}{"));
}

#[test]
fn images_without_alt_remain_visible() {
    let blocks = parse(Format::Djot, "![](photo.png)");
    assert_eq!(
        blocks[0].kind,
        BlockKind::Image {
            src: "photo.png".into()
        }
    );
}

#[test]
fn explicit_page_break_is_preserved() {
    verify_rasters(&parse(Format::Typst, "= First\n#pagebreak()\n= Second"), 2);
}

#[test]
fn asset_discovery_skips_typeset_and_literal_content() {
    let source =
        "::: typst\n![example](hidden.png)\n:::\n\n```text\n![](sample.png)\n```\n\n![](real.png)";
    assert_eq!(image_targets(Format::Djot, source), ["real.png"]);
    assert!(image_targets(Format::Typst, source).is_empty());
}

#[test]
fn embedded_drawing_uses_intrinsic_size_for_absolute_shapes() {
    let blocks = parse(
        Format::Djot,
        "::: typst\n#rect(width: 68pt, height: 18pt, fill: blue)\n#circle(radius: 12pt, fill: orange)\n:::\n",
    );
    assert!(matches!(
        blocks[0].kind,
        BlockKind::Raster { width: 192, .. }
    ));
    let relative = parse(
        Format::Djot,
        "::: typst\n#rect(width: 50%, height: 18pt, fill: blue)\n:::\n",
    );
    assert!(matches!(
        relative[0].kind,
        BlockKind::Raster { width: 960, .. }
    ));
}
