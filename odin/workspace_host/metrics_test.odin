#+build darwin
#+test
package emaki_workspace_host

import "core:testing"
import sw "../strip_window"
import win "../../vendor/gekko/window"

@(test)
rich_requires_matching_native_sample :: proc(t: ^testing.T) {
	ws: Workspace
	b := Pane_Box{ws = &ws}
	pl := sw.Placement{logical = {800, 600}, pixels = {1600, 1200}, scale = {2, 2}}
	m := win.Metrics{width = 800, height = 600, pixel_w = 1600, pixel_h = 1200, scale = 2, revision = 1}
	_, available := rich_metrics_now(&b, pl)
	testing.expect(t, !available)
	testing.expect(t, workspace_metrics(&ws, m))
	ws.frame = Frame_Scope{valid = true, metrics = m}
	m.revision += 1
	testing.expect(t, workspace_metrics(&ws, m))
	_, stale := rich_metrics_now(&b, pl)
	testing.expect(t, !stale)
	ws.frame.metrics = m
	got, fresh := rich_metrics_now(&b, pl)
	testing.expect(t, fresh && got == m)
	pl.pixels[0] -= 1
	_, mismatch := rich_metrics_now(&b, pl)
	testing.expect(t, !mismatch)
	pl.pixels[0] += 1
	pl.logical[1] -= 1
	_, changed := rich_metrics_now(&b, pl)
	testing.expect(t, !changed)
	pl.logical[1] += 1
	for bad in ([2]win.Metrics{{}, {width=800, height=600, pixel_w=1600, pixel_h=1200, scale=-1}}) {
		testing.expect(t, workspace_metrics(&ws, m))
		testing.expect(t, !workspace_metrics(&ws, bad))
		_, reused := rich_metrics_now(&b, pl)
		testing.expect(t, !reused)
	}
}

@(test)
number_commands_respect_modifiers_and_composition :: proc(t: ^testing.T) {
	for code, i in ([5]u16{18, 19, 20, 21, 23}) {
		key := win.Key{kind=.Down, modifiers={.Command}, key_code=code}
		testing.expect_value(t, focus_digit(key), i+1)
		key.modifiers += {.Caps_Lock}
		testing.expect_value(t, focus_digit(key), i+1)
		key.modifiers += {.Shift}
		testing.expect_value(t, focus_digit(key), 0)
		key.modifiers = {.Command}
		key.is_repeat = true
		testing.expect_value(t, focus_digit(key), 0)
		key.is_repeat, key.kind = false, .Up
		testing.expect_value(t, focus_digit(key), 0)
	}
	ws: Workspace
	b := Pane_Box{kind=.Rich, panel_ready=true}
	ws.boxes[0], ws.nboxes = &b, 1
	testing.expect(t, !composing(&ws))
	b.panel.comp.active = true
	testing.expect(t, composing(&ws))
}

@(test)
older_frame_cannot_republish_after_revision_only_resize :: proc(t: ^testing.T) {
	ws: Workspace
	original := win.Metrics{width=640, height=480, pixel_w=1280, pixel_h=960, scale=2, revision=4}
	latest := original
	latest.revision += 1
	testing.expect(t,workspace_metrics(&ws,original))
	ws.published = true
	testing.expect(t,workspace_metrics(&ws,latest))
	testing.expect(t,!ws.published)
	testing.expect(t,!workspace_metrics(&ws,original))
	testing.expect(t,ws.have_metrics && ws.metrics == latest && !ws.published)
}

// A pixel-only resize invalidates an otherwise matching logical placement.
@(test)
rich_rejects_old_pixels_after_pixel_only_resize :: proc(t: ^testing.T) {
 ws: Workspace
 b := Pane_Box{ws = &ws}
 old := win.Metrics{width=640, height=480, pixel_w=1280, pixel_h=960, scale=2, revision=1}
 next := old
 next.pixel_w = 1279
 next.revision = 2
 placement := sw.Placement{logical={640, 480}, pixels={1280, 960}, scale={2, 2}}
 testing.expect(t, workspace_metrics(&ws, old))
 ws.frame = Frame_Scope{valid=true, metrics=old}
 _, before := rich_metrics_now(&b, placement)
 testing.expect(t, before)
 testing.expect(t, workspace_metrics(&ws, next))
 _, stale := rich_metrics_now(&b, placement)
 testing.expect(t, !stale)
 ws.frame.metrics = next
 _, old_pixels := rich_metrics_now(&b, placement)
 testing.expect(t, !old_pixels)
 placement.pixels[0] = 1279
 _, fresh := rich_metrics_now(&b, placement)
 testing.expect(t, fresh)
}

// Oversized positive metrics satisfy the strip's weaker predicate; the installed
// workspace resize hook must withhold them and invalidate published geometry.
@(test)
resize_hook_withholds_oversized_metrics :: proc(t: ^testing.T) {
 ws: Workspace
 app: sw.App
 app.cfg.user = &ws
 ws.app = &app
 old := win.Metrics{width=640, height=480, pixel_w=1280, pixel_h=960, scale=2, revision=1}
 testing.expect(t, workspace_metrics(&ws, old))
 ws.published = true
 before := app.host.metrics
 bad := win.Metrics{width=16385, height=480, pixel_w=16385, pixel_h=480, scale=1, revision=2}
 workspace_resize(nil, &app, bad)
 testing.expect(t, !ws.have_metrics && !ws.published)
 testing.expect(t, app.host.metrics == before)
}

