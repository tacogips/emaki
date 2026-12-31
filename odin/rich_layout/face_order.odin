#+build darwin
package rich_layout

// A published plan gives each drawn face an index in order of first use. Native
// layout caches and retained edit lines can register faces in different orders.
// lifetime: stage owns the face names and all glyph data until publication.
@(private)
order_plan_faces :: proc(stage: ^Plan_Data, a: A) -> bool {
	count := len(stage.faces)
	if count == 0 || (count == 1 && len(stage.glyphs) > 0) {return true}

	// CoreText can supply distinct CTFonts with the same published face.
	// Intern the published values as well, using the same equality as an edit.
	Index :: struct {representative, target: int}
	index, index_err := make([]Index, count, a)
	if index_err != nil {return false}
	defer delete(index, a)
	Key :: struct {
		face: Face,
		detail: Face_Detail,
		ascent: f64,
	}
	known, known_err := make(map[Key]int, count, a)
	if known_err != nil {return false}
	defer delete(known)
	for face, i in stage.faces {
		key := Key{face, stage.details[i], stage.face_ascents[i]}
		_, representative, added, err := map_entry(&known, key)
		if err != nil {return false}
		if added {representative^ = i}
		index[i].representative = representative^
	}
	unique := len(known)

	// Index zero is reserved for faces absent from the published drawing.
	used := 0
	ordered := true
	for glyph in stage.glyphs {
		id := index[glyph.face].representative
		if index[id].target == 0 {
			used += 1
			index[id].target = used
			ordered &= id == used - 1
			if used == unique {break}
		}
	}
	if ordered && used == count {return true}

	faces, faces_err := make([dynamic]Face, used, used, a)
	if faces_err != nil {return false}
	defer delete(faces)
	details, details_err := make([dynamic]Face_Detail, used, used, a)
	if details_err != nil {return false}
	defer delete(details)
	ascents, ascents_err := make([dynamic]f64, used, used, a)
	if ascents_err != nil {return false}
	defer delete(ascents)

	for &glyph in stage.glyphs {glyph.face = uint(index[index[glyph.face].representative].target - 1)}
	for &glyph in stage.measures.row_glyphs {glyph.face = u32(index[index[glyph.face].representative].target - 1)}
	for entry, old in index {
		if target := entry.target; target != 0 {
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
