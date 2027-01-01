#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:time"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import r "../../odin/rich"
import rc "../../odin/rich_commands"
import re "../../odin/rich_editor"
import rl "../../odin/rich_layout"
import typography "../../odin/typography"

// Compare binaries in at least five rounds, alternating execution order.
// Use each version's lowest round median as the comparison statistic and
// report the pooled median alongside it. Run an A/A control first.
Edit_Kind :: enum {Insert, Right, Scroll, Extend, Compose_Start, Compose_Update, Compose_Commit}

Edit_Sample :: struct {
	dispatch_ns, layout_ns: i64,
}

run_edit_mode :: proc(filter: string, warmup, samples, retained_samples: int) -> bool {
	found := false
	names := [?]string{"edit_rows_2048", "edit_rows_16384", "edit_mixed_2048", "edit_media_2048", "edit_source_2048", "edit_emoji_2048", "edit_mixed_16384"}
	for name, index in names {
		if filter != "all" && filter != name {
			continue
		}
		found = true
		if !edit_workload(name, 16384 if index == 1 || index == 6 else 2048, index == 2 || index == 6, index == 3, warmup, samples, retained_samples, source = index == 4, emoji = index == 5) {
			fmt.eprintf("ERROR: edit workload %s failed\n", name)
			return false
		}
	}
	if !found {
		fmt.eprintf("ERROR: unknown edit workload %s\n", filter)
	}
	return found
}