@(test)
suspend_and_reject_before_strip :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t,&ws,&app)
	if !pointer_fixture(t,&ws,&app,.Document) {return}
	app.cfg.user = &ws
	h,b := &app.host,ws.boxes[0]
	at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
	if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)) {return}
	prior := h.metrics
	workspace_resize(nil,&app,{revision=2})
	testing.expect(t,!ws.failed && ws.metrics_suspended && !ws.published && !h.hits_ok && h.metrics==prior)
	testing.expect(t,!b.doc_drag && !h.child_cap.active && h.cnt.child_cancels==1)
	m := win.Metrics{width=900,height=600,pixel_w=900,pixel_h=600,scale=1,revision=1}
	workspace_resize(nil,&app,m)
	testing.expect(t,ws.metrics_suspended && !ws.have_metrics && h.metrics==prior)
	m.revision = 3
	workspace_resize(nil,&app,m)
	testing.expect(t,!ws.metrics_suspended && ws.have_metrics && !ws.published && h.metrics.width==900)
	m.pixel_w,m.revision = 16385,4
	workspace_resize(nil,&app,m)
	testing.expect(t,ws.failed && ws.first_err==.Invalid && !ws.have_metrics && !h.hits_ok && h.metrics.pixel_w==900)
	for width in ([2]f64{-1,0.5}) {
		m.pixel_w,m.width = 1,width
		valid,suspended := validate_window_metrics(m)
		testing.expect(t,!valid && !suspended)
	}
}

// A suspended surface is distinct from malformed negative dimensions, and a
// valid sample must become usable again after either kind of rejected sample.
@(test)
metrics_zero_negative_and_recovery :: proc(t: ^testing.T) {
	base := win.Metrics{width=640, height=480, pixel_w=1280, pixel_h=960, scale=2, revision=1}
	zero := base
	zero.pixel_w = 0
	ok, suspended := validate_window_metrics(zero)
	testing.expect(t, !ok && suspended)
	negative := base
	negative.pixel_h = -1
	ok, suspended = validate_window_metrics(negative)
	testing.expect(t, !ok && !suspended)
	ok, suspended = validate_window_metrics(base)
	testing.expect(t, ok && !suspended)
}

@(test)
drawable_precedes_resize_under_capture :: proc(t: ^testing.T) {
	for scenario in 0..<4 {
		pixels,busy := scenario%2 == 1,scenario >= 2
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t,&ws,&app)
		if !pointer_fixture(t,&ws,&app,.Document) {return}
		app.cfg.user = &ws
		h,b := &app.host,ws.boxes[0]
		old := win.Metrics{width=960,height=600,pixel_w=960,pixel_h=600,scale=1,revision=1}
		ws.metrics,ws.metrics_revision = old,old.revision
		at := [2]f64{b.body_clip.x+30,b.body_clip.y+16}
		if !testing.expect(t,route_pointer(&ws,{phase=.Down,pos=at,token=1,click_count=1},1)) {return}
		if !testing.expect(t,ws.st.held != 0 && h.child_cap.active && b.doc_drag) {return}
		testing.expect(t,admit_draw_metrics(nil,&app,old) && ws.published && b.doc_drag)
		next := old
		next.revision += 1
		if pixels {next.pixel_w += 1}
		if busy && !testing.expect(t,sw.host_enter(h)) {return}
		admitted := admit_draw_metrics(nil,&app,next)
		if busy {
			a := ws.st.authorization
			testing.expect(t,h.pend_resize != nil && h.child_cap.active && h.cnt.child_cancels == 0)
			testing.expect(t,ws.st.held == 0 && a.kind == 7 && a.token == 1 && b.doc_drag)
			testing.expect(t,route_pointer(&ws,{phase=.Up,pos=at,token=1},2))
			testing.expect(t,ws.st.count == 1 && ws.st.authorization == a && b.doc_drag)
			sw.host_leave(h,2)
			// A pixel change cancels during strip resize. Revision alone
			// requires the workspace to settle the original capture.
			testing.expect(t,h.metrics.revision == next.revision && h.child_cap.active == !pixels)
			drain_pointer(&ws,2)
			testing.expect(t,ws.st.count == 0 && !h.busy)
		}
		if !testing.expect(t,admitted) {return}
		testing.expect(t,!ws.published && !b.doc_drag && !h.child_cap.active && h.cnt.child_cancels == 1)
		testing.expect(t,ws.st.held == 0 && ws.st.authorization.kind == 0 && ws.st.callback_borrow.kind == 0)
		testing.expect(t,!admit_draw_metrics(nil,&app,old) && ws.retry_display && ws.metrics == next)
		testing.expect(t,h.metrics == sw.metrics_in(next) && !ws.published && !ws.failed)
		ws.frame = {valid=true,seq=2,slot=-1,metrics=next,prior_frames=h.cnt.frames}
		a,i := sw.host_begin_attempt(h,2,2,sw.metrics_in(next))
		if !testing.expect_value(t,a,sw.Attempt.Go) {return}
		testing.expect(t,sw.host_encoded(h,i))
		sw.host_end_attempt(h,2)
		sw.host_reconcile(h,2)
		if h.lc.slots[i].state == .Submitted {_ = sw.host_complete(h,i,h.lc.slots[i].inc,true)}
		frame_end(&ws)
		testing.expect(t,ws.published && b.placement.pixels.x == next.pixel_w && h.cnt.child_cancels == 1)
	}
}
