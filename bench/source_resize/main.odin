#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import ed "../../odin/rich_editor"
import rl "../../odin/rich_layout"
import typography "../../odin/typography"
import gpu "../../vendor/gekko/gpu"

main :: proc() {
	for count in ([2]int{400, 5000}) {
		for wrap in ([2]bool{false, true}) {
			if !resize(count, wrap) {os.exit(1)}
		}
	}
}

resize :: proc(count: int, wrap: bool) -> bool {
	buf, err := strings.builder_make()
	if err != nil {return false}
	defer strings.builder_destroy(&buf)
	for i in 0 ..< count {
		fmt.sbprintf(&buf, "%04d The quick brown fox jumps over the lazy dog. 日本語の行です。\n", i)
	}
	font, status := typography.named_font("Helvetica")
	if status != .Ok {return false}
	style := ed.Style{font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1, wrap = wrap, cursor = .Bar, foreground = {0, 0, 0, 1}}
	panel: ed.Panel
	if ed.init_source(&panel, strings.to_string(buf), style) != .None {return false}
	defer ed.destroy(&panel)
	box := gpu.Rect{0, 0, 900, 600}
	vp := ed.Viewport{bounds = box, clip = box, metrics = {width = 900, height = 600,
		pixel_w = 900, pixel_h = 600, scale = 1, revision = 1}}
	if ed.configure(&panel, vp, style).err != .None || ed.layout(&panel) != .None {return false}
	before := rl.workspace_cache_stats(&panel.work)
	start := time.tick_now()
	for step in 1 ..= 20 {
		vp.bounds.width = 900 - f64(step * 20)
		vp.clip = vp.bounds
		if ed.configure(&panel, vp, style).err != .None || ed.layout(&panel) != .None {return false}
	}
	ms := time.duration_milliseconds(time.tick_since(start)) / 20
	after := rl.workspace_cache_stats(&panel.work)
	fmt.printf("lines=%d wrap=%v ms/step=%.3f shape_misses=%d layout_misses=%d retained=%d budget=%d\n",
		count, wrap, ms, after.shape_misses - before.shape_misses,
		after.layout_misses - before.layout_misses, after.retained, after.budget)
	return true
}
