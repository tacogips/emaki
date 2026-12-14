package main

import "core:fmt"
import d "../../odin/diagram"

main :: proc() {
	ports := [?]d.Port_Def{
		{id = "left", x = d.coord_lit(0), y = d.coord_var("vc"), dir = d.coord_lit(10800000)},
		{id = "right", x = d.coord_var("w"), y = d.coord_var("vc"), dir = d.coord_lit(0)},
		{id = "top", x = d.coord_var("hc"), y = d.coord_lit(0), dir = d.coord_lit(16200000)},
		{id = "bottom", x = d.coord_var("hc"), y = d.coord_var("h"), dir = d.coord_lit(5400000)},
	}
	shapes := [?]d.Shape_Def{{id = "bukko-card", default_size = {100, 100}, ports = ports[:]}}
	catalog := d.Shape_Catalog{shapes[:]}
	scratch: d.Eval_Scratch
	d.eval_scratch_init(&scratch, context.allocator)
	defer d.eval_scratch_destroy(&scratch)
	for i in 0 ..< 64 {
		// Binary fractions include centipixel ties, negative origins,
		// coincident cards, overlap and large separations in all quadrants.
		x := f64(i % 8 - 4) * 97.125
		y := f64(i / 8 - 4) * 81.375
		els := [?]d.Element{
			{id = "a", shape = "bukko-card", x = -5.125, y = 4.375, w = 160.25, h = 80.5},
			{id = "b", shape = "bukko-card", x = x - 5.125, y = y + 4.375, w = 160.25, h = 80.5},
		}
		doc := d.Diagram_Doc{elements = els[:]}
		for src in ports {
			for dst in ports {
				c := d.Connector{
					id = "c", routing = .Orthogonal, axis = .Auto,
					from = d.Attached_Endpoint{el = "a", port = src.id},
					to = d.Attached_Endpoint{el = "b", port = dst.id},
				}
				buf: [6][2]f64
				r, status := d.route_connector(&doc, &catalog, &c, nil, &scratch, buf[:])
				if status != .Ok || r.warning.kind != .None {panic("cannot route card")}
				fmt.print(src.id, dst.id)
				for e in els {fmt.printf(" %.17f %.17f %.17f %.17f", e.x, e.y, e.w, e.h)}
				fmt.printf(" %d", r.count)
				for p in buf[:r.count] {fmt.printf(" %.17f %.17f", p.x, p.y)}
				extras := [3][2]f64{r.start_dir, r.end_dir, r.label_pos}
				for p in extras {
					fmt.printf(" %.17f %.17f", p.x, p.y)
				}
				b := r.aabb
				fmt.printf(" %.17f %.17f %.17f %.17f\n", b.min_x, b.min_y, b.max_x, b.max_y)
			}
		}
	}
}
