package lasso

// Move the owned output of extract into an immutable document viewer.
// The caller clears it on new selection, source retirement or teardown.
selection_take :: proc(dst, src: ^Selection) {
	if dst == src {return}
	selection_destroy(dst)
	dst^, src^ = src^, {}
}

// Compare expanded byte ranges in the target's own block. Intersecting
// global envelopes would include unrelated paragraphs between hits.
selection_marks :: proc(pick: ^Selection, t: Target) -> bool {
	if t.kind == .Media {
		for id in pick.media {
			if id == t.id {return true}
		}
		return false
	}
	if t.from >= t.to {return false}
	for r in pick.ranges {
		if r.id == t.id && r.from < r.to && t.from < r.to && r.from < t.to {return true}
	}
	return false
}

// An unavailable or rejecting clipboard never consumes the user's selection.
selection_copy :: proc(pick: ^Selection, user: rawptr, write: proc(user: rawptr, text: string) -> bool) -> bool {
	return len(pick.text) > 0 && write != nil && write(user, pick.text)
}
