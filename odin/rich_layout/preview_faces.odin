#+build darwin
package rich_layout

// A preview plan gives each drawn face an index in order of first use. Native
// layout caches and retained edit lines can register faces in different orders.
// lifetime: stage owns the face names and all glyph data until publication.
@(private)
order_preview_faces :: proc(stage: ^Plan_Data, a: A) -> bool {
	count := len(stage.faces)
	if count == 0 || (count == 1 && len(stage.glyphs) > 0) {return true}

	// Index zero is reserved here for faces absent from the published drawing.
	index, index_err := make([]int, count, a)
	if index_err != nil {return false}
	defer delete(index, a)
	used := 0
	for glyph in stage.glyphs {
		if index[glyph.face] == 0 {
			used += 1
			index[glyph.face] = used
			if used == count {break}
		}
	}

	faces, faces_err := make([dynamic]Face, used, used, a)
	if faces_err != nil {return false}
	defer delete(faces)
	details, details_err := make([dynamic]Face_Detail, used, used, a)
	if details_err != nil {return false}
	defer delete(details)
	ascents, ascents_err := make([dynamic]f64, used, used, a)
	if ascents_err != nil {return false}
	defer delete(ascents)

	for &glyph in stage.glyphs {glyph.face = uint(index[glyph.face] - 1)}
	for &glyph in stage.measures.row_glyphs {glyph.face = u32(index[glyph.face] - 1)}
	for target, old in index {
		if target != 0 {
			faces[target - 1] = stage.faces[old]
			details[target - 1] = stage.details[old]
			ascents[target - 1] = stage.face_ascents[old]
		} else if name := stage.faces[old].postscript_name; name != "" {
			delete(name, a)
		}
	}
	delete(stage.faces)
	delete(stage.details)
	delete(stage.face_ascents)
	stage.faces, stage.details, stage.face_ascents = faces, details, ascents
	faces, details, ascents = {}, {}, {}
	return true
}
