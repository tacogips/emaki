use emaki_core::decor::{Mark, MarkStyle, combine_opacity};
use emaki_core::doc::{Document, Edit};
use emaki_core::hop::{HopKind, HopSession, HopStep};

fn scalar_offset(s: &str, byte: usize) -> usize {
    s[..byte].chars().count()
}

#[test]
fn decor() {
    let text = "a漢😀bc\u{fffc}de";
    let offsets: Vec<_> = text
        .char_indices()
        .map(|(i, _)| i)
        .chain([text.len()])
        .collect();
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..240 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let n = offsets.len();
        let a = seed as usize % n;
        let b = (seed >> 8) as usize % n;
        let f = a.min(b);
        let t = a.max(b);
        let a = (seed >> 16) as usize % n;
        let b = (seed >> 24) as usize % n;
        let (mf, mt) = (a.min(b), a.max(b));
        let keep = i % 2 == 0;
        let alpha = ((seed >> 32) % 5) as usize * 250;
        let beta = ((seed >> 40) % 5) as usize * 250;
        let edit = Edit::new(offsets[f], offsets[t], "漢");
        let mut doc = Document::new(text);
        assert!(doc.apply_edit(&edit));
        let mark = Mark::new(
            offsets[mf],
            offsets[mt],
            MarkStyle {
                min_width: keep.then_some(1.0),
                ..Default::default()
            },
        );
        let mapped = mark.map_through(&edit);
        let opacity = (combine_opacity(alpha as f32 / 1000.0, beta as f32 / 1000.0) * 1000.0)
            .floor() as usize;
        let expected = match mapped {
            Some(m) => format!(
                "1 {} {} {opacity}",
                scalar_offset(doc.as_str(), m.from),
                scalar_offset(doc.as_str(), m.to)
            ),
            None => format!("0 {opacity}"),
        };
        cases.push((
            format!("{f} {t} {mf} {mt} {} {alpha} {beta}", usize::from(keep)),
            expected,
        ));
    }
    super::compare("decor", &cases);
}

fn encode_step(step: HopStep, doc: &str) -> String {
    match step {
        HopStep::Cancel => "2".into(),
        HopStep::Jump(pos) => format!("1 {}", scalar_offset(doc, pos)),
        HopStep::Pending(labels) => {
            let mut out = vec!["0".to_string(), labels.len().to_string()];
            for label in labels {
                out.push(scalar_offset(doc, label.pos).to_string());
                out.push(label.label.chars().count().to_string());
                out.extend(label.label.chars().map(|c| u32::from(c).to_string()));
            }
            out.join(" ")
        }
    }
}

#[test]
fn hop() {
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..240 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let doc_text = format!("漢 {}", vec!["word"; 3 + seed as usize % 35].join(" "));
        let doc = Document::new(&doc_text);
        let mut hop = HopSession::new();
        let initial = hop.start(&doc, 0, doc.line_count(), 0, HopKind::Word, None);
        let HopStep::Pending(labels) = initial else {
            panic!("expected multiple targets")
        };
        let label = &labels[(seed >> 8) as usize % labels.len()].label;
        let keys: String = match i % 4 {
            0 => String::new(),
            1 => label.chars().take(1).collect(),
            2 => label.clone(),
            _ => "!".into(),
        };
        let mut input = vec![labels.len().to_string()];
        for item in &labels {
            input.push(scalar_offset(&doc_text, item.pos).to_string());
            input.push(item.label.chars().count().to_string());
            input.extend(item.label.chars().map(|c| u32::from(c).to_string()));
        }
        input.push(keys.chars().count().to_string());
        input.extend(keys.chars().map(|c| u32::from(c).to_string()));
        let mut step = HopStep::Pending(labels);
        for key in keys.chars() {
            step = hop.feed_char(key);
            if !matches!(step, HopStep::Pending(_)) {
                break;
            }
        }
        cases.push((input.join(" "), encode_step(step, &doc_text)));
    }
    super::compare("hop", &cases);
}
