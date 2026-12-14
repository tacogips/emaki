// svg.odin: standalone SVG export of one immutable diagram_edit revision (svg.rs).
//
// The Metal host passes `edit.snapshot(session)` and gets one owned UTF-8 byte slice. Nothing
// here touches a GPU, a file or the network, and nothing retains a reference to the snapshot.
//
// Ownership. `allocator` backs both the temporary workspace (item list, obstacles, route
// storage, class chain, flattening arrays, evaluator scratch, output buffer) and the result. All
// temporaries are released before export_svg returns; the result is one exact-size slice that
// svg_destroy releases once. Every failure returns a zero Owned_Svg with an explicit Status.
//
// Parity. Bytes equal svg.rs for every input the Rust exporter accepts, with these documented
// exceptions: non-finite numbers, malformed UTF-8 and characters outside XML 1.0 Char are
// rejected (Rust would print "NaN"/"inf" or pass the characters through, producing malformed
// XML). The projection (`snapshot.geo`) carries only stroke width, so shapes whose catalog
// defaults hold other style fields need `Options.shape_styles` for byte parity.
package emaki_diagram_svg

import dg "../diagram"
import edit "../diagram_edit"
import "core:math"
import "core:mem"

Status :: enum u8 {
	Ok,
	Invalid_Input, // inconsistent snapshot/options or non-finite style value
	Invalid_XML, // malformed UTF-8 or a character outside XML 1.0 in an emitted string
	Capacity, // a size or count does not fit in int
	Geometry, // evaluation, routing or non-finite coordinates
	Out_Of_Memory,
}

// Full default style of one catalog shape (the snapshot projection only keeps its width).
Shape_Style :: struct {
	shape: string,
	style: edit.Visual_Style,
}

// Zero value: document default scene, padding 16, no background, no supplemental styles.
// Borrowed for the duration of the call.
Options :: struct {
	scene:        Maybe(string),
	padding:      Maybe(f64),
	background:   Maybe(string),
	shape_styles: []Shape_Style,
}

DEFAULT_PADDING :: 16.0

// Move-only result. `bytes` is nil on failure and after svg_destroy.
Owned_Svg :: struct {
	bytes:     []byte,
	allocator: mem.Allocator,
}

svg_destroy :: proc(o: ^Owned_Svg) {
	if len(o.bytes) > 0 && o.allocator.procedure != nil {
		mem.free_bytes(o.bytes, o.allocator)
	}
	o^ = Owned_Svg{}
}

// ---------------------------------------------------------------------------------------
// Full style resolution (VisualStyle::overlay and DiagramDoc::resolve_style for the fields
// the exporter prints).
// ---------------------------------------------------------------------------------------

Style :: struct {
	fill, stroke:        Maybe(string),
	stroke_width:        Maybe(f64),
	stroke_cap:          Maybe(string),
	stroke_join:         Maybe(string),
	stroke_miter_limit:  Maybe(f64),
	stroke_dash_array:   Maybe([]f64),
	stroke_dash_offset:  Maybe(f64),
	opacity:             Maybe(f64),
	color:               Maybe(string),
	font_size:           Maybe(f64),
	font_family:         Maybe(string),
}

overlay :: proc(d: ^Style, s: edit.Visual_Style) {
	if _, ok := s.fill.?; ok {d.fill = s.fill}
	if _, ok := s.stroke.?; ok {d.stroke = s.stroke}
	if _, ok := s.stroke_width.?; ok {d.stroke_width = s.stroke_width}
	if _, ok := s.stroke_cap.?; ok {d.stroke_cap = s.stroke_cap}
	if _, ok := s.stroke_join.?; ok {d.stroke_join = s.stroke_join}
	if _, ok := s.stroke_miter_limit.?; ok {d.stroke_miter_limit = s.stroke_miter_limit}
	if _, ok := s.stroke_dash_array.?; ok {d.stroke_dash_array = s.stroke_dash_array}
	if _, ok := s.stroke_dash_offset.?; ok {d.stroke_dash_offset = s.stroke_dash_offset}
	if _, ok := s.opacity.?; ok {d.opacity = s.opacity}
	if _, ok := s.color.?; ok {d.color = s.color}
	if _, ok := s.font_size.?; ok {d.font_size = s.font_size}
	if _, ok := s.font_family.?; ok {d.font_family = s.font_family}
}

