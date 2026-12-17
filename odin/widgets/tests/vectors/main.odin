package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import w "emaki:widgets"

require :: proc(ok: bool) {
	if !ok {os.exit(2)}
}

ticks :: proc(value: f32) -> i64 {
	require(abs(value) <= 131072 && f32(i64(value*64)) == value*64)
	return i64(value*64)
}

run :: proc(a: [15]i64) {
	s: w.State
	require(w.init(&s, context.allocator) == .None)
	defer w.close(&s)
	items := [2]w.Item{w.button(0xffff_ffff_ffff_ffff, "first", 0), w.button(2, "second", 0xffff_ffff_ffff_ffff)}
	metrics := [2]w.Metric{{f64(a[3])/64, 0}, {f64(a[4])/64, f64(a[5])/64}}
	n, scale := int(a[6]), int(a[11])
	require(n >= 0 && n <= 2 && (scale == 1 || scale == 2))
	rows := [1]w.Row{w.toolbar({f64(a[1])/64, f64(a[2])/64},
		{f64(a[7])/64, f64(a[8])/64, f64(a[9])/64, f64(a[10])/64}, items[:n])}
	err := w.stage(&s, {64,32}, scale, rows[:], metrics[:n])
	fmt.print(a[0], err)
	if err != .None {
		fmt.println()
		return
	}
	_, pub := w.publish(&s)
	require(pub == .None)
	fmt.printf(" %d", w.box_count(&s))
	for i in 0..<w.box_count(&s) {
		b, ok := w.box(&s, i)
		require(ok)
		r := b.rect
		l, t := ticks(b.bounds.x0), ticks(b.bounds.y0)
		right, bottom := ticks(b.bounds.x1), ticks(b.bounds.y1)
		fmt.printf(" %d %d %d %d %d %v %d %d %d %d %d %d %d %d",
			b.id, ticks(r.left), ticks(r.top), ticks(r.left+r.width), ticks(r.top+r.height),
			b.visible, l, t, right, bottom, w.edge_to_pixel(l, scale, 64*scale),
			w.edge_to_pixel(t, scale, 32*scale), w.edge_to_pixel(right, scale, 64*scale),
			w.edge_to_pixel(bottom, scale, 32*scale))
	}
	x, y := f32(a[12])/64, f32(a[13])/64
	_, down := w.event(&s, {.Down, {x,y}})
	require(down == .None)
	pick := w.inspect(&s).armed
	switch a[14] {
	case 0:
	case 1:
		_, cancel := w.event(&s, {.Cancel, {}})
		require(cancel == .None)
	case 2:
		for &item in items {item.action = 1}
		require(w.stage(&s, {64,32}, scale, rows[:], metrics[:n]) == .None)
		_, replaced := w.publish(&s)
		require(replaced == .None)
	case 3: x = 65
	case 4: require(w.stage(&s, {64,32}, 0, rows[:], metrics[:n]) == .Invalid_Scale)
	case: os.exit(2)
	}
	arm := w.inspect(&s).armed
	released, up := w.event(&s, {.Up, {x,y}})
	require(up == .None && w.inspect(&s).armed == 0)
	fmt.printf(" %d %d %v %d %d\n", pick, arm, released.activated, released.activation.id, released.activation.action)
}

main :: proc() {
	require(len(os.args) == 2)
	data, err := os.read_entire_file_from_path(os.args[1], context.allocator)
	require(err == nil)
	defer delete(data)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" {continue}
		fields := strings.split(line, " ")
		defer delete(fields)
		a: [15]i64
		require(len(fields) == len(a))
		for field, i in fields {
			n, ok := strconv.parse_i64(field, 10)
			require(ok)
			a[i] = n
		}
		run(a)
	}
}
