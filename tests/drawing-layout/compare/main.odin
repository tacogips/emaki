package main

// Frozen-versus-production comparison for odin/drawing_window layout_compute.
//
// check.py stages this file as <run>/mirror/driver/main.odin next to <run>/mirror/fixture
// (the hash-checked frozen layout with only its package line renamed) and builds it with
// -collection:prod=<checkout or isolated copy>/odin. The expected side is the frozen
// implementation only; stimuli come from independent constants below. Every field is
// compared as raw bits. No epsilon, no tolerance.
//
//   driver compare            full frozen comparison, exit 0 only if every check agrees
//   driver witness            only the semantic-mutant witness (pred(1098) x 720)
//   driver vectors <file>     print production output for `key wbits hbits` lines (Lean join)

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import ref "../fixture"
import prod "prod:drawing_window"

CTLS :: 16

Group :: struct {
	name:       string,
	cases:      int,
	checks:     int,
	hit_checks: int,
	mismatches: int,
}

groups: [32]Group
ngroups: int
cur: ^Group
total_mismatches: int
display_resizes: int
display_skipped: int

begin_group :: proc(name: string) {
	groups[ngroups] = Group {
		name = name,
	}
	cur = &groups[ngroups]
	ngroups += 1
}

bits :: proc(f: f64) -> u64 {
	return transmute(u64)f
}

nextup :: proc(x: f64) -> f64 {
	if x == 0 {
		return transmute(f64)u64(1)
	}
	u := transmute(u64)x
	return transmute(f64)(x > 0 ? u + 1 : u - 1)
}

nextdown :: proc(x: f64) -> f64 {
	if x == 0 {
		return -transmute(f64)u64(1)
	}
	u := transmute(u64)x
	return transmute(f64)(x > 0 ? u - 1 : u + 1)
}

bu :: proc(b: bool) -> u64 {
	return b ? 1 : 0
}

report :: proc(w, h: f64, field: string, idx: int, exp, act: u64) {
	cur.mismatches += 1
	total_mismatches += 1
	if total_mismatches <= 25 {
		fmt.printfln(
			"MISMATCH group=%s case=%d w=%016x h=%016x field=%s index=%d expected=%016x actual=%016x",
			cur.name,
			cur.cases,
			bits(w),
			bits(h),
			field,
			idx,
			exp,
			act,
		)
	}
}

chk :: proc(w, h: f64, field: string, idx: int, exp, act: u64) {
	cur.checks += 1
	if exp != act {
		report(w, h, field, idx, exp, act)
	}
}

chkf :: proc(w, h: f64, field: string, idx: int, exp, act: f64) {
	chk(w, h, field, idx, bits(exp), bits(act))
}

chk32 :: proc(w, h: f64, field: string, idx: int, exp, act: f32) {
	chk(w, h, field, idx, u64(transmute(u32)exp), u64(transmute(u32)act))
}

fname :: proc(name, suffix: string) -> string {
	s, _ := strings.concatenate({name, suffix}, context.temp_allocator)
	return s
}

cmp_box :: proc(w, h: f64, name: string, idx: int, a: prod.Box, b: ref.Box) {
	chkf(w, h, fname(name, ".x"), idx, b.x, a.x)
	chkf(w, h, fname(name, ".y"), idx, b.y, a.y)
	chkf(w, h, fname(name, ".w"), idx, b.w, a.w)
	chkf(w, h, fname(name, ".h"), idx, b.h, a.h)
}

cmp_bounds :: proc(w, h: f64, a: prod.Layout, b: ref.Layout) {
	a, b := a, b
	pa := prod.canvas_bounds(&a)
	pb := ref.canvas_bounds(&b)
	chk(w, h, "bounds.present", 0, bu(pb.present), bu(pa.present))
	chk32(w, h, "bounds.origin.x", 0, pb.value.origin.x, pa.value.origin.x)
	chk32(w, h, "bounds.origin.y", 0, pb.value.origin.y, pa.value.origin.y)
	chk32(w, h, "bounds.size.x", 0, pb.value.size.x, pa.value.size.x)
	chk32(w, h, "bounds.size.y", 0, pb.value.size.y, pa.value.size.y)
}