// ---------------------------------------------------------------------------------------
// Export context.
// ---------------------------------------------------------------------------------------

Item :: struct {
	z, id:     string,
	connector: bool,
	idx:       int,
}

Ctx :: struct {
	alloc:     mem.Allocator,
	doc:       ^edit.Doc,
	geo:       ^dg.Diagram_Doc,
	catalog:   ^dg.Shape_Catalog,
	opts:      ^Options,
	scene:     string,
	items:     []Item, // selected items, a prefix of items_mem
	obstacles: []dg.World_Rect, // a prefix of obst_mem
	items_mem: []Item,
	obst_mem:  []dg.World_Rect,
	chain:     []^edit.Style_Class,
	route_buf: [][2]f64,
	scratch:   dg.Eval_Scratch,
	pts:       [dynamic][2]f64,
	cons:      [dynamic]dg.Contour,
}

alloc_slice :: proc($T: typeid, n: int, a: mem.Allocator) -> ([]T, Status) {
	if n <= 0 {return nil, .Ok}
	if n > max(int) / size_of(T) {return nil, .Capacity}
	s, err := make([]T, n, a)
	if err != nil {return nil, .Out_Of_Memory}
	return s, .Ok
}

ctx_destroy :: proc(c: ^Ctx) {
	if len(c.items_mem) > 0 {delete(c.items_mem, c.alloc)}
	if len(c.obst_mem) > 0 {delete(c.obst_mem, c.alloc)}
	if len(c.chain) > 0 {delete(c.chain, c.alloc)}
	if len(c.route_buf) > 0 {delete(c.route_buf, c.alloc)}
	delete(c.pts)
	delete(c.cons)
	dg.eval_scratch_destroy(&c.scratch)
	c^ = Ctx{}
}

map_status :: proc "contextless" (s: dg.Status) -> Status {
	switch s {
	case .Ok:
		return .Ok
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Insufficient_Space, .Scratch_Too_Small, .Overflow:
		return .Geometry
	}
	return .Geometry
}

// Style of one item: shape defaults (elements only), classes root to leaf, inline style.
resolve :: proc(c: ^Ctx, defaults: Maybe(edit.Visual_Style), class: Maybe(string), inline: Maybe(edit.Visual_Style)) -> Style {
	result: Style
	if d, ok := defaults.?; ok {overlay(&result, d)}
	n := 0
	current := class
	walk: for {
		id, has := current.?
		if !has {break}
		for i in 0 ..< n {
			if c.chain[i].id == id {break walk}
		}
		found: ^edit.Style_Class
		for i in 0 ..< len(c.doc.styles) {
			if c.doc.styles[i].id == id {
				found = &c.doc.styles[i]
				break
			}
		}
		if found == nil || n >= len(c.chain) {break}
		c.chain[n] = found
		n += 1
		current = found.extends
	}
	for i := n - 1; i >= 0; i -= 1 {
		overlay(&result, c.chain[i].style)
	}
	if s, ok := inline.?; ok {overlay(&result, s)}
	return result
}

// Full defaults of a catalog shape: supplied style, else the catalog's width alone.
shape_defaults :: proc(c: ^Ctx, def: ^dg.Shape_Def) -> Maybe(edit.Visual_Style) {
	if def == nil {return nil}
	for s in c.opts.shape_styles {
		if s.shape == def.id {return s.style}
	}
	if sd, ok := def.style_defaults.?; ok {
		if w, has := sd.stroke_width.?; has {return edit.Visual_Style{stroke_width = w}}
	}
	return nil
}

