// shape.odin: typed shape definitions (shape.rs) as borrowed views. Literal or named
// coordinates, typed guide operations; string parsing and validation are a separate stage.
package diagram

Coord :: struct {
	is_var: bool,
	lit:    i64,
	name:   string,
}

coord_lit :: proc "contextless" (v: i64) -> Coord {
	return Coord{lit = v}
}

coord_var :: proc "contextless" (name: string) -> Coord {
	return Coord{is_var = true, name = name}
}

Adjust_Value :: struct {
	name: string,
	val:  i64,
}

Guide_Def :: struct {
	name: string,
	op:   Guide_Op,
	args: []Coord, // missing arguments evaluate to zero
}

Xy_Handle :: struct {
	gd_ref_x, gd_ref_y: Maybe(string),
	x, y:               Coord,
	min_x, max_x:       Maybe(Coord),
	min_y, max_y:       Maybe(Coord),
}

Polar_Handle :: struct {
	gd_ref_r, gd_ref_ang: Maybe(string),
	cx, cy, r, ang:       Coord,
	min_r, max_r:         Maybe(Coord),
	min_ang, max_ang:     Maybe(Coord),
}

Adjust_Handle :: union {
	Xy_Handle,
	Polar_Handle,
}

Port_Span :: struct {
	x1, y1, x2, y2: Coord,
}

Port_Def :: struct {
	id:   string,
	x, y: Coord,
	dir:  Maybe(Coord),
	span: Maybe(Port_Span),
}

Text_Rect_Def :: struct {
	l, t, r, b: Coord,
}

Label_Slot_Def :: struct {
	id:   string,
	rect: Text_Rect_Def,
}

Path_Fill :: enum u8 {
	Norm,
	None,
	Lighten,
	Lighten_Less,
	Darken,
	Darken_Less,
}

Path_Cmd_Kind :: enum u8 {
	Move_To, // c[0]=x c[1]=y
	Ln_To, // c[0]=x c[1]=y
	Arc_To, // c[0]=wR c[1]=hR c[2]=stAng c[3]=swAng
	Quad_Bez_To, // c[0]=cx c[1]=cy c[2]=x c[3]=y
	Cubic_Bez_To, // c[0]=c1x c[1]=c1y c[2]=c2x c[3]=c2y c[4]=x c[5]=y
	Close,
}

Path_Cmd :: struct {
	kind: Path_Cmd_Kind,
	c:    [6]Coord,
}

Path_Def :: struct {
	w, h:      Maybe(i64), // zero or absent selects the 0.01 fallback scale
	fill:      Path_Fill,
	no_stroke: bool, // Rust `stroke` defaults to true, so the zero value keeps strokes on
	cmds:      []Path_Cmd,
}

Shape_Def :: struct {
	id:             string,
	default_size:   [2]f64,
	av_lst:         []Adjust_Value,
	gd_lst:         []Guide_Def,
	ah_lst:         []Adjust_Handle,
	ports:          []Port_Def,
	text_rect:      Maybe(Text_Rect_Def),
	label_slots:    []Label_Slot_Def,
	style_defaults: Maybe(Visual_Style),
	path_lst:       []Path_Def,
}

// A borrowed catalog. IDs are unique; lookup is a linear scan from the front.
Shape_Catalog :: struct {
	shapes: []Shape_Def,
}

catalog_get :: proc "contextless" (c: ^Shape_Catalog, id: string) -> ^Shape_Def {
	if c == nil {return nil}
	for i in 0 ..< len(c.shapes) {
		if c.shapes[i].id == id {return &c.shapes[i]}
	}
	return nil
}
