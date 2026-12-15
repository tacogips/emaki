#+test
package drawing_input

// Independent differential, boundary and allocation-sweep tests. They share
// only the Rig, Snap and allocator helpers of input_test.odin. The oracle below
// is a deliberately naive transcription of the Rust semantics plus the design
// deviations for the common domain: bounds origin (0,0), zoom 1, pan 0,
// integer coordinates, tools Pen/Rect/Ellipse/Line/Arrow.

import "core:testing"
import d "../drawing"

OMAX_PTS :: 40
OMAX_SHAPES :: 64
OMAX_HIST :: 64

O_Shape :: struct {
	tag:  int, // 0 pen, 1 rect, 2 ellipse, 3 line, 4 arrow
	a, b: d.Pt,
	n:    int,
	pts:  [OMAX_PTS]d.Pt,
}

O_List :: struct {
	n:     int,
	items: [OMAX_SHAPES]O_Shape,
}

Oracle :: struct {
	editable:  bool,
	tool:      d.Draw_Tool,
	tok:       u64, // live left token, 0 none
	counter:   u64,
	old:       u64, // last dropped token
	start:     d.Pt,
	cur:       d.Pt,
	npts:      int,
	pts:       [OMAX_PTS]d.Pt,
	shapes:    O_List,
	undo, redo: [OMAX_HIST]O_List,
	nu, nr:    int,
	next_id:   u64,
}

O_Out :: struct {
	events: Events,
	added:  bool,
}

o_drop :: proc(o: ^Oracle) {
	if o.tok != 0 {
		o.old = o.tok
	}
	o.tok = 0
	o.npts = 0
}

o_tag :: proc(t: d.Draw_Tool) -> int {
	#partial switch t {
	case .Pen:
		return 0
	case .Rect:
		return 1
	case .Ellipse:
		return 2
	case .Line:
		return 3
	case .Arrow:
		return 4
	}
	return -1
}

o_push_pen :: proc(o: ^Oracle, p: d.Pt) {
	// A longer stroke would silently diverge from production: fail loudly.
	ensure(o.npts < OMAX_PTS, "oracle Pen path capacity exceeded; raise OMAX_PTS")
	o.pts[o.npts] = p
	o.npts += 1
}

o_apply :: proc(o: ^Oracle, cmd: Command) -> (out: O_Out) {
	switch v in cmd {
	case Set_Editable:
		if v.editable != o.editable {
			o.editable = v.editable
			out.events += {.Redraw}
		}
		if !v.editable {
			o_drop(o)
		}
	case Set_Tool:
		if o.editable {
			if v.tool != o.tool {
				o_drop(o)
			}
			o.tool = v.tool
			out.events += {.Redraw}
		}
	case Toolbar:
		if v.action == .Undo || v.action == .Redo {
			if o.editable {
				o_drop(o)
				out.events += {.Redraw}
				if v.action == .Undo && o.nu > 0 {
					o.nu -= 1
					o.redo[o.nr] = o.shapes
					o.nr += 1
					o.shapes = o.undo[o.nu]
					out.events += {.Changed}
				} else if v.action == .Redo && o.nr > 0 {
					o.nr -= 1
					o.undo[o.nu] = o.shapes
					o.nu += 1
					o.shapes = o.redo[o.nr]
					out.events += {.Changed}
				}
			}
		}
	case Down:
		out.events += {.Request_Focus}
		if o.editable && o.tok == 0 {
			out.events += {.Redraw}
			o.counter += 1
			o.tok = o.counter
			o.start = v.position
			o.cur = v.position
			o.npts = 0
			if o.tool == .Pen {
				o_push_pen(o, v.position)
			}
		}
	case Move:
		if v.capture != 0 && v.capture == o.tok {
			o.cur = v.position
			if o.tool == .Pen {
				o_push_pen(o, v.position)
			}
			out.events += {.Redraw}
		}
	case Up:
		if v.capture != 0 && v.capture == o.tok {
			if o.tool == .Pen && (o.npts == 0 || o.pts[o.npts - 1] != v.position) {
				o_push_pen(o, v.position)
			}
			end := v.position
			s: O_Shape
			ok := false
			switch o.tool {
			case .Select:
			case .Pen:
				if o.npts >= 2 {
					s.tag = 0
					s.n = o.npts
					s.pts = o.pts
					ok = true
				}
			case .Rect, .Ellipse:
				if o.start.x != end.x && o.start.y != end.y {
					s.tag = o_tag(o.tool)
					s.a, s.b = o.start, end
					ok = true
				}
			case .Line, .Arrow:
				s.tag = o_tag(o.tool)
				s.a, s.b = o.start, end
				ok = true
			}
			o_drop(o)
			out.events += {.Redraw}
			if ok {
				o.undo[o.nu] = o.shapes
				o.nu += 1
				o.nr = 0
				o.shapes.items[o.shapes.n] = s
				o.shapes.n += 1
				o.next_id += 1
				out.events += {.Changed}
				out.added = true
			}
		}
	case Cancel, Focus_Lost:
		if o.tok != 0 {
			out.events += {.Redraw}
		}
		o_drop(o)
	case Set_Bounds, Set_Color:
	case nil:
	}
	return
}