item_less :: proc "contextless" (a, b: Item) -> bool {
	if k := dg.str_cmp(a.z, b.z); k != 0 {return k < 0}
	if k := dg.str_cmp(a.id, b.id); k != 0 {return k < 0}
	if a.connector != b.connector {return !a.connector}
	return a.idx < b.idx
}

// In-place heap sort over the strict total order (z, id, kind, index): no allocation.
sort_items :: proc "contextless" (v: []Item) {
	sift :: proc "contextless" (v: []Item, start, end: int) {
		root := start
		for {
			child := 2 * root + 1
			if child >= end {return}
			if child + 1 < end && item_less(v[child], v[child + 1]) {child += 1}
			if !item_less(v[root], v[child]) {return}
			v[root], v[child] = v[child], v[root]
			root = child
		}
	}
	n := len(v)
	for i := n / 2 - 1; i >= 0; i -= 1 {sift(v, i, n)}
	for end := n - 1; end > 0; end -= 1 {
		v[0], v[end] = v[end], v[0]
		sift(v, 0, end)
	}
}

// ---------------------------------------------------------------------------------------
// Validation and setup.
// ---------------------------------------------------------------------------------------

// Presence and exact bits: +0 and -0 differ because they print differently.
same_f64 :: proc "contextless" (a, b: Maybe(f64)) -> bool {
	x, xok := a.?
	y, yok := b.?
	if xok != yok {return false}
	return !xok || transmute(u64)x == transmute(u64)y
}

// The edit document and its geometry projection must describe the same records. A nil catalog is
// an empty catalog (every shape is missing), as for an empty Rust ShapeCatalog.
validate :: proc(snap: edit.Snapshot, opts: ^Options) -> Status {
	if snap.doc == nil || snap.geo == nil {return .Invalid_Input}
	d := snap.doc
	g := snap.geo
	if len(d.elements) != len(g.elements) || len(d.connectors) != len(g.connectors) {return .Invalid_Input}
	if len(d.styles) != len(g.styles) || len(d.scenes) != len(g.scenes) {return .Invalid_Input}
	for i in 0 ..< len(d.elements) {
		if d.elements[i].id != g.elements[i].id {return .Invalid_Input}
	}
	for i in 0 ..< len(d.connectors) {
		if d.connectors[i].id != g.connectors[i].id {return .Invalid_Input}
	}
	for i in 0 ..< len(d.styles) {
		if d.styles[i].id != g.styles[i].id {return .Invalid_Input}
	}
	for i in 0 ..< len(d.scenes) {
		if d.scenes[i].id != g.scenes[i].id {return .Invalid_Input}
	}
	if p, ok := opts.padding.?; ok && p - p != 0 {return .Invalid_Input}
	for i in 0 ..< len(opts.shape_styles) {
		s := opts.shape_styles[i]
		def := dg.catalog_get(snap.catalog, s.shape)
		if def == nil {return .Invalid_Input}
		for j in 0 ..< i {
			if opts.shape_styles[j].shape == s.shape {return .Invalid_Input}
		}
		cw: Maybe(f64)
		if sd, ok := def.style_defaults.?; ok {cw = sd.stroke_width}
		if !same_f64(cw, s.style.stroke_width) {return .Invalid_Input}
	}
	return .Ok
}