// Field-for-field comparison of one stored layout. The frozen value is the expectation.
cmp_layout :: proc(w, h: f64, a: prod.Layout, b: ref.Layout) {
	chkf(w, h, "size.w", 0, b.size[0], a.size[0])
	chkf(w, h, "size.h", 1, b.size[1], a.size[1])
	chk(w, h, "valid", 0, bu(b.valid), bu(a.valid))
	for i in 0 ..< CTLS {
		cmp_box(w, h, "cell", i, a.cells[i], b.cells[i])
		chk(w, h, "visible", i, bu(b.visible[i]), bu(a.visible[i]))
		ax, ay := prod.cell_center(a.cells[i])
		bx, by := ref.cell_center(b.cells[i])
		chkf(w, h, "center.x", i, bx, ax)
		chkf(w, h, "center.y", i, by, ay)
	}
	chk(w, h, "rows", 0, u64(b.rows), u64(a.rows))
	cmp_box(w, h, "status", 0, a.status, b.status)
	chkf(w, h, "toolbar_h", 0, b.toolbar_h, a.toolbar_h)
	cmp_box(w, h, "canvas", 0, a.canvas, b.canvas)
	chk(w, h, "canvas_valid", 0, bu(b.canvas_valid), bu(a.canvas_valid))
	cmp_bounds(w, h, a, b)
}

cmp_hit :: proc(w, h: f64, a: ^prod.Layout, b: ^ref.Layout, x, y: f64) {
	ca, oka := prod.layout_hit(a, x, y)
	cb, okb := ref.layout_hit(b, x, y)
	chk(w, h, "hit.ok", 0, bu(okb), bu(oka))
	chk(w, h, "hit.ctl", 0, u64(int(cb)), u64(int(ca)))
	chk(w, h, "in_canvas", 0, bu(ref.layout_in_canvas(b, x, y)), bu(prod.layout_in_canvas(a, x, y)))
	chk(w, h, "point_ok", 0, bu(ref.point_ok(x, y)), bu(prod.point_ok(x, y)))
	chk(w, h, "point_ok.x", 0, bu(ref.point_ok(x, 0)), bu(prod.point_ok(x, 0)))
	chk(w, h, "point_ok.y", 0, bu(ref.point_ok(0, y)), bu(prod.point_ok(0, y)))
	cur.hit_checks += 1
}

edges :: proc(lo, extent: f64) -> [7]f64 {
	hi := lo + extent
	return {lo, nextdown(lo), nextup(lo), hi, nextdown(hi), nextup(hi), lo + extent / 2}
}

// Probe points from the frozen boxes: centers, corners, every edge and its neighbors with
// the other axis both inside and on edges, plus gaps and out-of-range pointer values.
cmp_hits :: proc(w, h: f64, a: prod.Layout, b: ref.Layout) {
	a, b := a, b
	boxes: [CTLS + 2]ref.Box
	for i in 0 ..< CTLS {
		boxes[i] = b.cells[i]
	}
	boxes[CTLS] = b.canvas
	boxes[CTLS + 1] = b.status
	for bx in boxes {
		xs := edges(bx.x, bx.w)
		ys := edges(bx.y, bx.h)
		for x in xs {
			for y in ys {
				cmp_hit(w, h, &a, &b, x, y)
			}
		}
		// gaps just outside the box
		cmp_hit(w, h, &a, &b, bx.x + bx.w + 3, bx.y + bx.h / 2)
		cmp_hit(w, h, &a, &b, bx.x - 3, bx.y + bx.h / 2)
	}
	extras := [?]f64{0, math.copy_sign(0.0, -1), -1, 1e7, nextdown(1e7), nextup(1e7), -1e7, nextup(-1e7), nextdown(-1e7), math.inf_f64(1), math.inf_f64(-1), math.nan_f64(), 1e300}
	for x in extras {
		for y in extras {
			cmp_hit(w, h, &a, &b, x, y)
		}
	}
}

check_case :: proc(w, h: f64, hits: bool) {
	cur.cases += 1
	a := prod.layout_compute(w, h)
	b := ref.layout_compute(w, h)
	cmp_layout(w, h, a, b)
	if hits {
		cmp_hits(w, h, a, b)
	}
	free_all(context.temp_allocator)
}

// ---- stimuli -------------------------------------------------------------------------------

CELL_W := [CTLS]f64{56, 56, 56, 56, 56, 56, 74, 74, 74, 68, 68, 68, 68, 54, 54, 54}