o_matches :: proc(os: O_Shape, s: d.Shape) -> bool {
	switch k in s.kind {
	case d.Freehand:
		points := os.pts
		return os.tag == 0 && pts_equal(points[:os.n], k.points)
	case d.Rect:
		return os.tag == 1 && os.a == k.a && os.b == k.b
	case d.Ellipse:
		return os.tag == 2 && os.a == k.a && os.b == k.b
	case d.Line:
		return os.tag == 3 && os.a == k.a && os.b == k.b
	case d.Arrow:
		return os.tag == 4 && os.a == k.a && os.b == k.b
	case d.Text:
		return false
	}
	return false
}

lcg :: proc(s: ^u64) -> u64 {
	s^ = s^ * 6364136223846793005 + 1442695040888963407
	return s^ >> 33
}

@(test)
differential_against_naive_rust_oracle :: proc(t: ^testing.T) {
	seeds := [?]u64{1, 7, 12345, 99991, 424242, 31337, 5, 86}
	for seed0 in seeds {
		r: Rig
		setup(t, &r)
		o := new(Oracle)
		o.editable = true
		o.tool = r.doc.tool
		o.next_id = d.next_shape_id(&r.doc)
		seed := seed0
		for step in 0 ..< 400 {
			// keep the oracle's fixed arrays in range
			if o.shapes.n >= OMAX_SHAPES - 2 || o.nu >= OMAX_HIST - 2 || o.nr >= OMAX_HIST - 2 {
				break
			}
			pos := d.Pt{f32(lcg(&seed) % 50), f32(lcg(&seed) % 50)}
			cmd: Command
			switch lcg(&seed) % 12 {
			case 0:
				cmd = Set_Tool{d.Draw_Tool(1 + lcg(&seed) % 5)}
			case 1, 2:
				cmd = Down{.Left, pos}
			case 3, 4, 5:
				cmd = Move{o.tok, pos}
			case 6:
				cmd = Move{o.old, pos}
			case 7, 8:
				cmd = Up{.Left, o.tok, pos}
			case 9:
				cmd = Up{.Left, o.old, pos}
			case 10:
				switch lcg(&seed) % 4 {
				case 0:
					cmd = Toolbar{.Undo}
				case 1:
					cmd = Toolbar{.Redo}
				case 2:
					cmd = Cancel{}
				case:
					cmd = Focus_Lost{}
				}
			case:
				cmd = Set_Editable{lcg(&seed) % 4 != 0}
			}
			want := o_apply(o, cmd)
			got := dispatch(&r.c, cmd)
			testing.expectf(t, got.err == .None, "seed %d step %d: error %v", seed0, step, got.err)
			testing.expectf(t, got.events == want.events, "seed %d step %d: events %v want %v", seed0, step, got.events, want.events)
			testing.expectf(t, got.added_id.present == want.added, "seed %d step %d: added mismatch", seed0, step)
			if want.added {
				testing.expectf(t, got.added_id.value == o.next_id - 1, "seed %d step %d: id %d want %d", seed0, step, got.added_id.value, o.next_id - 1)
			}
			s := state(&r.c)
			testing.expectf(t, (s.left != 0) == (o.tok != 0), "seed %d step %d: left capture", seed0, step)
			if o.tok != 0 {
				testing.expectf(t, s.left == o.tok, "seed %d step %d: token %d want %d", seed0, step, s.left, o.tok)
				if o.tool == .Pen {
					testing.expectf(t, pts_equal(s.path, o.pts[:o.npts]), "seed %d step %d: path", seed0, step)
				}
			}
			shapes := d.shapes(&r.doc)
			ok := len(shapes) == o.shapes.n
			if ok {
				for i in 0 ..< o.shapes.n {
					ok &&= o_matches(o.shapes.items[i], shapes[i])
				}
			}
			testing.expectf(t, ok, "seed %d step %d: shape list differs", seed0, step)
			u, rd := d.history_depths(&r.doc)
			testing.expectf(t, u == o.nu && rd == o.nr, "seed %d step %d: depths %d/%d want %d/%d", seed0, step, u, rd, o.nu, o.nr)
			testing.expectf(t, d.next_shape_id(&r.doc) == o.next_id, "seed %d step %d: next id", seed0, step)
			if !ok {
				break
			}
		}
		free(o)
		teardown(&r)
	}
}