ctx_setup :: proc(c: ^Ctx, snap: edit.Snapshot, opts: ^Options, a: mem.Allocator) -> Status {
	c.alloc = a
	c.doc = snap.doc
	c.geo = snap.geo
	c.catalog = snap.catalog
	c.opts = opts
	dg.eval_scratch_init(&c.scratch, a)
	c.pts = make([dynamic][2]f64, 0, 0, a)
	c.cons = make([dynamic]dg.Contour, 0, 0, a)
	if s, ok := opts.scene.?; ok {
		c.scene = s
	} else {
		c.scene = dg.doc_default_scene_id(c.geo)
	}
	ne := len(c.geo.elements)
	nc := len(c.geo.connectors)
	if ne > max(int) - nc {return .Capacity}
	st: Status
	c.chain, st = alloc_slice(^edit.Style_Class, len(c.doc.styles), a)
	if st != .Ok {return st}
	c.items_mem, st = alloc_slice(Item, ne + nc, a)
	if st != .Ok {return st}
	c.obst_mem, st = alloc_slice(dg.World_Rect, ne, a)
	if st != .Ok {return st}
	c.items = c.items_mem
	c.obstacles = c.obst_mem
	// Selection: visible elements (locked included) and every connector of the scene.
	n := 0
	m := 0
	for i in 0 ..< ne {
		el := &c.geo.elements[i]
		if !el.hidden && dg.element_in_scene(c.geo, el.scene, c.scene) {
			c.items[n] = Item{el.z, el.id, false, i}
			n += 1
			c.obstacles[m] = dg.element_world_aabb(el, 0)
			m += 1
		}
	}
	cap_max := 0
	for i in 0 ..< nc {
		cn := &c.geo.connectors[i]
		if dg.element_in_scene(c.geo, cn.scene, c.scene) {
			c.items[n] = Item{cn.z, cn.id, true, i}
			n += 1
			if rc := dg.route_capacity(cn); rc > cap_max {cap_max = rc}
		}
	}
	c.items = c.items[:n]
	c.obstacles = c.obstacles[:m]
	c.route_buf, st = alloc_slice([2]f64, cap_max, a)
	if st != .Ok {return st}
	sort_items(c.items)
	return .Ok
}

// ---------------------------------------------------------------------------------------
// Geometry helpers shared by both passes.
// ---------------------------------------------------------------------------------------

eval_element :: proc(c: ^Ctx, el: ^dg.Element, out: ^dg.Evaluated_Shape) -> (def: ^dg.Shape_Def, st: Status) {
	def = dg.catalog_get(c.catalog, el.shape)
	ds: dg.Status
	if def != nil {
		ds = dg.evaluate_shape(def, el, &c.scratch, out, c.alloc)
	} else {
		ds = dg.fallback_shape(el, out, c.alloc)
	}
	return def, map_status(ds)
}

// Flattened bounds of world commands expanded by half the nonnegative stroke width.
cmds_bounds :: proc(c: ^Ctx, cmds: []dg.Eval_Cmd, stroke_width: f64) -> (r: dg.World_Rect, has: bool, st: Status) {
	clear(&c.pts)
	clear(&c.cons)
	if !dg.flatten_cmds(cmds, &c.pts, &c.cons) {return {}, false, .Out_Of_Memory}
	if len(c.pts) == 0 {return {}, false, .Ok}
	rect, ok := dg.rect_from_points(c.pts[:])
	if !ok {return {}, false, .Geometry}
	return dg.rect_expand(rect, dg.rmax(stroke_width, 0.0) / 2.0), true, .Ok
}

Bounds :: struct {
	r:   dg.World_Rect,
	has: bool,
}

include :: proc "contextless" (b: ^Bounds, r: dg.World_Rect) {
	if b.has {
		b.r = dg.rect_union(b.r, r)
	} else {
		b.r = r
		b.has = true
	}
}

route_of :: proc(c: ^Ctx, conn: ^dg.Connector) -> (r: dg.Routed_Connector, pts: [][2]f64, st: Status) {
	rr, ds := dg.route_connector(c.geo, c.catalog, conn, c.obstacles, &c.scratch, c.route_buf)
	if ds != .Ok {return {}, nil, map_status(ds)}
	if rr.count < 0 || rr.count > len(c.route_buf) {return {}, nil, .Geometry}
	return rr, c.route_buf[:rr.count], .Ok
}

width_of :: proc(s: ^Style) -> (w: f64, ok: bool) {
	w = 1.0
	if v, has := s.stroke_width.?; has {w = v}
	return w, w - w == 0
}

// ---------------------------------------------------------------------------------------
// Pass one: bounds.
// ---------------------------------------------------------------------------------------