// Offsets from a threshold: 0, ±1/256, ±1/512, ±1/2, ±1/4.
DELTAS := [9]f64{0, 1.0 / 256, -1.0 / 256, 1.0 / 512, -1.0 / 512, 0.5, -0.5, 0.25, -0.25}

WIDTH_EXTRAS := [?]int{16, 1098, 61, 62, 63, 64, 71, 72, 75, 76, 81, 82}

// Every threshold T generates predecessor, center and successor of T + delta.
for_centers :: proc(t: f64, f: proc(v: f64, ctx: rawptr), ctx: rawptr) {
	for d in DELTAS {
		c := t + d
		f(nextdown(c), ctx)
		f(c, ctx)
		f(nextup(c), ctx)
	}
}

Width_Ctx :: struct {
	h:    f64,
	hits: bool,
}

on_width :: proc(v: f64, ctx: rawptr) {
	c := (^Width_Ctx)(ctx)
	check_case(v, c.h, c.hits)
}

Height_Ctx :: struct {
	w:    f64,
	thr:  int,
	hits: bool,
}

// Reached rows and the canvas_valid sides observed at each row's actual canvas start
// (thr == 40 + 36 * rows), indexed [rows][canvas_valid].
height_seen: [17][2]int

on_height :: proc(v: f64, ctx: rawptr) {
	c := (^Height_Ctx)(ctx)
	l := prod.layout_compute(c.w, v)
	if l.valid && l.rows >= 1 && l.rows <= 16 && 40 + 36 * l.rows == c.thr && f64(l.toolbar_h) == f64(c.thr) {
		height_seen[l.rows][int(bu(l.canvas_valid))] += 1
	}
	check_case(c.w, v, c.hits)
}

// All contiguous runs: distinct run widths L (including internal gaps).
run_widths :: proc() -> (ls: [dynamic]int, count: int) {
	for i in 0 ..< CTLS {
		sum := 0
		for j in i ..< CTLS {
			sum += int(CELL_W[j])
			if j > i {
				sum += 6
			}
			count += 1
			found := false
			for l in ls {
				if l == sum {
					found = true
					break
				}
			}
			if !found {
				append(&ls, sum)
			}
		}
	}
	return
}

width_thresholds :: proc() -> (ts: [dynamic]int) {
	ls, _ := run_widths()
	defer delete(ls)
	add :: proc(ts: ^[dynamic]int, v: int) {
		for t in ts^ {
			if t == v {
				return
			}
		}
		append(ts, v)
	}
	for l in ls {
		add(&ts, l + 16)
		add(&ts, l + 8)
	}
	for e in WIDTH_EXTRAS {
		add(&ts, e)
	}
	return
}

DIRECTED_WIDTHS := [?]f64{1100, 1098, 700, 500, 360, 280, 240, 200, 180, 166, 160, 150, 138, 132, 64}

special_values :: proc() -> [dynamic]f64 {
	vs: [dynamic]f64
	append(&vs, 0, math.copy_sign(0.0, -1), -1, -1e-300, -0.5, math.inf_f64(1), math.inf_f64(-1))
	append(&vs, transmute(f64)u64(0x7FF8000000000000), transmute(f64)u64(0xFFF8000000000000))
	append(&vs, transmute(f64)u64(0x7FF8000000001234), transmute(f64)u64(0xFFF8000000000001))
	append(&vs, transmute(f64)u64(1), 1e-6, 1e300, max(f64), 1e7 + 1, 2e7, 1e9)
	for c in ([?]f64{1.0 / 512, 1.0 / 256, 1, 2, 8388608, 8388609, 1e7}) {
		append(&vs, nextdown(c), c, nextup(c))
	}
	return vs
}

