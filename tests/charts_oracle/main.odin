package main

import "core:fmt"
import "core:os"
import c "../../odin/charts"

import val "../port_values"

Stream :: val.Stream
check :: val.check
take :: val.take

check_rect :: proc(s: ^Stream, r: c.Rect2) {
	check(s, r.x)
	check(s, r.y)
	check(s, r.width)
	check(s, r.height)
}

chart :: proc(s: ^Stream, storage: ^c.Storage) {
	i := s.index
	v: [32]f32
	for &x in v { x = transmute(f32)u32(take(s)) }
	p := c.Rect2{v[0],v[1],v[2],v[3]}
	frac := v[5]
	stops := c.ThresholdStops{v[8]/6,v[9]/6,v[10]/6}
	check(s, c.classify_threshold(v[6],stops))
	check(s, c.is_full_circle(frac))
	check(s, c.effective_health_percent(v[6], i%2 == 0))
	check(s, c.progress_to_sweep_rad(frac))
	g, has := c.compute_donut_ring_geometry(p, v[4])
	check(s, has)
	if has {
		check(s, g.center.x)
		check(s, g.center.y)
		check(s, g.radius)
		check(s, g.stroke_width)
		arcs := c.donut_arc_cubics(g.center, g.radius, v[7], c.progress_to_sweep_rad(frac))
		check(s, arcs.count)
		for a in arcs.segments[:arcs.count] {
			for pt in ([?]c.Point2{a.p0,a.c1,a.c2,a.p1}) {
				check(s, pt.x)
				check(s, pt.y)
			}
		}
	}
	nan := transmute(f64)u64(0x7ff8000000000000)
	buckets := [][]f64{{f64(v[12]),-1,f64(v[13])},{},{10,nan},{f64(v[14]),1,f64(v[15]),0.125}}
	visible := []bool{i&1 != 0,i&2 != 0,i&4 != 0,i&8 != 0}
	params := c.StackedBarLayoutParams{u64(i%11),frac,{v[4],i%3 == 0},v[11]/50}
	layout, status := c.compute_stacked_bar_layout(buckets,visible,p,params,storage)
	assert(status == .Ok)
	check_rect(s, layout.plot_rect)
	check(s, layout.scale.min)
	check(s, layout.scale.max)
	check(s, layout.scale.step)
	check(s, len(layout.scale.ticks))
	for x in layout.scale.ticks { check(s, x) }
	check(s, len(layout.gridlines))
	for line in layout.gridlines {
		check(s, line.value)
		check(s, line.y)
	}
	check(s, len(layout.columns))
	for col in layout.columns {
		check(s, col.bucket_index)
		check(s, col.slot_x)
		check(s, col.slot_width)
		check(s, col.bar_x)
		check(s, col.bar_width)
		check(s, col.total)
		check(s, col.stack_top_y)
		check(s, len(col.segments))
		for part in col.segments {
			check(s, part.series_index)
			check(s, part.is_topmost)
			check(s, part.value)
			check_rect(s, part.rect)
		}
	}
	for j in -1..=9 {
		hit, ok := c.hit_test_bar_column(&layout, {p.x+p.width*f32(j)/8, p.y+p.height/2})
		check(s, hit+1 if ok else 0)
	}
	labels, ls := c.compute_x_axis_labels(v[10:18],v[18:18+i%9],p.x,p.width,v[4],storage)
	assert(ls == .Ok)
	check(s, len(labels))
	for label in labels {
		check(s, label.bucket_index)
		check(s, label.alignment)
		check(s, label.center_x)
		check(s, label.left_x)
		check(s, label.max_width)
	}
	viewport := c.Size2{v[18],v[19]}
	anchor := c.Rect2{v[20],v[21],v[22]/10,v[23]/10}
	metrics := c.TooltipContentMetrics{
		v[12], u64(i%4), {{v[13],v[14]},{v[15],v[16]}}, {u64(i%6),u64(i%8)},
		{v[17],v[11]},u64(i%3),14.5,4,6,2,10,5,1,3,
	}
	tw := c.tooltip_target_width(&metrics,viewport,v[4])
	check(s, tw.natural_width)
	check(s, tw.final_box_width)
	check(s, tw.final_inner_width)
	check(s, tw.is_width_constrained)
	check(s, c.row_needs_vertical_stack(10,v[13],5,v[14],tw.final_inner_width))
	check(s, c.estimate_wrapped_lines(v[13],tw.final_inner_width))
	l := c.compute_tooltip_layout(&metrics,anchor,p,viewport,v[4])
	check(s, l.origin.x)
	check(s, l.origin.y)
	check(s, l.box_size.width)
	check(s, l.box_size.height)
	check(s, l.content_size.width)
	check(s, l.content_size.height)
	check(s, l.overflow_mode)
	check(s, l.scroll_mode)
	check(s, l.scroll_rows)
	check(s, l.rows_viewport_height.present)
	if l.rows_viewport_height.present { check(s, l.rows_viewport_height.value) }
	tip := c.Rect2{l.origin.x,l.origin.y,l.box_size.width,l.box_size.height}
	check_rect(s, c.tooltip_bridge_corridor(anchor,tip))
	for j := 24; j < 32; j += 2 {
		check(s, c.resolve_tooltip_pointer({v[j],v[j+1]},p,anchor,tip))
	}
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	s := Stream{data = data}
	buf: [512]u8
	for i in 0..<8192 {
		value := transmute(f64)take(&s)
		n := int(take(&s))
		actual, ok := c.format_compact_value(value,buf[:])
		if !ok || actual != string(s.data[:n]) {
			fmt.eprintfln("case %d bits 0x%x got %q expected %q", i, transmute(u64)value, actual, string(s.data[:n]))
			panic("format differs from Rust")
		}
		s.data = s.data[n:]
	}
	storage: c.Storage
	c.init_storage(&storage, context.allocator)
	defer c.destroy_storage(&storage)
	for i in 0..<1024 {
		s.index = i
		chart(&s,&storage)
	}
	assert(len(s.data) == 0)
	fmt.println("Matched Rust for 8192 compact values and 1024 charts")
}