fold_bounds :: proc(c: ^Ctx) -> (b: Bounds, st: Status) {
	for it in c.items {
		if it.connector {
			conn := &c.geo.connectors[it.idx]
			route, pts, rst := route_of(c, conn)
			if rst != .Ok {return {}, rst}
			style := resolve(c, nil, c.doc.connectors[it.idx].class, c.doc.connectors[it.idx].style)
			raw, fin := width_of(&style)
			if !fin {return {}, .Invalid_Input}
			width := dg.rmax(raw, 0.0)
			if len(pts) > 0 {
				r, ok := dg.rect_from_points(pts)
				if !ok {return {}, .Geometry}
				include(&b, dg.rect_expand(r, width / 2.0))
				heads := [2]Maybe(dg.Arrowhead_Kind){conn.heads.start, conn.heads.end}
				tips := [2][2]f64{pts[0], pts[len(pts) - 1]}
				dirs := [2][2]f64{route.start_dir, route.end_dir}
				for k in 0 ..< 2 {
					kind, has := heads[k].?
					if !has {continue}
					buf: [dg.ARROW_MAX_CMDS]dg.Eval_Cmd
					res, hst := dg.arrowhead_geometry(kind, tips[k], dirs[k], width, buf[:])
					if hst != .Ok {return {}, .Geometry}
					if !res.present {continue}
					hr, hhas, bst := cmds_bounds(c, buf[:res.count], width)
					if bst != .Ok {return {}, bst}
					if hhas {include(&b, hr)}
				}
			}
		} else {
			el := &c.geo.elements[it.idx]
			shape: dg.Evaluated_Shape
			def, est := eval_element(c, el, &shape)
			if est != .Ok {return {}, est}
			style := resolve(c, shape_defaults(c, def), c.doc.elements[it.idx].class, c.doc.elements[it.idx].style)
			raw, fin := width_of(&style)
			if !fin {
				dg.evaluated_shape_destroy(&shape)
				return {}, .Invalid_Input
			}
			for &path in shape.paths {
				sw := 0.0
				if path.stroke {sw = raw}
				r, has, bst := cmds_bounds(c, path.cmds[:], sw)
				if bst != .Ok {
					dg.evaluated_shape_destroy(&shape)
					return {}, bst
				}
				if has {include(&b, r)}
			}
			dg.evaluated_shape_destroy(&shape)
		}
	}
	return b, .Ok
}

// ---------------------------------------------------------------------------------------
// Pass two: bytes.
// ---------------------------------------------------------------------------------------

put_num_sp :: proc(w: ^Writer, v: f64) {
	put_num(w, v, .Geometry)
	put_byte(w, ' ')
}

// Rust f64::abs: clears the sign bit, so -0 becomes 0.
abs_f64 :: proc "contextless" (x: f64) -> f64 {
	return transmute(f64)(transmute(u64)x & ~(u64(1) << 63))
}

path_data :: proc(w: ^Writer, cmds: []dg.Eval_Cmd) {
	for cmd in cmds {
		switch cmd.kind {
		case .Move_To:
			put_byte(w, 'M')
			put_num_sp(w, cmd.p.x)
			put_num_sp(w, cmd.p.y)
		case .Line_To:
			put_byte(w, 'L')
			put_num_sp(w, cmd.p.x)
			put_num_sp(w, cmd.p.y)
		case .Quad_To:
			put_byte(w, 'Q')
			put_num_sp(w, cmd.c1.x)
			put_num_sp(w, cmd.c1.y)
			put_num_sp(w, cmd.p.x)
			put_num_sp(w, cmd.p.y)
		case .Cubic_To:
			put_byte(w, 'C')
			put_num_sp(w, cmd.c1.x)
			put_num_sp(w, cmd.c1.y)
			put_num_sp(w, cmd.c2.x)
			put_num_sp(w, cmd.c2.y)
			put_num_sp(w, cmd.p.x)
			put_num_sp(w, cmd.p.y)
		case .Arc_To:
			if cmd.sweep_rad - cmd.sweep_rad != 0 {
				// Unreachable through export_svg (arcs are flattened); guards direct callers.
				if w.status == .Ok {w.status = .Geometry}
				return
			}
			put_byte(w, 'A')
			put_num_sp(w, abs_f64(cmd.radii.x))
			put_num_sp(w, abs_f64(cmd.radii.y))
			put(w, "0 ")
			put(w, "1 " if abs_f64(cmd.sweep_rad) > math.PI else "0 ")
			put(w, "1 " if cmd.sweep_rad >= 0.0 else "0 ")
			put_num_sp(w, cmd.p.x)
			put_num_sp(w, cmd.p.y)
		case .Close:
			put(w, "Z ")
		}
	}
}

