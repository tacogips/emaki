#+build darwin
package paint

import "base:runtime"
import widgets ".."
import atlas "../../gekko/atlas"
import gpu "../../gekko/gpu"
import shapes "../../gekko/shapes"

// View is a single-owner handle. The renderer and allocator must outlive it.
// A closed handle cannot be initialized again.
View :: struct { impl: ^View_Data, closed: bool, generation: u64 }

@(private)
Slot :: struct {
	painter: shapes.Painter,
	page: atlas.Texture,
	fills: []shapes.Inst,
	indices: []int,
	draws: []atlas.Draw,
	nf,nd: int,
	pixels: [2]int,
	colors: Colors,
}

@(private)
View_Data :: struct {
	allocator: runtime.Allocator,
	state: widgets.State,
	pipeline: atlas.Pipeline,
	slots: [2]Slot,
	renderer: ^gpu.Renderer,
	live: int,
	work: Work,
	serial: u64,
	pinned,dirty: bool,
}

// Initialization publishes the handle only after every owner is ready.
// All partial acquisitions are released in reverse order on failure.
init :: proc(v: ^View, renderer: ^gpu.Renderer, allocator: runtime.Allocator) -> widgets.Error {
	if v == nil { return .Not_Initialized }
	if v.closed { return .Closed }
	if v.impl != nil { return .Already_Initialized }
	if allocator.procedure == nil { return .Invalid_Allocator }
	if !gpu.ready(renderer) { return .Invalid_Renderer }
	d, alloc_err := new(View_Data, allocator)
	if alloc_err != nil { return .Allocation }
	d.allocator,d.renderer = allocator,renderer
	committed := false
	defer if !committed {
		for i := len(d.slots)-1; i >= 0; i -= 1 {
			atlas.release(&d.slots[i].page)
			shapes.destroy(&d.slots[i].painter)
		}
		atlas.destroy(&d.pipeline)
		_, _ = widgets.close(&d.state)
		free(d, allocator)
	}
	if err := widgets.init(&d.state, allocator); err != .None { return err }
	if atlas.init(&d.pipeline, renderer) != .None { return .GPU }
	for &slot in d.slots {
		if !shapes.init(&slot.painter, renderer) { return .GPU }
	}
	v.impl = d
	committed = true
	return .None
}

inspect :: proc(v: ^View) -> widgets.Snapshot {
	if v == nil { return {} }
	if v.closed { return {closed = true, generation = v.generation} }
	if v.impl == nil { return {} }
	return widgets.inspect(&v.impl.state)
}

box_count :: proc(v: ^View) -> int {
	if v == nil || v.impl == nil { return 0 }
	return widgets.box_count(&v.impl.state)
}

box :: proc(v: ^View, index: int) -> (widgets.Box, bool) {
	if v == nil || v.impl == nil { return {}, false }
	return widgets.box(&v.impl.state, index)
}

event :: proc(v: ^View, e: widgets.Event) -> (widgets.Result, widgets.Error) {
	if v == nil { return {}, .Not_Initialized }
	if v.closed { return {generation = v.generation}, .Closed }
	if v.impl == nil { return {generation = v.generation}, .Not_Initialized }
	out,err := widgets.event(&v.impl.state,e)
	if out.changed {v.impl.dirty = true}
	return out,err
}

close :: proc(v: ^View) -> (result: widgets.Result, err: widgets.Error) {
	if v == nil { return {}, .Not_Initialized }
	result.generation = v.generation
	if v.closed || v.impl == nil { return result, .None }
	d := v.impl
	if d.pinned {return result,.Busy}
	result, err = widgets.close(&d.state)
	for &slot in d.slots {release_arrays(&slot,d.allocator)}
	v.generation = result.generation
	for i := len(d.slots)-1; i >= 0; i -= 1 {
		atlas.release(&d.slots[i].page)
		shapes.destroy(&d.slots[i].painter)
	}
	atlas.destroy(&d.pipeline)
	allocator := d.allocator
	free(d, allocator)
	v.impl = nil
	v.closed = true
	return result, err
}
