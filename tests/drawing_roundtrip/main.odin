#+build darwin
package main

// Reads back a Japanese canvas at 1x and 2x through gesture, history and persistence.
// Every GPU resource comes from vendor/gekko/gputest and vendor/gekko/gpu: this program holds
// no native handle, selector, blit or instrumentation of its own.

import "core:fmt"
import "core:os"
import "core:slice"
import NS "core:sys/darwin/Foundation"
import d "../../odin/drawing"
import g "../../odin/drawing_input"
import v "../../odin/drawing_view"
import c "../../odin/rich_codec"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import p "../../vendor/gekko/paths"
import t "../../vendor/gekko/text"

// The settled outcome of one offscreen render. Nothing here is a live GPU obligation: by the
// time a Result exists the command is closed (or discarded), the color released and the ticket
// retired. The caller only owns `bytes`.
Result :: struct {
	bytes: []u8, // tightly packed top-down BGRA, caller deletes
	busy:  bool, // frame_destroy answered Busy while the ticket was live
	done:  bool, // the first frame_done succeeded after the terminal wait
	stale: bool, // the duplicate frame_done answered Stale
}

wait_terminal :: proc(k: ^gt.Command) -> gt.Status {
	st := gt.wait(k)
	for st == .Pending {
		st = gt.wait(k)
	}
	return st
}

// Encodes one prepared frame into a private color, stages, submits, waits to a terminal status
// and takes the bytes. Every failure settles first (unsubmitted work discarded, then the live
// ticket retired, then the color released) and is reported; the caller asserts afterwards.
encode_readback :: proc(fx: ^gt.Fixture, frame: ^v.Frame, target: p.Target) -> (res: Result, ok: bool) {
	size := [2]int{target.pixels.x, target.pixels.y}
	color: gt.Color
	if st := gt.make_color(fx, &color, size, .Private); st != .Ok {
		fmt.eprintfln("gputest.make_color %v", st)
		return
	}
	defer if st := gt.release_color(&color); st != .Ok {
		fmt.eprintfln("gputest.release_color %v", st)
		ok = false
	}
	cmd: gt.Command
	if st := gt.begin(fx, &cmd, &color, size); st != .Ok {
		fmt.eprintfln("gputest.begin %v", st)
		return
	}
	// An empty no-op once the command was closed.
	defer if st := gt.discard(&cmd); st != .Ok {
		fmt.eprintfln("gputest.discard %v", st)
		ok = false
	}
	enc, ost := gt.open(&cmd, .Clear, gpu.Clear_Color{0, 0, 0, 1})
	tex := gt.target(&color)
	if ost != .Ok || enc == nil || tex == nil {
		fmt.eprintfln("gputest.open %v", ost)
		return
	}
	sub: v.Submission
	status: v.Error
	{
		NS.scoped_autoreleasepool()
		sub, status = v.frame_encode(frame, enc, tex, target)
	}
	// Unsubmitted work is discarded first, then the live ticket is retired exactly once.
	abandon :: proc(cmd: ^gt.Command, sub: v.Submission) {
		if st := gt.discard(cmd); st != .Ok {fmt.eprintfln("gputest.discard %v", st)}
		if sub.frame != nil {
			if e := v.frame_done(sub); e != .None {fmt.eprintfln("frame_done %v", e)}
		}
	}
	if status != .None {
		fmt.eprintfln("frame_encode %v", status)
		abandon(&cmd, sub)
		return
	}
	res.busy = v.frame_destroy(frame) == .Busy
	if st := gt.end(&cmd); st != .Ok {
		fmt.eprintfln("gputest.end %v", st)
		abandon(&cmd, sub)
		return
	}
	if st := gt.stage_bgra(&cmd, size); st != .Ok {
		fmt.eprintfln("gputest.stage_bgra %v", st)
		abandon(&cmd, sub)
		return
	}
	if st := gt.commit(&cmd); st != .Ok {
		fmt.eprintfln("gputest.commit %v", st)
		abandon(&cmd, sub)
		return
	}
	wst := wait_terminal(&cmd)
	if wst != .Ok {fmt.eprintfln("command did not complete: %v", wst)}
	if wst == .Ok {
		bytes, tst := gt.take_bgra(&cmd)
		if tst == .Ok && len(bytes) == 4 * size.x * size.y {
			res.bytes = bytes
		} else {
			fmt.eprintfln("gputest.take_bgra %v (%d bytes)", tst, len(bytes))
			if bytes != nil {delete(bytes)}
		}
	}
	cst := gt.close(&cmd)
	if cst != .Ok {fmt.eprintfln("gputest.close %v", cst)}
	// The terminal wait has happened (or the command failed terminally): retire the ticket once.
	res.done = v.frame_done(sub) == .None
	res.stale = v.frame_done(sub) == .Stale
	if wst != .Ok || cst != .Ok || res.bytes == nil {
		if res.bytes != nil {delete(res.bytes)}
		res.bytes = nil
		return
	}
	ok = true
	return
}

