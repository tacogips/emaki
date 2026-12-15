package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import strip "../../odin/strip"
import l "../../odin/strip_layout"

number :: proc(s: string) -> f64 {
	v, ok := strconv.parse_f64(s)
	assert(ok)
	return v
}

// The archived implementation uses f32 while the Odin integrator uses f64.
// Always compare discrete state exactly, allowing only subpixel drift in motion.
check :: proc(row, field: string, actual, limit: f64, peak: ^f64) {
	delta := abs(number(field) - actual)
	if !(delta <= limit) {
		fmt.eprintfln("row %s, expected %s, got %.9f", row, field, actual)
		os.exit(1)
	}
	peak^ = max(peak^, delta)
}

main :: proc() {
	assert(len(os.args) == 2)
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	storage: l.Layout
	assert(l.layout_init(&storage, {columns = 8, panes = 8, stack = 8, weights = 8}) == .Ok)
	defer l.layout_destroy(&storage)
	work := l.layout_stack_work(&storage)
	weights := [5]f64{0.25,1,3,9,0.5}
	sizes := [8]f64{0,79,160,164,256,390,740,2000}
	offsets := [5]f64{-500,-30,0,45,500}
	intervals := [4]f64{0.008,0.016,0.033,0.1}
	cam: l.Camera
	views, stacks, ticks := 0, 0, 0
	view_error: f64
	stack_error, pos_error, velocity_error: f64
	for row in rows {
		if row == "" {continue}
		f := strings.split(row, " ")
		defer delete(f)
		i := int(number(f[1]))
		switch f[0] {
		case "stack":
			n := i % 8
			assert(i == stacks && len(f) == 3+2*n)
			w, heights, dragged: [8]f64
			for k in 0..<n {
				w[k] = weights[(k+i/17)%5]
			}
			h := sizes[i/8%8]
			dy := offsets[i/3%5]
			k := (i/13)%max(1,n)
			join, status := l.join_weight(w[:n])
			assert(status == .Ok)
			check(row, f[2], join, 0.00001, &stack_error)
			assert(l.stack_heights(w[:n], h, heights[:n], work) == .Ok)
			assert(l.drag_divider(w[:n], k, dy, h, dragged[:n], work) == .Ok)
			for j in 0..<n {
				check(row, f[3+j], heights[j], 0.0003, &stack_error)
				check(row, f[3+n+j], dragged[j], 0.00001, &stack_error)
			}
			stacks += 1
		case "spring":
			j := int(number(f[2]))
			assert(len(f) == 6 && i == ticks/96 && j == ticks%96)
			switch j {
			case 0:
				assert(l.camera_set_position(&cam, {whole = 25}) == .Ok)
				assert(l.camera_retarget(&cam, {whole = i128(100*i)}) == .Ok)
			case 12: assert(l.camera_retarget(&cam, {whole = 31}) == .Ok)
			case 48: assert(l.camera_set_position(&cam, {whole = 149}) == .Ok)
			case 54: assert(l.camera_retarget(&cam, {whole = 855}) == .Ok)
			}
			dt := intervals[(j+i)%4]
			assert(l.camera_step(&cam, dt) == .Ok)
			p, ok := l.camera_position(cam)
			assert(ok && l.camera_settled(cam) == (f[3] == "1"))
			check(row, f[4], f64(p.whole)+p.frac, 0.001, &pos_error)
			check(row, f[5], cam.velocity, 0.02, &velocity_error)
			ticks += 1
		case "view":
			assert(views == i)
			check_view(row, f, i, &view_error, &storage)
			views += 1
		case: panic("invalid reference row")
		}
	}
	fmt.printfln("Matched %d overview, tier and snap rows. Peak coordinate error %.8f", views, view_error)
	assert(views == 512 && stacks == 512 && ticks == 3072)
	fmt.printfln("Matched %d stacks and %d spring ticks. Peak errors %.8f / %.8f / %.8f", stacks, ticks, stack_error, pos_error, velocity_error)
}

check_view :: proc(row: string, f: []string, i: int, peak: ^f64, storage: ^l.Layout) {
	widths := [?]u64{73,300,811,1440}
	positions := [?]u64{0,92,100,250,495,714,1200,4000}
	zooms := [?]u32{25,45,80,100}
	n := i%8
	viewport := widths[i/8%4]
	cam := positions[i/64]
	zoom := zooms[i/11%4]
	s: strip.Strip
	assert(strip.init(&s, {gap = u64(i/32%2)*9, min_width = 1}) == .Ok)
	defer strip.release(&s)
	for j in 0..<n {
		cmd := strip.cmd_insert_column_after(u64(j), strip.fixed_width(u64(93+31*(j%4))))
		assert(strip.apply(&s, cmd, viewport).status == .Ok)
	}
	cols: [8]l.Overview_Column
	visible: [8]u64
	tiers: [8]l.Tier
	nc, nv, extent, status := l.overview_geometry(&s, viewport, zoom, cam, cols[:], visible[:])
	assert(status == .Ok && nc == n && len(f) == 4+4*n)
	nt, ts := l.column_tiers(&s, viewport, cam, cam+viewport, u64(i/7%4), tiers[:])
	assert(ts == .Ok && nt == n)
	target, ss := l.snap_target(&s, viewport, l.pos_from_u64(cam))
	assert(ss == .Ok)
	check(row, f[2], f64(target), 0, peak)
	check(row, f[3], f64(extent), 0, peak)
	idx := 0
	for j in 0..<n {
		start := 4+4*j
		check(row, f[start], f64(tiers[j]), 0, peak)
		shown := idx < nv && visible[idx] == u64(j)
		assert(shown == (f[start+1] == "1"))
		if shown {idx += 1}
		check(row, f[start+2], cols[j].x, 0.0003, peak)
		check(row, f[start+3], cols[j].w, 0.0003, peak)
	}
	assert(idx == nv)
	l.layout_reset(storage)
	p := l.pos_from_u64(cam)
	input := l.Frame_Input{
		viewport = viewport, height = 600, overscan = u64(i/7%4),
		camera = {target = p}, has_snap = true, snap = p, overview = p,
	}
	normal := checked_frame(storage, &s, input)
	assert(!normal.overview && len(normal.columns) == n && len(normal.panes) == n)
	assert(normal.snap_index == target)
	for j in 0..<n {
		assert(normal.columns[j].tier == tiers[j] && normal.panes[j].tier == tiers[j])
	}
	assert(strip.apply(&s, strip.cmd_toggle_overview(zoom), viewport).status == .Ok)
	ov := checked_frame(storage, &s, input)
	assert(ov.overview && len(ov.visible) == nv && len(ov.panes) == n)
	for j in 0..<nv {assert(ov.visible[j] == visible[j])}
	for j in 0..<n {
		assert(abs(ov.panes[j].display.x-cols[j].x) < 1e-8)
		assert(abs(ov.panes[j].display.w-cols[j].w) < 1e-8)
	}
	// Both the live frame and previous bank survive the handoff.
	for j in 0..<n {assert(normal.columns[j].tier == tiers[j])}
}

checked_frame :: proc(storage: ^l.Layout, s: ^strip.Strip, input: l.Frame_Input) -> l.Frame_Result {
	context.allocator = runtime.panic_allocator()
	context.temp_allocator = runtime.panic_allocator()
	result := l.frame(storage, s, input)
	assert(result.status == .Ok)
	return result
}