// lifetime: retained_bounds and conversion_expected are borrowed for this workload.
edit_workload :: proc(name: string, lines: int, mixed, media: bool, warmup, samples, retained_samples: int, source := false, emoji := false, retained_bounds: ^[Edit_Kind]Retained_Work = nil, conversion_expected: ^[Edit_Kind][2]int = nil) -> bool {
	body, alloc_err := make([dynamic]u8, 0, lines * 120)
	if alloc_err != nil {return false}
	defer delete(body)
	store: r.Rich_Store
	r.store_init(&store)
	defer r.store_destroy(&store)
	elements, elements_err := make([dynamic]r.Rich_Element, 0, (lines + 63) / 64 if media else 0)
	if elements_err != nil {return false}
	defer delete(elements)
	middle: Maybe(uint)
	for line in 0 ..< lines {
		from := uint(len(body))
		if (media || source || emoji) && line == lines / 2 {
			// Each media marker and each of the two emoji take two fewer UTF-16 units than bytes.
			middle = from - 2 * uint(len(elements)) - (4 if emoji else 0)
		}
		if media && line % 64 == 1 {
			item := r.Rich_Element{
				id = u64(len(elements) + 1), pos = from, display = .Block,
				media = r.Image{"benchmark", ""}, metrics = {width = 48, height = 24},
			}
			if _, err := append(&elements, item); err != nil {return false}
			if _, err := append(&body, r.PLACEHOLDER); err != nil {return false}
		}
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
			if emoji && line == 1 {line_text = "😀 bold " + "0123456789 12345678 0123456789 123456789"}
			if emoji && line == 2 {line_text = "plain 😀 " + "0123456789 12345678 0123456789 123456789"}
			if _, err := append(&body, ..transmute([]u8)line_text); err != nil {return false}
		}
		if emoji && line == 1 {
			added, err := r.add_span(&store, {from = from, to = from + len("😀"), bold = {true, true}}, uint(len(body)))
			if !added || err != .None {return false}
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

	if media && r.store_restore(&store, string(body[:]), nil, nil, elements[:]) != .None {return false}

	font, status := typography.named_font("Helvetica")
	if status != .Ok {return false}
	style := re.Style{
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1, wrap = true, cursor = .Bar,
		foreground = {0, 0, 0, 1}, caret = {0, 0, 0, 1}, composition = {0.2, 0.2, 0.9, 1},
	}
	if samples > (max(int) - 1) / 4 ||
	   retained_samples > (max(int) - 1 - 4 * samples) / 2 {return false}
	results, result_err := make([]Edit_Sample, 4 * samples + 2 * retained_samples + 1)
	if result_err != nil {return false}
	defer delete(results)
	by_kind: [Edit_Kind][]Edit_Sample
	offset := 0
	for kind in Edit_Kind {
		count := samples
		if kind == .Extend {
			count = 1
		} else if retained_edit(kind) {
			count = retained_samples
		}
		by_kind[kind] = results[offset:offset + count]
		offset += count
	}
	path: Edit_Path
	cold, ok := edit_pass(string(body[:]), &store, style, warmup, by_kind, middle, path = &path, source = source)
	if !ok {return false}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	counts: [Edit_Kind]Edit_Allocations
	if _, tracked_ok := edit_pass(string(body[:]), &store, style, warmup, by_kind, middle, &track, &counts, source = source); !tracked_ok {
		return false
	}
	fmt.printf("EDIT_COLD\t%s\t%d\n", name, cold)
	fmt.printf("EDIT_COLD_BYTES\t%s\t%d\n", name, counts[.Insert].cold_bytes)
	fmt.printf("EDIT_META\t%s\t%d\t%d\t%d\t%d\n", name, samples, counts[.Insert].calls, counts[.Insert].bytes, counts[.Insert].peak)

	fmt.printf("EDIT_PATH\t%s\t%d\t%d\n", name, path[.Insert], u64(samples) - path[.Insert])
	when ODIN_TEST {
		fmt.printf("EDIT_LINES\t%s\tinsert\t%d\n", name, counts[.Insert].lines)
		fmt.printf("EDIT_LINES\t%s\tcompose_update\t%d\n", name, counts[.Compose_Update].lines)
		insert_limit :: #config(EDIT_BENCH_MAX_INSERT_LINES, 2)
		if (media || source || emoji) && (counts[.Insert].lines < 1 || counts[.Insert].lines > insert_limit) {
			return false
		}
	}

	times_storage, times_err := make([]i64, max(samples, retained_samples))
	if times_err != nil {return false}
	defer delete(times_storage)
	kinds := [Edit_Kind]string{
		.Insert = "insert", .Right = "right", .Scroll = "scroll", .Extend = "extend",
		.Compose_Start = "compose_start", .Compose_Update = "compose_update", .Compose_Commit = "compose_commit",
	}
	for k in Edit_Kind {
		kind := kinds[k]
		if k >= .Compose_Start {
			fmt.printf("EDIT_PATH\t%s\t%s\t%d\t%d\n", name, kind, path[k], u64(samples) - path[k])
			fmt.printf("EDIT_ALLOC\t%s\t%s\t%d\t%d\t%d\t%d\n", name, kind, samples, counts[k].calls, counts[k].layout_calls, counts[k].bytes)
		}
		if retained_edit(k) {
			when ODIN_TEST {
				work := counts[k].first
				fmt.printf("RETAINED_WORK\t%s\t%s\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n", name, kind,
					work.calls, work.bytes, work.slab, work.slab_bytes, work.glyphs, work.rows, work.published_rows, work.compared)
				if retained_bounds != nil {
					bound := retained_bounds[k]
					if work.calls > bound.calls || work.bytes > bound.bytes || work.slab > bound.slab ||
					   work.slab_bytes > bound.slab_bytes || work.glyphs > bound.glyphs || work.rows > bound.rows ||
					   work.published_rows > bound.published_rows || work.compared > bound.compared {
						fmt.eprintf("retained work exceeded %s %s bounds: got %v, limit %v\n", name, kind, work, bound)
						return false
					}
				}
			} else {
				count := len(by_kind[k])
				fmt.printf("RETAINED_ALLOC\t%s\t%s\t%d\t%d\t%d\n", name, kind, count,
					counts[k].calls / i64(count), counts[k].bytes / i64(count))
			}
		}
		when ODIN_TEST {
			work := counts[k].conversion
			fmt.printf("EDIT_CONVERT\t%s\t%s\t%d\t%d\n", name, kind, work.calls, work.scalars)
			if conversion_expected != nil && (k == .Insert || k == .Compose_Update) {
				if ([2]int{work.calls, work.scalars}) != conversion_expected[k] {return false}
			}
		}
		times := times_storage[:len(by_kind[k])]
		for result, i in by_kind[k] {
			fmt.printf("EDIT_SAMPLE\t%s\t%s\t%d\t%d\t%d\n", name, kind, i, result.dispatch_ns, result.layout_ns)
			times[i] = result.layout_ns
		}
		layout_median := edit_median(times)
		fmt.printf("EDIT_MEDIAN\t%s\t%s\t%d\n", name, kind, layout_median)
		for result, i in by_kind[k] {times[i] = result.dispatch_ns}
		fmt.printf("EDIT_SPLIT\t%s\t%s\t%d\t%d\n", name, kind, edit_median(times), layout_median)
	}
	return true
}

// lifetime: the caller owns the time samples, which are sorted in place.
edit_median :: proc(times: []i64) -> i64 {
	slice.sort(times)
	lower := times[(len(times) - 1) / 2]
	return lower + (times[len(times) / 2] - lower) / 2
}

Edit_Allocations :: struct {
	calls, layout_calls, bytes, peak, cold_bytes: i64,
	lines: int,
	conversion: rc.Conversion_Work,
	using retained: Retained_Sample,
}

when ODIN_TEST {
	Retained_Sample :: struct {first: Retained_Work}
} else {
	Retained_Sample :: struct {}
}

Retained_Work :: struct {
	calls, bytes: i64,
	slab, slab_bytes, glyphs, rows, published_rows, compared: int,
}

Edit_Path :: [Edit_Kind]u64

// The three edit sites are outside the preview lines (1, 65, ...).
// lifetime: the benchmark pass owns the returned slots until the panel is destroyed.
benchmark_previews :: proc(user: rawptr, body: string) -> []rl.Line_Preview {
	slots := (^[32]rl.Line_Preview)(user)
	line, count := 0, 0
	for i in 1 ..< len(body) {
		if body[i-1] != '\n' {continue}
		line += 1
		if line % 64 == 1 && count < len(slots) {
			slots[count] = {uint(i), 24}
			count += 1
		}
	}
	return slots[:count]
}

edit_pass :: proc(body: string, store: ^r.Rich_Store, style: re.Style, warmup: int, results: [Edit_Kind][]Edit_Sample, media_middle: Maybe(uint), track: ^mem.Tracking_Allocator = nil, counts: ^[Edit_Kind]Edit_Allocations = nil, path: ^Edit_Path = nil, source := false) -> (i64, bool) {
	allocator := context.allocator
	if track != nil {allocator = mem.tracking_allocator(track)}
	panel: re.Panel
	preview_slots: [32]rl.Line_Preview
	// lifetime: preview_slots outlives the panel; the caller owns store and allocator.
	if source {
		if re.init_source(&panel, body, style, allocator, {&preview_slots, benchmark_previews}) != .None {
			return 0, false
		}
	} else if re.init(&panel, body, store, style, allocator) != .None {return 0, false}
	defer assert(re.destroy(&panel) == .None)
	box := gpu.Rect{10, 20, 540, 704}
	vp := re.Viewport{
		bounds = box, clip = box, focused = true,
		metrics = window.Metrics{width = 800, height = 800, scale = 2, pixel_w = 1600, pixel_h = 1600, revision = 1},
	}
	if re.configure(&panel, vp, style).err != .None {return 0, false}
	start: time.Tick
	if track == nil {start = time.tick_now()}
	if re.layout(&panel) != .None {return 0, false}
	if track != nil {counts[.Insert].cold_bytes = track.total_memory_allocated}
	cold: i64
	if track == nil {cold = time.duration_nanoseconds(time.tick_since(start))}

	events := [Edit_Kind]re.Event{
		.Insert = {kind = .Insert, text = "x"},
		.Right = {kind = .Key, key = "right"},
		.Scroll = {kind = .Scroll, x = 30, y = 40, dy = -2.5, precise = true},
		.Extend = {kind = .Key, key = "down", mods = {.Shift}},
		.Compose_Start = {kind = .Mark, text = "あ"},
		.Compose_Update = {kind = .Mark, text = "あい"},
		.Compose_Commit = {kind = .Commit, text = "あい"},
	}
	units := re.utf16_length(body)
	middle := media_middle
	for first in Edit_Kind {
		if first > .Compose_Start {break}
		last := .Compose_Commit if first == .Compose_Start else first
		first_sample := -warmup
		if first == .Extend {
			// Longer runs can finish their insert samples at EOF. Give the
			// caret 32 rows to extend into before timing the final press.
			view, current := re.view(&panel)
			row, shown := rl.caret_row(view)
			if !current {return 0, false}
			if !shown || len(view.rows) - row <= 32 {
				at := units / 2
				set_caret := re.Event{kind = .Select, target = {true, {at, at}}}
				if re.dispatch(&panel, set_caret).err != .None || re.layout(&panel) != .None {return 0, false}
			}
			for _ in 0 ..< 31 {
				reply := re.dispatch(&panel, events[.Extend])
				if reply.err != .None || !reply.selection_changed || re.layout(&panel) != .None {return 0, false}
			}
			first_sample = 0
		}
		for i in first_sample ..< len(results[first]) {
			if first == .Insert || first == .Compose_Start {
				positions := [3]uint{0, middle.? or_else units / 2, units}
				position := positions[(i + warmup) % len(positions)]
				selection := re.Event{kind = .Select, target = {true, {position, position}}}
				if re.dispatch(&panel, selection).err != .None || re.layout(&panel) != .None {return 0, false}
				added: uint = 1 if first == .Insert else 2
				units += added
				if at, pinned := middle.?; pinned && position < at {
					// Keep sampling the same middle line as earlier inserts shift it.
					middle = at + added
				}
			}
			for k in int(first) ..= int(last) {
				kind := Edit_Kind(k)
				if !edit_sample(&panel, events[kind], kind, i, results[kind], track, counts, path) {return 0, false}
			}
		}
	}
	return cold, true
}

retained_edit :: proc(kind: Edit_Kind) -> bool {
	return kind == .Right || kind == .Scroll || kind == .Extend
}

// lifetime: edit_pass owns the panel and borrows the caller-owned counters and samples.
edit_sample :: proc(panel: ^re.Panel, event: re.Event, kind: Edit_Kind, i: int, results: []Edit_Sample,
	track: ^mem.Tracking_Allocator, counts: ^[Edit_Kind]Edit_Allocations, path: ^Edit_Path) -> bool {
	retained := retained_edit(kind)
	count := i >= 0
	when ODIN_TEST {
		before: rl.Work_Audit
		if i == 0 && track != nil {rc.conversion_work = {}}
		if retained && i == 0 && track != nil {before = panel.work.audit}
	}
	calls_before, calls_layout, bytes_before: i64
	if track != nil && count {
		calls_before = track.total_allocation_count
		bytes_before = track.total_memory_allocated
		track.peak_memory_allocated = track.current_memory_allocated
	}
	edited_before := re.edit_layout_count(panel)
	start, dispatch_ns := time.Tick{}, i64(0)
	if track == nil {start = time.tick_now()}
	reply := re.dispatch(panel, event)
	if track == nil {
		dispatch_ns = time.duration_nanoseconds(time.tick_since(start))
		start = time.tick_now()
	} else if count {
		calls_layout = track.total_allocation_count
	}
	err := re.layout(panel)
	if track == nil && i >= 0 {results[i] = {dispatch_ns, time.duration_nanoseconds(time.tick_since(start))}}
	if reply.err != .None || err != .None || (count && !retained && !reply.changed) ||
	   (kind == .Extend && !reply.selection_changed) {return false}
	if count && path != nil {path[kind] += re.edit_layout_count(panel) - edited_before}
	if count && track != nil {
		stats := &counts[kind]
		when ODIN_TEST {
			if i == 0 {stats.conversion = rc.conversion_work}
			passes := panel.work.audit_editor_pass_lines
			stats.lines = max(stats.lines, passes[0] + passes[1])
			if retained && i == 0 {
				after := panel.work.audit
				stats.first = {
					track.total_allocation_count - calls_before, track.total_memory_allocated - bytes_before,
					after.slab - before.slab, after.slab_bytes - before.slab_bytes,
					after.glyphs - before.glyphs, after.rows - before.rows,
					after.published_rows - before.published_rows, after.compared - before.compared,
				}
			}
		}
		stats.calls += track.total_allocation_count - calls_before
		stats.layout_calls += track.total_allocation_count - calls_layout
		stats.bytes += track.total_memory_allocated - bytes_before
		stats.peak = max(stats.peak, track.peak_memory_allocated)
	}
	return true
}
