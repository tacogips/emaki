package main

import reader "emaki:pdf_reader"
import scene "emaki:editor_scene"
import gpu "emaki:gekko/gpu"
import ui "emaki:gekko/ui"
import text "emaki:gekko/text"
import paths "emaki:gekko/paths"
import layout "emaki:gekko/layout"
import editor "emaki:rich_editor"
import window "emaki:gekko/window"
import backdrop "emaki:gekko/window/backdrop"

check_window :: proc() {
	config := window.Config{width = 360, height = 220, appearance = {surface = .Blurred, transparent_titlebar = true}}
	available: window.Appearance = backdrop.resolve(config.appearance, false, true)
	assert(available == window.Appearance{valid = true, surface = .Blurred, transparent_titlebar = true})
	reduced := backdrop.resolve(config.appearance, true, false)
	assert(reduced == window.Appearance{valid = true, surface = .Opaque, fallback = .Reduced_Transparency})
	unsupported := backdrop.resolve(config.appearance, false, false)
	assert(unsupported == window.Appearance{valid = true, surface = .Opaque, fallback = .Unsupported_Material})

	// The editor and consumer must share the same window types. Reject
	// an absent panel before opening a native window or publishing state.
	result, err := editor.run_window(nil, config, {})
	assert(err == .Invalid && result.failure == .Bad_Config && !result.appearance.valid)
}

main :: proc() {
	check_window()
	r: gpu.Renderer
	t: text.Painter
	p: paths.Painter
	gpu := reader.Gpu{renderer = &r, text_painter = &t, path_painter = &p}
	a := scene.Adapter{content = ui.Rect{0, 0, 1, 1}}
	assert(gpu.renderer == &r && a.content == ui.Rect{0, 0, 1, 1})

	nodes := [3]layout.Node{
		{kind = .Row, parent = -1, align = .Stretch},
		{parent = 0, x = {intrinsic = 10.5}},
		{parent = 0, grow = 1},
	}
	work: [3]layout.Work
	results: [3]layout.Result
	pub := layout.publication_make(results[:])
	for scale in 1 ..= 2 {
		req := layout.Request{nodes = nodes[:], viewport = {0, 0, 30, 12}, scale = scale}
		diag := layout.update(req, work[:], &pub)
		assert(diag.code == .None && pub.used == len(nodes))
		assert(results[1].logical.width == 10 * 256 + 128)
		edge := f32(11) if scale == 1 else f32(10.5)
		assert(results[1].snapped == layout.Rect{0, 0, edge, 12})
		assert(results[2].snapped == layout.Rect{edge, 0, 30 - edge, 12})
	}
}
