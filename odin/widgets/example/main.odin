package main

import "core:fmt"
import widgets "emaki:widgets"
import paint "emaki:widgets/paint"
import decor "emaki:decor"
import gt "emaki:gekko/gputest"
import gpu "emaki:gekko/gpu"
import ui "emaki:gekko/ui"

has_effect :: proc(fx: ui.Effects, kind: ui.Effect_Kind, id: ui.ID) -> bool {
	for i in 0..<fx.count {
		e := fx.items[i]
		if e.kind == kind && e.id == id { return true }
	}
	return false
}

require :: proc(ok: bool) {
	if !ok {panic("widget example invariant failed")}
}

// Return the production pixels after retiring the submitted frame. The
// caller can compare the two rows independently across publications.
capture :: proc(f: ^gt.Fixture, v: ^paint.View, fills: u64 = 5, labels: u64 = 5, uploads: int = -1) -> []byte {
	size := [2]int{256,80}
	c: gt.Color
	require(gt.make_color(f,&c,size,.Private) == .Ok)
	defer require(gt.release_color(&c) == .Ok)
	cmd: gt.Command
	require(gt.begin(f,&cmd,&c,size) == .Ok)
	pass,ps := gt.pass(&cmd,.Clear)
	require(ps == .Ok)
	enc := gpu.begin_clear(gt.renderer(f),gt.handle(&cmd),pass,size,{0,0,0,1})
	require(enc != nil)
	ticket,work,err := paint.encode(v,enc,gpu.color_target(pass),size)
	gpu.end_overlay(enc)
	if uploads >= 0 {require(work.fill_uploads == u64(uploads))}
	require(err == .None && (ticket.serial != 0) == (fills != 0 || labels != 0) && work.fill_instances == fills &&
	        work.fill_draws == (1 if fills > 0 else 0) && u64(work.stats.instances) == labels)
	require(gt.stage_bgra(&cmd,size) == .Ok)
	require(gt.commit(&cmd) == .Ok)
	status := gt.wait(&cmd)
	for status == .Pending {status = gt.wait(&cmd)}
	require(status == .Ok)
	if ticket.serial != 0 {require(paint.retire(v,ticket) == .None)} else {require(ticket == {})}
	data,read := gt.take_bgra(&cmd)
	require(gt.close(&cmd) == .Ok)
	require(read == .Ok && len(data) == 256*80*4)
	return data
}

center :: proc(b: widgets.Box) -> [2]f32 {
	return {(b.bounds.x0+b.bounds.x1)/2, (b.bounds.y0+b.bounds.y1)/2}
}

