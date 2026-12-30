package editor_video_decisions

// Candidates have already been validated and ordered by the caller. The
// result indexes that input, so it remains valid only while the input does.
// Duplicate IDs invalidate the entire snapshot, including candidates beyond
// the capacity limit. No resource or identity is acquired by this decision.
Candidate :: struct {
	id: u64,
	supported, pixel_visible: bool,
}

Selection :: struct {
	indices: [MAX_RESIDENTS]int,
	count: int,
}

select_candidates :: proc(candidates: []Candidate) -> (selection: Selection, ok: bool) {
	for candidate, i in candidates {
		for prior in candidates[:i] {
			if candidate.id == prior.id {return {}, false}
		}
		if candidate.supported && candidate.pixel_visible && selection.count < len(selection.indices) {
			selection.indices[selection.count] = i
			selection.count += 1
		}
	}
	return selection, true
}
