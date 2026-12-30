#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:time"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import r "../../odin/rich"
import re "../../odin/rich_editor"
import typography "../../odin/typography"

Edit_Sample :: struct {
	dispatch_ns, layout_ns: i64,
}

run_edit_mode :: proc(filter: string, warmup, samples: int) -> bool {
	found := false
	names := [?]string{"edit_rows_2048", "edit_rows_16384", "edit_mixed_2048"}
	for name, index in names {
		if filter != "all" && filter != name {
			continue
		}
		found = true
		if !edit_workload(name, 16384 if index == 1 else 2048, index == 2, warmup, samples) {
			fmt.eprintf("ERROR: edit workload %s failed\n", name)
			return false
		}
	}
	if !found {
		fmt.eprintf("ERROR: unknown edit workload %s\n", filter)
	}
	return found
}

edit_workload :: proc(name: string, lines: int, mixed: bool, warmup, samples: int) -> bool {
	body, alloc_err := make([dynamic]u8, 0, lines * 120)
	if alloc_err != nil {return false}
	defer delete(body)
	store: r.Rich_Store
	r.store_init(&store)
	defer r.store_destroy(&store)
	for line in 0 ..< lines {
		from := uint(len(body))
		if mixed {
			if line % 16 == 0 {
				if _, err := append(&body, '\t'); err != nil {return false}
			}
			word := "words"
			if line % 8 == 0 {word = "字ab語" if line % 32 == 0 else "日本語"}
			for i in 0 ..< 1 + line % 7 {
				if i > 0 {
					if _, err := append(&body, ' '); err != nil {return false}
				}
				if _, err := append(&body, ..transmute([]u8)word); err != nil {return false}
			}
		} else {
			line_text: string = "0123456789 12345678 0123456789 123456789"
			if _, err := append(&body, ..transmute([]u8)line_text); err != nil {return false}
		}
		if mixed && line % 32 == 0 {
			// The first five bytes of the word end on a scalar boundary.
			added, err := r.add_span(&store, {from = from + 1, to = from + 6, bold = {true, true}}, uint(len(body)))
			if !added || err != .None {return false}
		}
		if line + 1 < lines {
			if _, err := append(&body, '\n'); err != nil {return false}
		}
	}

	font, status := typography.named_font("Helvetica")
	if status != .Ok {return false}
	style := re.Style{
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1, wrap = true, cursor = .Bar,
		foreground = {0, 0, 0, 1}, caret = {0, 0, 0, 1}, composition = {0.2, 0.2, 0.9, 1},
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	panel: re.Panel
	// lifetime: track and store remain alive until the panel is destroyed.
	if re.init(&panel, string(body[:]), &store, style, mem.tracking_allocator(&track)) != .None {return false}
	defer assert(re.destroy(&panel) == .None)
	box := gpu.Rect{10, 20, 540, 704}
	vp := re.Viewport{
		bounds = box, clip = box, focused = true,
		metrics = window.Metrics{width = 800, height = 800, scale = 2, pixel_w = 1600, pixel_h = 1600, revision = 1},
	}
	if re.configure(&panel, vp, style).err != .None {return false}
	start := time.tick_now()
	if re.layout(&panel) != .None {return false}
	cold := time.duration_nanoseconds(time.tick_since(start))

	events := [?]re.Event{
		{kind = .Insert, text = "x"},
		{kind = .Key, key = "right"},
		{kind = .Scroll, x = 30, y = 40, dy = -2.5, precise = true},
	}
	kinds := [?]string{"insert", "right", "scroll"}
	results, result_err := make([][3]Edit_Sample, samples)
	if result_err != nil {return false}
	defer delete(results)
	calls, bytes, peak: i64
	for event, kind in events {
		for i in -warmup ..< samples {
			if kind == 0 && i == 0 {
				calls, bytes = track.total_allocation_count, track.total_memory_allocated
				track.peak_memory_allocated = track.current_memory_allocated
			}
			start = time.tick_now()
			reply := re.dispatch(&panel, event)
			d := time.duration_nanoseconds(time.tick_since(start))
			start = time.tick_now()
			err := re.layout(&panel)
			l := time.duration_nanoseconds(time.tick_since(start))
			if reply.err != .None || err != .None || (kind == 0 && !reply.changed) {return false}
			if i >= 0 {
				results[i][kind] = {d, l}
			}
		}
		if kind == 0 {
			calls = track.total_allocation_count - calls
			bytes = track.total_memory_allocated - bytes
			peak = track.peak_memory_allocated
		}
	}
	fmt.printf("EDIT_COLD\t%s\t%d\n", name, cold)
	fmt.printf("EDIT_META\t%s\t%d\t%d\t%d\t%d\n", name, samples, calls, bytes, peak)
	for kind, k in kinds {
		for result, i in results {
			fmt.printf("EDIT_SAMPLE\t%s\t%s\t%d\t%d\t%d\n", name, kind, i, result[k].dispatch_ns, result[k].layout_ns)
		}
	}
	return true
}