main :: proc() {
	f: gt.Fixture
	require(gt.init(&f) == .Ok)
	defer require(gt.destroy(&f) == .Ok)
	state: paint.View
	require(paint.init(&state,gt.renderer(&f),context.allocator) == .None)
	defer {
		_,closed := paint.close(&state)
		require(closed == .None)
	}
	pal: decor.Palette
	require(decor.palette_init_default(&pal) == .None)
	defer decor.palette_destroy(&pal)
	pal.selection,pal.status_bg,pal.text = {0,0,1,1},{1,0,0,1},{1,1,1,1}

	drawing := [?]widgets.Item{
		widgets.toggle_button(1, "Select", 101, true),
		widgets.toggle_button(2, "Pen", 102, false),
		widgets.toggle_button(3, "Lasso", 103, false),
	}
	video := [?]widgets.Item{
		widgets.button(4, "Play", 201),
		widgets.button(5, "Select", 202),
	}
	rows := [?]widgets.Row{
		widgets.toolbar({0, 0}, {0, 0, 256, 32}, drawing[:]),
		widgets.toolbar({0, 40}, {0, 40, 256, 72}, video[:]),
	}
	_, err := paint.update(&state,{256,80},1,rows[:],&pal,"",14)
	require(err == .None)

	initial := capture(&f,&state)
	defer delete(initial)
	split := 40*256*4

	// Duplicate labels belong to distinct IDs and commands.
	first, ok := paint.box(&state, 0)
	require(ok)
	second: widgets.Box
	second, ok = paint.box(&state, 4)
	require(ok)
	_, err = paint.event(&state, {.Down, center(first)})
	require(err == .None)
	r: widgets.Result
	r, err = paint.event(&state, {.Up, center(first)})
	require(err == .None && r.activated && r.activation.id == 1 && r.activation.action == 101)
	_, err = paint.event(&state, {.Down, center(second)})
	require(err == .None)
	r, err = paint.event(&state, {.Up, center(second)})
	require(err == .None && r.activated && r.activation.id == 5 && r.activation.action == 202)

	// Apply the returned Pen action to caller-owned drawing state.
	pen: widgets.Box
	pen, ok = paint.box(&state, 1)
	require(ok)
	_, err = paint.event(&state, {.Down, center(pen)})
	require(err == .None)
	// Capture remains with Pen while the pointer leaves and returns.
	r, err = paint.event(&state, {.Move, {250, 35}})
	require(err == .None && has_effect(r.effects, .Move, 2) && paint.inspect(&state).capture == 2 && paint.inspect(&state).pressed == 0)
	_, err = paint.event(&state, {.Move, center(pen)})
	require(err == .None && paint.inspect(&state).pressed == 2)
	r, err = paint.event(&state, {.Up, center(pen)})
	require(err == .None && r.activated && r.activation.action == 102)
	if r.activation.action == 102 {
		drawing[0].selected = false
		drawing[1].selected = true
	}
	_, err = paint.update(&state,{256,80},1,rows[:],&pal,"",14)
	require(err == .None)
	pen, ok = paint.box(&state, 1)
	require(ok && pen.id == 2 && pen.selected)
	_,err = paint.event(&state,{kind=.Leave})
	require(err == .None)
	pens := capture(&f,&state)
	defer delete(pens)
	require(string(initial[:split]) != string(pens[:split]) && string(initial[split:]) == string(pens[split:]))
	playback: widgets.Box
	playback, ok = paint.box(&state, 3)
	require(ok && playback.id == 4 && playback.action == 201 && video[0].label == "Play")
	_, err = paint.event(&state, {.Down, center(playback)})
	require(err == .None)
	r, err = paint.event(&state, {.Up, center(playback)})
	require(err == .None && r.activated && r.activation.id == 4 && r.activation.action == 201)
	if r.activation.action == 201 { video[0].label = "Pause" }
	_, err = paint.update(&state,{256,80},1,rows[:],&pal,"",14)
	require(err == .None)
	playback, ok = paint.box(&state, 3)
	require(ok && playback.id == 4 && playback.action == 201 && video[0].label == "Pause")
	pen, ok = paint.box(&state, 1)
	require(ok && pen.selected)

	_,err = paint.event(&state,{kind=.Leave})
	require(err == .None)
	paused := capture(&f,&state)
	defer delete(paused)
	require(string(pens[:split]) == string(paused[:split]) && string(pens[split:]) != string(paused[split:]))
	fmt.println("verified independent painted drawing and playback rows")

	// Disabling a captured control cancels its gesture on publication.
	_, err = paint.event(&state, {.Down, center(playback)})
	require(err == .None && paint.inspect(&state).capture == 4)
	video[0] = widgets.disabled(video[0])
	r, err = paint.update(&state,{256,80},1,rows[:],&pal,"",14)
	require(err == .None && paint.inspect(&state).capture == 0 && !r.activated)
	r, err = paint.event(&state, {.Up, center(playback)})
	require(err == .None && !r.activated)

	// A captured release outside is delivered to the owner but cannot activate.
	_, err = paint.event(&state, {.Down, center(pen)})
	require(err == .None)
	r, err = paint.event(&state, {.Up, {250, 35}})
	require(err == .None && has_effect(r.effects, .Up, 2) && !r.activated)

	// Reusing an ID with a new action cancels the outstanding gesture.
	_, err = paint.event(&state, {.Down, center(pen)})
	require(err == .None && paint.inspect(&state).capture == 2)
	drawing[1].action = 104
	r, err = paint.update(&state,{256,80},1,rows[:],&pal,"",14)
	require(err == .None && has_effect(r.follow_up, .Cancel, 2) && paint.inspect(&state).capture == 0)
	r, err = paint.event(&state, {.Up, center(pen)})
	require(err == .None && !r.activated)
	fmt.println("external widget interaction example passed")
}