hex_val :: proc "contextless" (b: byte) -> (u32, bool) {
	switch b {
	case '0' ..= '9':
		return u32(b - '0'), true
	case 'a' ..= 'f':
		return u32(b - 'a') + 10, true
	case 'A' ..= 'F':
		return u32(b - 'A') + 10, true
	}
	return 0, false
}

// Rust `shade`: "#" plus six ASCII bytes parsed by u32::from_str_radix(.., 16), which also
// accepts one leading '+'. Anything else returns `fill` unchanged.
shade :: proc(fill: string, mode: dg.Path_Fill, buf: ^[7]byte) -> string {
	factor: f64
	switch mode {
	case .Lighten:
		factor = 0.4
	case .Lighten_Less:
		factor = 0.2
	case .Darken:
		factor = -0.4
	case .Darken_Less:
		factor = -0.2
	case .Norm, .None:
		return fill
	}
	if len(fill) != 7 || fill[0] != '#' {return fill}
	hex := fill[1:]
	for b in hex {
		if b >= 0x80 {return fill}
	}
	digits := hex
	if digits[0] == '+' {digits = digits[1:]}
	rgb: u32
	for b in digits {
		v, ok := hex_val(u8(b))
		if !ok {return fill}
		rgb = rgb * 16 + v
	}
	digits_hex := "0123456789abcdef"
	buf[0] = '#'
	shifts := [3]u32{16, 8, 0}
	for s, i in shifts {
		ch := f64((rgb >> s) & 255)
		v: f64
		if factor > 0.0 {
			v = math.round(ch + (255.0 - ch) * factor)
		} else {
			v = math.round(ch * (1.0 + factor))
		}
		q := u32(clamp(v, 0, 255))
		buf[1 + 2 * i] = digits_hex[q >> 4]
		buf[2 + 2 * i] = digits_hex[q & 15]
	}
	return string(buf[:])
}

attr_num :: proc(w: ^Writer, name: string, v: f64) {
	put(w, name)
	put_num(w, v, .Invalid_Input)
	put_byte(w, '"')
}

attr_str :: proc(w: ^Writer, name: string, v: string) {
	put(w, name)
	put_escaped(w, v)
	put_byte(w, '"')
}

style_attrs :: proc(w: ^Writer, s: ^Style, fill, stroke: string) {
	attr_str(w, " fill=\"", fill)
	attr_str(w, " stroke=\"", stroke)
	if v, ok := s.stroke_width.?; ok {attr_num(w, " stroke-width=\"", v)}
	if v, ok := s.stroke_cap.?; ok {attr_str(w, " stroke-linecap=\"", v)}
	if v, ok := s.stroke_join.?; ok {attr_str(w, " stroke-linejoin=\"", v)}
	if v, ok := s.stroke_miter_limit.?; ok {attr_num(w, " stroke-miterlimit=\"", v)}
	if arr, ok := s.stroke_dash_array.?; ok {
		put(w, " stroke-dasharray=\"")
		for v, i in arr {
			if i > 0 {put_byte(w, ',')}
			put_num(w, v, .Invalid_Input)
		}
		put_byte(w, '"')
	}
	if v, ok := s.stroke_dash_offset.?; ok {attr_num(w, " stroke-dashoffset=\"", v)}
	if v, ok := s.opacity.?; ok {attr_num(w, " opacity=\"", v)}
}

