package main

import reader "emaki:pdf_reader"
import scene "emaki:editor_scene"
import gpu "emaki:gekko/gpu"
import ui "emaki:gekko/ui"
import text "emaki:gekko/text"
import paths "emaki:gekko/paths"

main :: proc() {
	r: gpu.Renderer
	t: text.Painter
	p: paths.Painter
	gpu := reader.Gpu{renderer = &r, text_painter = &t, path_painter = &p}
	a := scene.Adapter{content = ui.Rect{0, 0, 1, 1}}
	assert(gpu.renderer == &r && a.content == ui.Rect{0, 0, 1, 1})
}
