#+build darwin
package code_pane_bench

// Offscreen timing of the workspace Code pane. No window is shown and no event
// reaches another application. Not part of any check: times on a shared machine
// are not a stable answer. The shaping counters of the tests are the check.
//
//	odin build tests/code_pane/bench -collection:emaki=odin -o:speed -out:$TMPDIR/bench

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"
import sc "emaki:sprite_cache"
import hl "emaki:highlight"
import strip "emaki:strip"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import NS "core:sys/darwin/Foundation"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

SAMPLES :: 60
LINE :: "    let value = compute(input, \"key\") + 1; // a note\n"

Scene :: struct {
	ws:  host.Workspace,
	f:   gt.Fixture,
	app: ^sw.App,
	m:   win.Metrics,
	seq: u32,
	now: u64,
}

scene_open :: proc(s: ^Scene, code: string) -> bool {
	NS.scoped_autoreleasepool()
	specs := [1]host.Pane_Spec{{kind = .Code, title = "Code", width = strip.proportion(1, 1), code_text = code, language = hl.Language_Id.Rust}}
	if host.init(&s.ws, {}, specs[:]) != .None {return false}
	if gt.init(&s.f) != .Ok {return false}
	s.app = new(sw.App)
	s.app.renderer = gt.renderer(&s.f)
	if text.painter_init(&s.app.tp, s.app.renderer) != .None {return false}
	s.app.sprites = sc.Native{painter = &s.app.tp, allocator = context.allocator}
	h := &s.app.host
	if sw.host_init(h, {text = sc.native_backend(&s.app.sprites)}, host.strip_config()) != .Ok {return false}
	s.now = 1
	if host.attach(&s.ws, s.app, s.now) != .None {return false}
	sw.host_focus(h, true, s.now)
	s.m = win.Metrics{width = 980, height = 640, pixel_w = 1960, pixel_h = 1280, scale = 2, revision = 2}
	sw.host_resize(h, sw.metrics_in(s.m), s.now)
	return true
}

scene_close :: proc(s: ^Scene) {
	NS.scoped_autoreleasepool()
	h := &s.app.host
	sw.host_close(h)
	_ = sw.host_destroy(h)
	s.ws.attached, s.ws.app = false, nil
	text.painter_destroy(&s.app.tp)
	free(s.app)
	_ = gt.destroy(&s.f)
	_ = host.destroy(&s.ws)
}

// One whole frame with the GPU wait and, for a settled frame, the readback.
frame :: proc(s: ^Scene) -> (sampled, ok: bool) {
	NS.scoped_autoreleasepool()
	ws := &s.ws
	app := ws.app
	h := &app.host
	s.seq += 1
	s.now += 100
	target := sw.target_of(sw.metrics_in(s.m))
	size := target.pixels
	color: gt.Color
	if gt.make_color(&s.f, &color, size, .Private) != .Ok {return}
	defer gt.release_color(&color)
	k: gt.Command
	if gt.begin(&s.f, &k, &color, size) != .Ok {return}
	committed := false
	defer {
		if committed {gt.close(&k)} else {gt.discard(&k)}
	}
	pass, status := gt.pass(&k, .Clear)
	if status != .Ok || !host.workspace_metrics(ws, s.m) {return}
	cmd := gt.handle(&k)
	if !host.frame_begin(ws, cmd, pass, app.renderer, &app.tp, target, s.m, -1, s.seq) {return}
	defer host.frame_end(ws)
	attempt, idx := sw.host_begin_attempt(h, s.now, s.seq, sw.metrics_in(s.m))
	if attempt != .Go {return}
	ws.frame.slot = idx
	sample := !h.anim
	if !sw.host_encode_slot(h, idx, app.renderer, &app.tp, cmd, pass, target) ||
	   (sample && gt.stage_bgra(&k, size) != .Ok) || !sw.host_encoded(h, idx) {
		sw.host_encode_failed(h, idx, s.now)
		sw.host_end_attempt(h, s.now)
		return
	}
	inc := h.slots[idx].inc
	sw.host_end_attempt(h, s.now)
	if gt.commit(&k) != .Ok {sw.host_reconcile(h, s.seq - 1); return}
	committed = true
	if gt.wait(&k) != .Ok {return}
	sw.host_reconcile(h, s.seq)
	if sw.host_complete(h, idx, inc, true) != .Done {return}
	if !sample {return false, true}
	px, result := gt.take_bgra(&k)
	if result != .Ok {return}
	delete(px)
	return true, true
}

settle :: proc(s: ^Scene) -> bool {
	for _ in 0 ..< 2000 {
		sampled, ok := frame(s)
		if !ok {return false}
		if sampled {return true}
	}
	return false
}

report :: proc(label: string, values: []f64) {
	slice.sort(values)
	fmt.printf("%-28s median %8.3f ms  p95 %8.3f ms\n", label, values[len(values) / 2], values[len(values) * 95 / 100])
}

millis :: proc(d: time.Duration) -> f64 {
	return f64(d) / f64(time.Millisecond)
}

run :: proc(name, code: string) -> bool {
	s: Scene
	if !scene_open(&s, code) {return false}
	defer scene_close(&s)
	for _ in 0 ..< 3 {
		if !settle(&s) {return false}
	}
	insert, after, unchanged: [SAMPLES]f64
	for i in 0 ..< SAMPLES {
		s.now += 100
		start := time.tick_now()
		if !sw.host_key(&s.app.host, {code = 0, text = "x"}, s.now) {return false}
		insert[i] = millis(time.tick_since(start))
		start = time.tick_now()
		if !settle(&s) {return false}
		after[i] = millis(time.tick_since(start))
		start = time.tick_now()
		if !settle(&s) {return false}
		unchanged[i] = millis(time.tick_since(start))
	}
	fmt.printf("--- %s\n", name)
	report("insert one character", insert[:])
	report("draw after the key", after[:])
	report("draw again, unchanged", unchanged[:])
	return true
}

main :: proc() {
	many := strings.repeat(LINE, 100_000, context.allocator)
	defer delete(many)
	few := many[:len(LINE) * 100]
	// Short tokens, so that no sprite passes the bitmap limit on the base either.
	long := strings.repeat("let a = f(b); ", 20_000 / 14, context.allocator)
	defer delete(long)
	if !run("100 lines", few) || !run("100,000 lines", many) || !run("one line of 20,000 bytes", long) {
		fmt.eprintln("bench failed")
	}
}