text_attrs :: proc(w: ^Writer, s: ^Style) {
	color := "#000000"
	if v, ok := s.color.?; ok {color = v}
	attr_str(w, " fill=\"", color)
	put(w, " text-anchor=\"middle\" dominant-baseline=\"middle\"")
	if v, ok := s.font_size.?; ok {attr_num(w, " font-size=\"", v)}
	if v, ok := s.font_family.?; ok {attr_str(w, " font-family=\"", v)}
}

emit_connector :: proc(c: ^Ctx, w: ^Writer, conn: ^dg.Connector, full: ^edit.Connector) -> Status {
	route, pts, rst := route_of(c, conn)
	if rst != .Ok {return rst}
	style := resolve(c, nil, full.class, full.style)
	stroke := "#000000"
	if v, ok := style.stroke.?; ok {stroke = v}
	put(w, "<path d=\"")
	for p, i in pts {
		put_byte(w, 'M' if i == 0 else 'L')
		put_num_sp(w, p.x)
		put_num_sp(w, p.y)
	}
	put(w, "\"")
	style_attrs(w, &style, "none", stroke)
	put(w, "/>")
	if w.status != .Ok {return w.status}
	if len(pts) > 0 {
		width, fin := width_of(&style)
		if !fin {return .Invalid_Input}
		heads := [2]Maybe(dg.Arrowhead_Kind){conn.heads.start, conn.heads.end}
		tips := [2][2]f64{pts[0], pts[len(pts) - 1]}
		dirs := [2][2]f64{route.start_dir, route.end_dir}
		for k in 0 ..< 2 {
			kind, has := heads[k].?
			if !has {continue}
			buf: [dg.ARROW_MAX_CMDS]dg.Eval_Cmd
			res, hst := dg.arrowhead_geometry(kind, tips[k], dirs[k], width, buf[:])
			if hst != .Ok {return .Geometry}
			if !res.present {continue}
			fill := stroke if res.filled else "none"
			put(w, "<path d=\"")
			path_data(w, buf[:res.count])
			put(w, "\"")
			style_attrs(w, &style, fill, stroke)
			put(w, "/>")
		}
	}
	if label, ok := full.label.?; ok {
		put(w, "<text x=\"")
		put_num(w, route.label_pos.x, .Geometry)
		put(w, "\" y=\"")
		put_num(w, route.label_pos.y, .Geometry)
		put(w, "\"")
		text_attrs(w, &style)
		put_byte(w, '>')
		put_escaped(w, label)
		put(w, "</text>")
	}
	return w.status
}

find_label :: proc "contextless" (labels: []edit.Label_Entry, key: string) -> (string, bool) {
	for l in labels {
		if l.key == key {return l.value, true}
	}
	return "", false
}

emit_element :: proc(c: ^Ctx, w: ^Writer, el: ^dg.Element, full: ^edit.Element, order: int) -> Status {
	shape: dg.Evaluated_Shape
	def, est := eval_element(c, el, &shape)
	if est != .Ok {return est}
	defer dg.evaluated_shape_destroy(&shape)
	style := resolve(c, shape_defaults(c, def), full.class, full.style)
	for &path in shape.paths {
		shade_buf: [7]byte
		fill := "none"
		if path.fill != .None {
			base := "#ffffff"
			if v, ok := style.fill.?; ok {base = v}
			fill = shade(base, path.fill, &shade_buf)
		}
		stroke := "none"
		if path.stroke {
			stroke = "#000000"
			if v, ok := style.stroke.?; ok {stroke = v}
		}
		put(w, "<path d=\"")
		path_data(w, path.cmds[:])
		put(w, "\"")
		style_attrs(w, &style, fill, stroke)
		if shape.missing_shape && style.stroke_dash_array == nil {put(w, " stroke-dasharray=\"4,4\"")}
		put(w, "/>")
		if w.status != .Ok {return w.status}
	}
	for slot, slot_index in shape.text_rects {
		label, has := find_label(full.labels, slot.slot)
		if !has {continue}
		r := slot.aabb
		put(w, "<clipPath id=\"clip-")
		put_uint(w, order)
		put_byte(w, '-')
		put_uint(w, slot_index)
		put(w, "\"><rect x=\"")
		put_num(w, r.min_x, .Geometry)
		put(w, "\" y=\"")
		put_num(w, r.min_y, .Geometry)
		put(w, "\" width=\"")
		put_num(w, dg.rect_width(r), .Geometry)
		put(w, "\" height=\"")
		put_num(w, dg.rect_height(r), .Geometry)
		put(w, "\"/></clipPath><text x=\"")
		put_num(w, slot.center_x, .Geometry)
		put(w, "\" y=\"")
		put_num(w, slot.center_y, .Geometry)
		put(w, "\" clip-path=\"url(#clip-")
		put_uint(w, order)
		put_byte(w, '-')
		put_uint(w, slot_index)
		put(w, ")\"")
		text_attrs(w, &style)
		put_byte(w, '>')
		put_escaped(w, label)
		put(w, "</text>")
		if w.status != .Ok {return w.status}
	}
	return w.status
}