// ---------------------------------------------------------------------------
// Boundary

@(test)
boundary_nonfinite_positions_per_axis_keep_gesture_retryable :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	use_tool(t, &r, .Line)
	send(t, &r.c, Down{.Left, A})
	tok := state(&r.c).left
	bad := [?]d.Pt{{nan_f32(), 1}, {1, nan_f32()}, {inf_f32(), 1}, {1, -inf_f32()}}
	for p in bad {
		before := snap(&r)
		for cmd in ([]Command{Move{tok, p}, Up{.Left, tok, p}, Down{.Middle, p}}) {
			res := dispatch(&r.c, cmd)
			testing.expect_value(t, res.err, d.Error.Invalid_Data)
			testing.expect(t, res.events == {}, "error must not report events")
			testing.expect(t, !res.added_id.present, "error must not report an id")
			same(t, before, snap(&r))
		}
	}
	up := send(t, &r.c, Up{.Left, tok, B})
	testing.expect(t, up.added_id.present, "retry after rejected samples must still commit")
	testing.expect_value(t, shape_count(&r), 1)
	u, rd := d.history_depths(&r.doc)
	testing.expect_value(t, u, 1)
	testing.expect_value(t, rd, 0)
	// A second release with the same token cannot add again.
	again := send(t, &r.c, Up{.Left, tok, B})
	testing.expect(t, again == Result{}, "repeated release must be silent")
	testing.expect_value(t, shape_count(&r), 1)
}

@(test)
boundary_degenerate_and_overflowing_bounds_are_rejected :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r)
	defer teardown(&r)
	big := f32(3.0e38)
	bad := [?]Bounds {
		{{0, 0}, {0, 10}},
		{{0, 0}, {10, 0}},
		{{0, 0}, {-1, 10}},
		{{big, 0}, {big, 10}},
		{{0, -big}, {10, -big}},
		{{nan_f32(), 0}, {10, 10}},
		{{0, 0}, {10, inf_f32()}},
		{{1.0e8, 0}, {1, 10}}, // far edge equals origin after rounding
	}
	for b in bad {
		before := snap(&r)
		res := dispatch(&r.c, Set_Bounds{{true, b}})
		testing.expectf(t, res.err == .Invalid_Data, "bounds %v accepted", b)
		same(t, before, snap(&r))
	}
	// Clearing is always allowed and silent.
	res := send(t, &r.c, Set_Bounds{})
	testing.expect(t, res == Result{}, "clearing bounds must be silent")
}