run_compare :: proc() {
	// Witness first: the designated semantic probe.
	begin_group("witness")
	check_case(nextdown(1098), 720, true)

	begin_group("defaults")
	for size in ([?][2]f64{{1100, 720}, {360, 240}}) {
		check_case(size[0], size[1], true)
	}

	begin_group("dense")
	for wi in 1 ..= 1200 {
		for q in ([?]f64{0, 0.25, 0.5, 0.75}) {
			for hv in ([?]f64{1, 240, 720}) {
				check_case(f64(wi) + q, hv, false)
			}
		}
	}

	begin_group("width_decisions")
	ts := width_thresholds()
	defer delete(ts)
	for t in ts {
		for hv in ([?]f64{720, 240}) {
			ctx := Width_Ctx {
				h = hv,
			}
			for_centers(f64(t), on_width, &ctx)
		}
	}

	begin_group("height_decisions")
	for wv in DIRECTED_WIDTHS {
		for r in 1 ..= 16 {
			ctx := Height_Ctx {
				w   = wv,
				thr = 40 + 36 * r,
			}
			for_centers(f64(40 + 36 * r), on_height, &ctx)
		}
	}
	for r in 1 ..= 16 {
		fmt.printfln("HEIGHT rows=%d canvas_invalid=%d canvas_valid=%d", r, height_seen[r][0], height_seen[r][1])
	}

	begin_group("domain")
	vs := special_values()
	defer delete(vs)
	for v in vs {
		check_case(v, 720, true)
		check_case(1100, v, true)
		check_case(v, v, true)
		check_case(v, 1, false)
		check_case(1, v, false)
	}
	check_case(1e-6, 720, true)

	begin_group("hits")
	hit_sizes := [?][2]f64 {
		{1100, 720},
		{360, 240},
		{64, 720},
		{1, 1},
		{1098, 720},
		{nextdown(1098), 720},
		{700, 500},
		{1e-6, 720},
		{1e7, 1e7},
		{100, 76},
		{1100, 76.25},
		{1100, 75.75},
		{360, 184},
		{360, 184.25},
		{360, 183.75},
		{16, 100},
		{15.5, 100},
		{200, 300},
	}
	for size in hit_sizes {
		check_case(size[0], size[1], true)
	}

	display_group()
}

display_group :: proc() {
	begin_group("display")
	sizes := [?][2]f64 {
		{1100, 720},
		{700, 500},
		{360, 240},
		{1098, 720},
		{nextdown(1098), 720},
		{nextup(1098), 720},
		{1090, 720},
		{nextdown(1090), 720},
		{1100, 76},
		{1100, nextdown(76)},
		{1100, nextup(76)},
		{1100, 76.25},
		{360, 184},
		{360, nextdown(184)},
		{360, nextup(184)},
		{360, 184.25},
		{360, 183.75},
		{64, 100},
	}
	rev := u64(1)
	for size in sizes {
		// One host per size: a controller refusal of the canvas bounds is terminal for a host
		// (failed), and the frozen layout predicts it, so later sizes must not inherit it.
		h, ok := prod.host_make_demo(false)
		if !ok {
			report(size[0], size[1], "host_make_demo", 0, 1, 0)
			continue
		}
		frozen_pre := ref.layout_compute(size[0], size[1])
		fb := ref.canvas_bounds(&frozen_pre)
		// The controller's rule: f32 end points must strictly advance past the origin.
		refused := false
		if fb.present {
			v := fb.value
			refused = !(v.size.x > 0) || !(v.size.y > 0) || !(v.origin.x + v.size.x > v.origin.x) || !(v.origin.y + v.size.y > v.origin.y)
		}
		at_two: prod.Layout
		for scale in ([2]f64{2, 1}) {
			cur.cases += 1
			m := prod.HEADLESS_METRICS
			m.width, m.height, m.scale = size[0], size[1], scale
			m.pixel_w = max(1, int(math.round(size[0] * scale)))
			m.pixel_h = max(1, int(math.round(size[1] * scale)))
			rev += 1
			m.revision = rev
			chk(size[0], size[1], "display.metrics_changed", 0, 1, bu(!prod.metrics_same(h.metrics, m)))
			before := h.layout_rev
			prod.host_resize(nil, h, m)
			display_resizes += 1
			chk(size[0], size[1], "display.failed", 0, bu(refused), bu(h.failed))
			chk(size[0], size[1], "display.have_metrics", 0, 1, bu(h.have_metrics))
			chk(size[0], size[1], "display.metrics_stored", 0, 1, bu(h.metrics == m))
			chk(size[0], size[1], "display.layout_rev", 0, u64(before + 1), u64(h.layout_rev))
			frozen := ref.layout_compute(size[0], size[1])
			stored := h.layout
			cmp_layout(size[0], size[1], stored, frozen)
			cmp_hits(size[0], size[1], stored, frozen)
			if refused {
				// Terminal for this host: run the scale-1 attempt on a fresh host so every
				// comparison still executes; only the controller-bounds check is gated.
				if scale == 2 {
					at_two = stored
					prod.host_free(h)
					h, ok = prod.host_make_demo(false)
					if !ok {
						report(size[0], size[1], "host_make_demo", 0, 1, 0)
						break
					}
				} else {
					chk(size[0], size[1], "display.scale_independent", 0, 1, bu(at_two == stored))
				}
				continue
			}
			// The controller sees the frozen canvas bounds.
			pb := ref.canvas_bounds(&frozen)
			cb := prod.host_ctrl(h).bounds
			chk(size[0], size[1], "display.ctrl.present", 0, bu(pb.present), bu(cb.present))
			if pb.present && cb.present {
				chk32(size[0], size[1], "display.ctrl.origin.x", 0, pb.value.origin.x, cb.value.origin.x)
				chk32(size[0], size[1], "display.ctrl.origin.y", 0, pb.value.origin.y, cb.value.origin.y)
				chk32(size[0], size[1], "display.ctrl.size.x", 0, pb.value.size.x, cb.value.size.x)
				chk32(size[0], size[1], "display.ctrl.size.y", 0, pb.value.size.y, cb.value.size.y)
			}
			if scale == 2 {
				at_two = stored
			} else {
				chk(size[0], size[1], "display.scale_independent", 0, 1, bu(at_two == stored))
			}
		}
		if h != nil {
			prod.host_free(h)
		}
	}
}