emit_document :: proc(c: ^Ctx, w: ^Writer, rect: dg.World_Rect) -> Status {
	put(w, "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"")
	put_num(w, rect.min_x, .Geometry)
	put_byte(w, ' ')
	put_num(w, rect.min_y, .Geometry)
	put_byte(w, ' ')
	put_num(w, dg.rect_width(rect), .Geometry)
	put_byte(w, ' ')
	put_num(w, dg.rect_height(rect), .Geometry)
	put(w, "\">")
	if bg, ok := c.opts.background.?; ok {
		put(w, "<rect x=\"")
		put_num(w, rect.min_x, .Geometry)
		put(w, "\" y=\"")
		put_num(w, rect.min_y, .Geometry)
		put(w, "\" width=\"")
		put_num(w, dg.rect_width(rect), .Geometry)
		put(w, "\" height=\"")
		put_num(w, dg.rect_height(rect), .Geometry)
		put(w, "\" fill=\"")
		put_escaped(w, bg)
		put(w, "\"/>")
	}
	for it, order in c.items {
		st: Status
		if it.connector {
			st = emit_connector(c, w, &c.geo.connectors[it.idx], &c.doc.connectors[it.idx])
		} else {
			st = emit_element(c, w, &c.geo.elements[it.idx], &c.doc.elements[it.idx], order)
		}
		if st != .Ok {return st}
		if w.status != .Ok {return w.status}
	}
	put(w, "</svg>")
	return w.status
}

// Exports the scene of one live snapshot. Synchronous: keep the session, catalog and options
// unchanged until return. On any non-Ok status the result is zero and nothing is leaked.
export_svg :: proc(snap: edit.Snapshot, opts: Options, allocator: mem.Allocator) -> (out: Owned_Svg, status: Status) {
	if allocator.procedure == nil {return {}, .Invalid_Input}
	o := opts
	if st := validate(snap, &o); st != .Ok {return {}, st}
	c: Ctx
	defer ctx_destroy(&c)
	if st := ctx_setup(&c, snap, &o, allocator); st != .Ok {return {}, st}
	b, bst := fold_bounds(&c)
	if bst != .Ok {return {}, bst}
	base := b.r if b.has else dg.World_Rect{}
	padding := DEFAULT_PADDING
	if p, ok := o.padding.?; ok {padding = p}
	rect := dg.rect_expand(base, dg.rmax(padding, 0.0))
	w := Writer {
		alloc = allocator,
	}
	defer writer_destroy(&w)
	if st := emit_document(&c, &w, rect); st != .Ok {return {}, st}
	bytes, err := mem.alloc_bytes_non_zeroed(w.n, 1, allocator)
	if err != nil {return {}, .Out_Of_Memory}
	copy(bytes, w.buf[:w.n])
	return Owned_Svg{bytes = bytes, allocator = allocator}, .Ok
}
