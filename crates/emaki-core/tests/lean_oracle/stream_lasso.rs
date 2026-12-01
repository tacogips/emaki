use super::compare;
use emaki_core::doc::{Edit, Selection};
use emaki_core::lasso::{
    HitBox, LassoTarget, SurfacePt, TargetKind, expand_block_hit, extract_media_ids,
    filter_hits_with,
};
use emaki_core::stream::{StreamRole, StreamState};
use emaki_core::vim::VimMode;

#[test]
fn stream() {
    let alphabet = ['a', '漢', '😀', '\u{fffc}'];
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..240 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let ch = alphabet[seed as usize % alphabet.len()];
        let chunk = alphabet[(seed >> 8) as usize % alphabet.len()];
        let finish = (seed >> 16) % 2;
        let nav = (seed >> 24) % 5;
        let empty = usize::from(i % 7 == 0);
        let mut state = StreamState::default();
        state.submit_composer();
        if empty == 0 {
            let text = ch.to_string();
            state.edit_composer(&Edit::new(0, 0, &text), Selection::cursor(text.len()));
        }
        state.submit_composer();
        let id = state.start_stream();
        state.append_stream_by_id(id, &chunk.to_string());
        if finish != 0 {
            state.finish_stream_by_id(id);
        }
        state.append_stream_by_id(id, &ch.to_string());
        state.append_stream_by_id(999, "x");
        state.navigate_history(nav as usize);
        let mut result = vec![state.next_id.to_string(), state.entries.len().to_string()];
        for entry in &state.entries {
            result.extend([
                entry.id.to_string(),
                match entry.role {
                    StreamRole::System => 0,
                    StreamRole::User => 1,
                    StreamRole::Assistant => 2,
                }
                .to_string(),
                usize::from(entry.streaming).to_string(),
                entry.content.chars().count().to_string(),
            ]);
            result.extend(entry.content.chars().map(|c| u32::from(c).to_string()));
        }
        result.extend([
            state.composer.chars().count().to_string(),
            state.selection.anchor.to_string(),
            state.selection.head.to_string(),
            state.nav_index.map_or(0, |n| n + 1).to_string(),
            usize::from(state.vim_mode == VimMode::Normal).to_string(),
        ]);
        cases.push((
            format!(
                "{} {} {finish} {nav} {empty}",
                u32::from(ch),
                u32::from(chunk)
            ),
            result.join(" "),
        ));
    }
    compare("stream", &cases);
}

#[test]
fn lasso() {
    let text = "猫。 a!😀";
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
        let mask = seed as usize % 16;
        let n = i % 5;
        let poly = vec![SurfacePt { x: 0, y: 0 }; n];
        let targets: Vec<_> = (0..4)
            .map(|j| LassoTarget {
                hit_box: HitBox {
                    x0: j,
                    y0: 0,
                    x1: j,
                    y1: 0,
                },
                kind: if j % 2 == 0 {
                    TargetKind::MediaElement { id: j as u64 + 10 }
                } else {
                    TargetKind::TextSpan {
                        block_id: j as u64,
                        from: 0,
                        to: 1,
                    }
                },
            })
            .collect();
        let hits = filter_hits_with(&poly, &targets, |_, b| mask & (1 << b.x0) != 0);
        let ids = extract_media_ids(&hits);
        let a = (seed >> 8) as usize % offsets.len();
        let b = (seed >> 16) as usize % offsets.len();
        let (from, to) = (a.min(b), a.max(b));
        let (start, end) = expand_block_hit(text, offsets[from], offsets[to]);
        let mut output = vec![hits.len().to_string(), ids.len().to_string()];
        output.extend(ids.iter().map(ToString::to_string));
        output.push(text[..start].chars().count().to_string());
        output.push(text[..end].chars().count().to_string());
        cases.push((format!("{n} {mask} {from} {to}"), output.join(" ")));
    }
    compare("lasso", &cases);
}