render :: proc(fx: ^gt.Fixture, painters: v.Painters, doc: ^d.Canvas_Doc, scale: int, preview: ^g.Preview = nil) -> []u8 {
	w, h := 256 * scale, 128 * scale
	target := p.Target{{256, 128}, {w, h}}
	frame: v.Frame
	input := v.Prepare_Input{doc, preview, doc.camera, {8, 8, 240, 112}, {8, 8, 240, 112}, target}
	err: v.Error
	{
		NS.scoped_autoreleasepool()
		err = v.frame_prepare(&frame, painters, input)
	}
	if err != .None {fmt.eprintfln("frame_prepare %v", err)}
	assert(err == .None)
	defer {assert(v.frame_destroy(&frame) == .None)}

	res, ok := encode_readback(fx, &frame, target)
	// Every GPU obligation is settled here, before any assertion can abort.
	assert(ok)
	assert(res.busy)
	assert(res.done)
	assert(res.stale)
	bytes := res.bytes
	for y in 0 ..< h {
		for x in 0 ..< w {
			if x < 8 * scale || x >= w - 8 * scale || y < 8 * scale || y >= h - 8 * scale {
				at := 4 * (w * y + x)
				assert(bytes[at] == 0 && bytes[at + 1] == 0 && bytes[at + 2] == 0 && bytes[at + 3] == 255)
			}
		}
	}
	return bytes
}

check :: proc(fx: ^gt.Fixture, painters: v.Painters, scale: int) {
	docs: [1]d.Canvas_Doc
	doc := &docs[0]
	assert(d.canvas_init(doc, 87, "作図") == .None)
	defer d.canvas_destroy(doc)
	bg := render(fx, painters, doc, scale)
	defer delete(bg)
	_, err := d.add_shape(doc, d.Text{origin = {12, 8}, w = 188, h = 34, label = "日本語の描画"}, {})
	assert(err == .None)
	base := render(fx, painters, doc, scale)
	defer delete(base)
	assert(!slice.equal(bg, base))
	ctrl: g.Controller
	assert(g.init(&ctrl, doc, true) == .None)
	defer g.destroy(&ctrl)
	assert(g.dispatch(&ctrl, g.Set_Bounds{{true, {{8, 8}, {240, 112}}}}).err == .None)
	assert(g.dispatch(&ctrl, g.Set_Tool{.Rect}).err == .None)
	assert(g.dispatch(&ctrl, g.Down{.Left, {26, 52}}).err == .None)
	token := g.state(&ctrl).left
	assert(g.dispatch(&ctrl, g.Move{token, {208, 102}}).err == .None)
	pv, ok := g.preview(&ctrl)
	assert(ok)
	preview := render(fx, painters, doc, scale, &pv)
	defer delete(preview)
	assert(!slice.equal(base, preview))
	assert(.Changed in g.dispatch(&ctrl, g.Up{.Left, token, {208, 102}}).events)
	final := render(fx, painters, doc, scale)
	defer delete(final)
	assert(!slice.equal(preview, final))
	assert(.Changed in g.dispatch(&ctrl, g.Toolbar{.Undo}).events)
	undo := render(fx, painters, doc, scale)
	defer delete(undo)
	assert(slice.equal(base, undo))
	assert(.Changed in g.dispatch(&ctrl, g.Toolbar{.Redo}).events)
	encoded: c.Encoded
	defer c.encoded_destroy(&encoded)
	assert(c.encode(&encoded, {doc_format = "rich", text = "本文", canvases = docs[:]}).code == .None)
	reopened: c.Doc_Envelope
	defer c.destroy(&reopened)
	assert(c.decode(&reopened, c.json(&encoded)).code == .None)
	loaded := c.view(&reopened)
	assert(len(loaded.canvases) == 1)
	after := render(fx, painters, &loaded.canvases[0], scale)
	defer delete(after)
	assert(slice.equal(final, after))
	fmt.printfln("%dx: %d BGRA bytes matched through edit, undo, redo, save and reopen", scale, len(final))
}

// The fixture lives at one stable address on this thread and is destroyed last, after both
// painters. Failures unwind in reverse before reporting.
run :: proc() -> (code: int) {
	fx: gt.Fixture
	if st := gt.init(&fx); st != .Ok {
		fmt.eprintfln("gputest.init %v", st)
		return 1
	}
	defer if st := gt.destroy(&fx); st != .Ok {
		fmt.eprintfln("gputest.destroy %v", st)
		code = 1
	}
	rend := gt.renderer(&fx)
	if rend == nil || !gpu.ready(rend) {
		fmt.eprintln("the fixture renderer is not ready")
		return 1
	}
	pp: p.Painter
	tp: t.Painter
	if e := p.painter_init(&pp, rend); e != .None {
		fmt.eprintfln("paths.painter_init %v", e)
		return 1
	}
	defer p.painter_destroy(&pp)
	if e := t.painter_init(&tp, rend); e != .None {
		fmt.eprintfln("text.painter_init %v", e)
		return 1
	}
	defer t.painter_destroy(&tp)
	for scale in 1 ..= 2 {check(&fx, {rend, &pp, &tp}, scale)}
	return 0
}

main :: proc() {
	os.exit(run())
}