@(test)
boundary_conversion_matches_independent_formula :: proc(t: ^testing.T) {
	r: Rig
	setup(t, &r, false)
	defer teardown(&r)
	r.doc.camera = d.Canvas_Camera{3, -5, 2}
	// Rebind so no external write happens during a binding.
	destroy(&r.c)
	testing.expect_value(t, init(&r.c, &r.doc, true), d.Error.None)
	send(t, &r.c, Set_Bounds{{true, Bounds{{100, 50}, {200, 200}}}})
	cases := [?]struct {
		window, want: d.Pt,
	}{{{112.5, 42}, {9.25, -9}}, {{100, 50}, {3, -5}}, {{300, 250}, {103, 95}}, {{0, 0}, {-47, -30}}}
	for cs in cases {
		got, ok := world(&r.c, cs.window)
		testing.expect(t, ok, "conversion failed")
		// local / zoom + pan, in f32, written independently
		lx := cs.window.x - 100
		ly := cs.window.y - 50
		ex := lx / 2 + 3
		ey := ly / 2 + (-5)
		testing.expect_value(t, got.x, ex)
		testing.expect_value(t, got.y, ey)
		testing.expect_value(t, got, cs.want)
	}
}

// ---------------------------------------------------------------------------
// Allocation sweep: fail every allocation of a whole gesture, controller and
// document sharing one failing allocator.

@(test)
allocation_sweep_over_whole_pen_gesture :: proc(t: ^testing.T) {
	// The setup gesture pre-warms the point buffer (8) and the store lists, so
	// only the allocations after it can fail: the two point-buffer growths and
	// the point clone inside the drawing add, that is n = 1, 2, 3.
	failing_runs := 0
	for n in 1 ..= 40 {
		f := Fail_Alloc{inner = context.allocator}
		a := fail_allocator(&f)
		r: Rig
		setup(t, &r, true, a, a)
		// one earlier shape so a redo branch exists to be pruned
		drag(t, &r, A, B)
		send(t, &r.c, Toolbar{.Undo})
		use_tool(t, &r, .Pen)
		f.count = 0
		f.fail_at = n

		cmds: [dynamic]Command
		defer delete(cmds)
		append(&cmds, Down{.Left, A})
		for i in 1 ..= 20 {
			append(&cmds, Move{0, d.Pt{f32(i), f32(i % 7)}})
		}
		append(&cmds, Up{.Left, 0, d.Pt{30, 30}})

		tok: u64
		failed := false
		for &cmd, i in cmds {
			#partial switch &v in cmd {
			case Move:
				v.capture = tok
			case Up:
				v.capture = tok
			}
			before := snap(&r)
			res := dispatch(&r.c, cmd)
			if res.err != .None {
				failed = true
				testing.expect_value(t, res.err, d.Error.Out_Of_Memory)
				testing.expect(t, res.events == {}, "failed command reported events")
				same(t, before, snap(&r))
				f.fail_at = 0 // allocator healthy again: identical retry
				res = dispatch(&r.c, cmd)
				testing.expectf(t, res.err == .None, "retry of command %d failed with %v", i, res.err)
			}
			if i == 0 {
				tok = state(&r.c).left
				testing.expect(t, tok != 0, "down must acquire")
			}
		}
		if failed {
			failing_runs += 1
		}
		testing.expect_value(t, shape_count(&r), 1)
		u, rd := d.history_depths(&r.doc)
		testing.expect_value(t, u, 1)
		testing.expect_value(t, rd, 0)
		pts := kind_points(d.shapes(&r.doc)[0])
		testing.expect_value(t, len(pts), 22)
		testing.expect_value(t, pts[len(pts) - 1], d.Pt{30, 30})
		teardown(&r)
		testing.expect_value(t, f.always_fail, false)
	}
	testing.expect(t, failing_runs >= 3, "the sweep must inject at least the three growth and clone failures")
}
