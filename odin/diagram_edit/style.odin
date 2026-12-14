// style.odin: DiagramDoc::default_scene_id and the full DiagramDoc::resolve_style
// (VisualStyle::overlay) from model.rs.
//
// resolve_style starts from the optional shape defaults, follows `extends` from the named class
// through the FIRST style class carrying each id until the link is absent, missing or an id
// repeats (an imported cycle ends the walk, it is never an error here), then overlays the
// chain from the root ancestor down to the class and finally the inline style. Every present
// property replaces the earlier one (an explicit zero or empty value is present); `extra` maps
// merge by key with the later layer winning, keeping strictly ascending key order. There is no
// depth cap: visited classes are tracked per style index, so the walk is bounded by
// len(styles).
package emaki_diagram_edit

import "core:mem"

// First scene id, or "main" for a document without scenes. Borrowed from the document.
doc_default_scene_id :: proc(d: ^Doc) -> string {
	if len(d.scenes) > 0 {return d.scenes[0].id}
	return "main"
}

// The resolved style owns every byte in `region` (strings, dash arrays, opaque values and the
// merged extra map), so it survives later edits and session_destroy while its allocator lives.
// Keep it at one address between doc_resolve_style and style_result_destroy.
Style_Result :: struct {
	region: Region,
	ok:     bool, // false only when an allocation failed; `style` is then zero
	style:  Visual_Style,
}

style_result_destroy :: proc(r: ^Style_Result) {
	region_free(&r.region)
	r^ = Style_Result{}
}

// Union of two strictly ascending maps; `b` wins on equal keys. Borrows keys and values.
@(private = "file")
extra_overlay :: proc(a, b: []Extra_Entry, alloc: mem.Allocator) -> ([]Extra_Entry, bool) {
	if len(b) == 0 {return a, true}
	if len(a) == 0 {return b, true}
	out, err := make([]Extra_Entry, len(a) + len(b), alloc)
	if err != nil {return nil, false}
	i, j, n := 0, 0, 0
	for i < len(a) || j < len(b) {
		switch {
		case j == len(b) || (i < len(a) && a[i].key < b[j].key):
			out[n] = a[i]
			i += 1
		case i == len(a) || b[j].key < a[i].key:
			out[n] = b[j]
			j += 1
		case:
			out[n] = b[j]
			i += 1
			j += 1
		}
		n += 1
	}
	return out[:n], true
}

// VisualStyle::overlay on borrowed values: every present field of `o` replaces `r`'s.
@(private = "file")
overlay_style :: proc(r: ^Visual_Style, o: Visual_Style, alloc: mem.Allocator) -> bool {
	if o.fill != nil {r.fill = o.fill}
	if o.stroke != nil {r.stroke = o.stroke}
	if o.stroke_width != nil {r.stroke_width = o.stroke_width}
	if o.stroke_cap != nil {r.stroke_cap = o.stroke_cap}
	if o.stroke_join != nil {r.stroke_join = o.stroke_join}
	if o.stroke_miter_limit != nil {r.stroke_miter_limit = o.stroke_miter_limit}
	if o.stroke_dash_array != nil {r.stroke_dash_array = o.stroke_dash_array}
	if o.stroke_dash_offset != nil {r.stroke_dash_offset = o.stroke_dash_offset}
	if o.dash != nil {r.dash = o.dash}
	if o.corner_radius != nil {r.corner_radius = o.corner_radius}
	if o.opacity != nil {r.opacity = o.opacity}
	if o.color != nil {r.color = o.color}
	if o.font_size != nil {r.font_size = o.font_size}
	if o.font_family != nil {r.font_family = o.font_family}
	if o.font_weight != nil {r.font_weight = o.font_weight}
	if o.font_style != nil {r.font_style = o.font_style}
	if o.line_height != nil {r.line_height = o.line_height}
	if o.letter_spacing != nil {r.letter_spacing = o.letter_spacing}
	if o.text_align != nil {r.text_align = o.text_align}
	if o.text_decoration != nil {r.text_decoration = o.text_decoration}
	if o.vertical_align != nil {r.vertical_align = o.vertical_align}
	merged, ok := extra_overlay(r.extra, o.extra, alloc)
	if !ok {return false}
	r.extra = merged
	return true
}

// Rust `DiagramDoc::resolve_style(shape_defaults, class, inline)`. Scratch memory comes from
// `result_allocator` and is released before returning; the result is deep-copied into
// out.region, so nothing in it aliases `d` or the arguments. An allocation failure frees
// everything and reports ok == false.
doc_resolve_style :: proc(
	d: ^Doc,
	shape_defaults: Maybe(Visual_Style),
	class: Maybe(string),
	inline: Maybe(Visual_Style),
	out: ^Style_Result,
	result_allocator: mem.Allocator,
) {
	out^ = Style_Result{}
	region_init(&out.region, result_allocator)
	scratch: Region
	region_init(&scratch, result_allocator)
	defer region_free(&scratch)
	sa := region_allocator(&scratch)

	n := len(d.styles)
	chain, e1 := make([]int, n, sa)
	seen, e2 := make([]bool, n, sa)
	if e1 != nil || e2 != nil {
		region_free(&out.region)
		return
	}
	count := 0
	if id, has := class.?; has {
		cur := id
		walk: for {
			idx := -1
			for i in 0 ..< n {
				if d.styles[i].id == cur {
					idx = i
					break
				}
			}
			if idx < 0 || seen[idx] {break walk}
			seen[idx] = true
			chain[count] = idx
			count += 1
			next, has_next := d.styles[idx].extends.?
			if !has_next {break walk}
			cur = next
		}
	}

	acc: Visual_Style
	if sd, has := shape_defaults.?; has {acc = sd}
	for k := count - 1; k >= 0; k -= 1 {
		if !overlay_style(&acc, d.styles[chain[k]].style, sa) {
			region_free(&out.region)
			return
		}
	}
	if in_, has := inline.?; has {
		if !overlay_style(&acc, in_, sa) {
			region_free(&out.region)
			return
		}
	}
	owned, ok := cl_style(region_allocator(&out.region), acc)
	if !ok {
		region_free(&out.region)
		return
	}
	out.style = owned
	out.ok = true
}