// ---- Lean join -------------------------------------------------------------------------------

run_vectors :: proc(path: string) -> int {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintfln("cannot read %s", path)
		return 2
	}
	defer delete(data)
	n := 0
	text := string(data)
	for line in strings.split_lines(text) {
		if len(line) == 0 {
			continue
		}
		parts := strings.split(line, " ")
		if len(parts) != 3 {
			fmt.eprintfln("bad vector line: %s", line)
			return 2
		}
		wb, ok1 := strconv.parse_u64_of_base(parts[1], 16)
		hb, ok2 := strconv.parse_u64_of_base(parts[2], 16)
		if !ok1 || !ok2 {
			fmt.eprintfln("bad vector bits: %s", line)
			return 2
		}
		w, h := transmute(f64)wb, transmute(f64)hb
		l := prod.layout_compute(w, h)
		sb: strings.Builder
		strings.builder_init(&sb)
		if !l.valid {
			fmt.sbprintf(&sb, "P|%s|invalid", parts[0])
		} else {
			fmt.sbprintf(
				&sb,
				"P|%s|valid|%d|%v|%v|%v|%016x|%016x|",
				parts[0],
				l.rows,
				l.status.y,
				l.toolbar_h,
				bu(l.canvas_valid),
				bits(l.canvas.h),
				bits(l.status.w),
			)
			for i in 0 ..< CTLS {
				c := l.cells[i]
				row := (c.y - 8) / 36
				if i > 0 {
					strings.write_string(&sb, ",")
				}
				fmt.sbprintf(&sb, "%v:%v:%d", row, c.x, int(bu(l.visible[i])))
			}
		}
		fmt.println(strings.to_string(sb))
		strings.builder_destroy(&sb)
		delete(parts)
		n += 1
	}
	fmt.printfln("PEND|%d", n)
	return 0
}

main :: proc() {
	mode := len(os.args) > 1 ? os.args[1] : "compare"
	switch mode {
	case "vectors":
		if len(os.args) < 3 {
			os.exit(2)
		}
		os.exit(run_vectors(os.args[2]))
	case "witness":
		begin_group("witness")
		check_case(nextdown(1098), 720, true)
	case "compare":
		run_compare()
	case:
		fmt.eprintfln("unknown mode %s", mode)
		os.exit(2)
	}
	cases := 0
	for i in 0 ..< ngroups {
		g := groups[i]
		cases += g.cases
		fmt.printfln("GROUP name=%s cases=%d checks=%d hit_checks=%d mismatches=%d", g.name, g.cases, g.checks, g.hit_checks, g.mismatches)
	}
	fmt.printfln("TOTAL groups=%d cases=%d mismatches=%d display_resizes=%d display_skipped=%d", ngroups, cases, total_mismatches, display_resizes, display_skipped)
	if total_mismatches == 0 {
		fmt.println("END compare PASS")
		os.exit(0)
	}
	fmt.println("END compare FAIL")
	os.exit(1)
}
