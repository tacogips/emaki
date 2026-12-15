#+build darwin
#+test
package hop_route

// Pure decision tests, plus the production transitions (apply, sync, cancel) driven against
// real components: an editor.Engine, ui.Window, Metal renderer, metalview.View and hop
// Controller, rendered offscreen at 1x and 2x and read back through a blit. No native window
// or GUI. A machine without a Metal device fails the Metal test (an unverified check, not a
// pass).

import "core:math"
import "core:testing"
import "../../document"
import "../../editor"
import "../../hop"
import mv "../../metalview"
import "../../vim"
import metal "../../../vendor/gekko/metal"
import ui "../../../vendor/gekko/ui"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

// ---- keys --------------------------------------------------------------------------------

@(test)
test_classify_exact_chords :: proc(t: ^testing.T) {
	ev := Key_Event{chars = "j", command = true}
	testing.expect_value(t, classify(ev), Chord.Word)
	ev.chars = "J" // Caps Lock or Shift layers deliver either case
	testing.expect_value(t, classify(ev), Chord.Word)
	ev.shift = true
	testing.expect_value(t, classify(ev), Chord.Line)
	ev.control = true
	testing.expect_value(t, classify(ev), Chord.Char_Row)
	ev.shift = false
	testing.expect_value(t, classify(ev), Chord.Char)

	// Rejections: no Command, Option, function flags, other letters, multi-scalar strings.
	testing.expect_value(t, classify(Key_Event{chars = "j"}), Chord.None)
	testing.expect_value(t, classify(Key_Event{chars = "j", control = true, shift = true}), Chord.None)
	testing.expect_value(t, classify(Key_Event{chars = "j", command = true, option = true}), Chord.None)
	testing.expect_value(t, classify(Key_Event{chars = "j", command = true, extra = true}), Chord.None)
	testing.expect_value(t, classify(Key_Event{chars = "k", command = true}), Chord.None)
	testing.expect_value(t, classify(Key_Event{chars = "jj", command = true}), Chord.None)
	testing.expect_value(t, classify(Key_Event{chars = "", command = true}), Chord.None)
	// The existing Command mapping stays free.
	for c in ([]string{"a", "c", "x", "v", "s", "z"}) {
		testing.expect_value(t, classify(Key_Event{chars = c, command = true}), Chord.None)
		testing.expect_value(t, classify(Key_Event{chars = c, command = true, shift = true}), Chord.None)
	}
}

@(test)
test_decode_scalar_never_truncates_or_synthesizes :: proc(t: ^testing.T) {
	r, ok := decode_scalar(Key_Event{typed = "a"})
	testing.expect(t, ok && r == 'a', "plain")
	r, ok = decode_scalar(Key_Event{typed = "A", shift = true})
	testing.expect(t, ok && r == 'A', "shifted keeps case")
	r, ok = decode_scalar(Key_Event{typed = "é"})
	testing.expect(t, ok && r == 'é', "non-ASCII scalar")
	r, ok = decode_scalar(Key_Event{typed = "😀"})
	testing.expect(t, ok && r == '😀', "four-byte scalar")
	bad := []Key_Event {
		{typed = ""}, // dead key or failed conversion
		{typed = "ab"}, // multiple scalars
		{typed = "é"}, // two scalars
		{typed = "\xff"}, // malformed
		{typed = "\x01"}, // control
		{typed = "\x1b"},
		{typed = "\x7f"},
		{typed = "\u0085"},
		{typed = ""}, // function key range
		{typed = "a", control = true},
		{typed = "a", command = true},
		{typed = "a", option = true},
		{typed = "a", extra = true},
	}
	for ev in bad {
		_, ok = decode_scalar(ev)
		testing.expectf(t, !ok, "%q must not decode", ev.typed)
	}
}

@(test)
test_escape_detection :: proc(t: ^testing.T) {
	testing.expect(t, is_escape(Key_Event{key_code = KEY_ESCAPE}), "Escape key code")
	testing.expect(t, is_escape(Key_Event{chars = "\x1b"}), "Escape character")
	testing.expect(t, is_escape(Key_Event{chars = "[", control = true}), "Ctrl-[")
	testing.expect(t, !is_escape(Key_Event{chars = "["}), "plain [")
	testing.expect(t, !is_escape(Key_Event{key_code = KEY_ESCAPE, command = true}), "Command-Escape")
}

@(test)
test_vim_start_eligibility :: proc(t: ^testing.T) {
	testing.expect(t, vim_allows_start(false, .Visual, true, 3), "disabled Vim never refuses")
	for m in ([]vim.Mode{.Normal, .Insert, .Replace}) {
		testing.expect(t, vim_allows_start(true, m, false, 0), "stable mode")
		testing.expect(t, !vim_allows_start(true, m, true, 0), "prompt")
		testing.expect(t, !vim_allows_start(true, m, false, 1), "pending prefix or count")
	}
	for m in ([]vim.Mode{.Visual, .Visual_Line, .Operator_Pending}) {
		testing.expect(t, !vim_allows_start(true, m, false, 0), "anchor or operator state")
	}
}

// ---- the ordered decision ----------------------------------------------------------------

live_facts :: proc() -> Facts {
	return Facts{has_event = true, alive = true, focused = true, start_ok = true}
}

@(test)
test_decide_priority_order :: proc(t: ^testing.T) {
	f := live_facts()
	testing.expect_value(t, decide(f), Decision.Pass) // idle ordinary key

	// Detached, nil, failed, nested, busy, unfocused: no Hop mutation at all.
	for i in 0 ..< 5 {
		g := live_facts()
		g.chord = .Word
		switch i {
		case 0:
			g.has_event = false
		case 1:
			g.alive = false
		case 2:
			g.nested = true
		case 3:
			g.busy = true
		case 4:
			g.focused = false
		}
		g.active = true
		testing.expect_value(t, decide(g), Decision.Pass)
	}

	// A recognized start is consumed even when refused, ignored when held.
	g := live_facts()
	g.chord = .Line
	testing.expect_value(t, decide(g), Decision.Start)
	g.start_ok = false
	testing.expect_value(t, decide(g), Decision.Consume)
	g.active = true
	testing.expect_value(t, decide(g), Decision.Cancel) // a refused restart clears the old session
	g = live_facts()
	g.chord, g.repeat = .Char, true
	testing.expect_value(t, decide(g), Decision.Consume)

	// Repeats of an owned key are consumed, idle or not.
	g = live_facts()
	g.owned_repeat = true
	testing.expect_value(t, decide(g), Decision.Consume)

	// Command equivalents: idle passes, active cancels first and continues once.
	g = live_facts()
	g.command, g.equivalent = true, true
	testing.expect_value(t, decide(g), Decision.Pass)
	g.active = true
	testing.expect_value(t, decide(g), Decision.Cancel_Command)

	// A non-Command equivalent probe never feeds a key.
	g = live_facts()
	g.equivalent, g.active, g.scalar = true, true, true
	testing.expect_value(t, decide(g), Decision.Pass)

	// Active ownership: Escape cancels, a scalar feeds, anything else cancels and is consumed.
	g = live_facts()
	g.active = true
	g.escape = true
	testing.expect_value(t, decide(g), Decision.Cancel)
	g.escape, g.scalar = false, true
	testing.expect_value(t, decide(g), Decision.Feed)
	g.start_ok = false // permission lost since the start: cancel, never feed
	testing.expect_value(t, decide(g), Decision.Cancel)
	g.start_ok = true
	g.scalar = false
	testing.expect_value(t, decide(g), Decision.Cancel)
	g.command = true
	testing.expect_value(t, decide(g), Decision.Cancel_Command)
}

// Exhaustive: the decision never both feeds or starts Hop and passes the same facts to the
// editor, and every non-Pass result is consumed or continues exactly once.
@(test)
test_decide_exhaustive_ownership :: proc(t: ^testing.T) {
	// Thirteen independent facts, each with its own bit (`repeat` and `owned_repeat` are
	// distinct: a held chord with no consumed key, and a consumed key with repeat unset, are
	// both exercised), times the five chord classes: 2^13 * 5 combinations.
	bools :: proc(n, i: int) -> bool {
		return (n >> uint(i)) & 1 == 1
	}
	// The reference table: a flat, first-match guard list written from the contract, not from
	// the structure of `decide`.
	expected :: proc(f: Facts) -> Decision {
		live := f.has_event && f.alive && !f.nested && !f.busy && f.focused
		switch {
		case !live:
			return .Pass
		case f.owned_repeat:
			return .Consume
		case f.chord != .None && f.repeat:
			return .Consume
		case f.chord != .None && f.start_ok:
			return .Start
		case f.chord != .None && f.active:
			return .Cancel
		case f.chord != .None:
			return .Consume
		case f.equivalent && !f.command:
			return .Pass
		case !f.active:
			return .Pass
		case f.command:
			return .Cancel_Command
		case f.escape || !f.start_ok || !f.scalar:
			return .Cancel
		}
		return .Feed
	}
	seen: [Decision]int
	for n in 0 ..< (1 << 13) {
		f := Facts {
			has_event    = bools(n, 0),
			alive        = bools(n, 1),
			nested       = bools(n, 2),
			busy         = bools(n, 3),
			focused      = bools(n, 4),
			equivalent   = bools(n, 5),
			command      = bools(n, 6),
			escape       = bools(n, 7),
			scalar       = bools(n, 8),
			active       = bools(n, 9),
			start_ok     = bools(n, 10),
			owned_repeat = bools(n, 11),
			repeat       = bools(n, 12),
		}
		for c in Chord {
			f.chord = c
			d := decide(f)
			seen[d] += 1
			if d != expected(f) {
				testing.expectf(t, false, "facts %v: decide %v, table %v", f, d, expected(f))
				return
			}
			if !available(f) {
				testing.expect(t, d == .Pass, "an unavailable host never runs Hop")
			}
			if d == .Start {
				testing.expect(t, c != .None && f.start_ok && !f.repeat && !f.owned_repeat, "start eligibility")
			}
			if d == .Feed {
				testing.expect(t, f.active && f.scalar && f.start_ok && !f.command && !f.escape && c == .None, "feed needs an active, permitted session")
			}
			if d == .Cancel_Command {
				testing.expect(t, f.active && f.command && c == .None, "command cancellation")
			}
		}
	}
	for d in Decision {
		testing.expectf(t, seen[d] > 0, "decision %v is reachable", d)
	}
}

// The consumed-key guard: sampling is read-only, and only an available delivery (other than a
// passing non-Command equivalent probe) releases or records the key.
@(test)
test_own_guard_mutates_only_when_available :: proc(t: ^testing.T) {
	ev := Key_Event{key_code = 38, chars = "j", command = true}
	base := live_facts()
	base.chord = .Word

	// Reading never mutates.
	o := Own{code = 38, valid = true}
	rep := Key_Event{key_code = 38, repeat = true}
	testing.expect(t, owned_repeat_of(o, rep), "repeat of the consumed key")
	testing.expect(t, !owned_repeat_of(o, Key_Event{key_code = 39, repeat = true}), "other key")
	testing.expect(t, !owned_repeat_of(o, Key_Event{key_code = 38}), "a fresh press is not a repeat")
	testing.expect(t, o == Own{code = 38, valid = true}, "sampling left the guard alone")

	// Every unavailable delivery leaves the guard untouched, whatever the decision.
	for i in 0 ..< 5 {
		f := base
		switch i {
		case 0:
			f.has_event = false
		case 1:
			f.alive = false
		case 2:
			f.nested = true
		case 3:
			f.busy = true
		case 4:
			f.focused = false
		}
		g := Own{code = 99, valid = true}
		own_end(&g, f, decide(f), ev)
		testing.expectf(t, g == Own{code = 99, valid = true}, "unavailable fact %d mutated the guard", i)
		g = Own{}
		own_end(&g, f, decide(f), ev)
		testing.expectf(t, g == Own{}, "unavailable fact %d recorded a key", i)
	}

	// An available fresh start records its key; a later fresh ordinary key releases it.
	g := Own{}
	own_end(&g, base, decide(base), ev)
	testing.expect(t, g == Own{code = 38, valid = true}, "start recorded")
	idle := live_facts()
	own_end(&g, idle, decide(idle), Key_Event{key_code = 0, chars = "a"})
	testing.expect(t, !g.valid, "a fresh ordinary press releases the consumed key")

	// A non-Command equivalent probe that passes leaves the guard for the keyDown: that follows.
	g = Own{code = 38, valid = true}
	probe := live_facts()
	probe.equivalent = true
	testing.expect_value(t, decide(probe), Decision.Pass)
	own_end(&g, probe, .Pass, Key_Event{key_code = 0, chars = "a"})
	testing.expect(t, g == Own{code = 38, valid = true}, "a passing probe did not release")

	// A repeat never releases or re-records.
	g = Own{code = 38, valid = true}
	own_end(&g, idle, .Pass, Key_Event{key_code = 0, repeat = true})
	testing.expect(t, g == Own{code = 38, valid = true}, "a repeat leaves the guard")
}

// ---- prompt text -------------------------------------------------------------------------

@(test)
test_prompt_text_iff_awaiting :: proc(t: ^testing.T) {
	testing.expect_value(t, prompt_text(View{}), "")
	testing.expect_value(t, prompt_text(View{phase = .Await_Query}), PROMPT_CHAR)
	testing.expect_value(t, prompt_text(View{phase = .Await_Query, row_only = true}), PROMPT_ROW)
	testing.expect_value(t, prompt_text(View{phase = .Choosing, row_only = true}), "")
}

// ---- production transitions on real components -------------------------------------------

Harness :: struct {
	eng:      editor.Engine,
	scene:    ui.Window,
	renderer: metal.Renderer,
	view:     mv.View,
	ctl:      hop.Controller,
	up:       bool,
}

harness_init :: proc(t: ^testing.T, h: ^Harness, src: string) -> bool {
	h^ = {}
	if !testing.expect_value(t, editor.engine_init(&h.eng, src, editor.config_default(), context.allocator), editor.Error.None) {
		return false
	}
	ui.window_init(&h.scene)
	if msg := metal.renderer_init(&h.renderer); !testing.expectf(t, msg == "", "renderer_init: %s", msg) {
		ui.window_close(&h.scene)
		editor.engine_destroy(&h.eng)
		return false
	}
	id, idok := ui.window_allocate_id(&h.scene)
	testing.expect(t, idok)
	if verr := mv.init(&h.view, &h.eng, &h.scene, id, &h.renderer, mv.style_default()); !testing.expectf(t, verr == .None, "view init: %v", verr) {
		metal.renderer_destroy(&h.renderer)
		ui.window_close(&h.scene)
		editor.engine_destroy(&h.eng)
		return false
	}
	h.up = true
	if !testing.expect_value(t, hop.controller_init(&h.ctl, &h.eng, &h.view, hop.DEFAULT_KEYS, {}, context.allocator), hop.Error.None) {
		harness_destroy(h)
		return false
	}
	return true
}

harness_destroy :: proc(h: ^Harness) {
	if !h.up {
		return
	}
	hop.controller_destroy(&h.ctl)
	mv.destroy(&h.view)
	ui.window_close(&h.scene)
	editor.engine_destroy(&h.eng)
	metal.renderer_destroy(&h.renderer)
	h^ = {}
}

params_for :: proc(lw, lh: f64, scale: int) -> mv.Prepare_Params {
	r := ui.Rect{0, 0, f32(lw), f32(lh)}
	return mv.Prepare_Params{logical = {lw, lh}, pixels = {int(lw) * scale, int(lh) * scale}, viewport = r, bounds = r}
}

Image :: struct {
	pixels: []byte, // top-down BGRA
	w, h:   int,
}

// Encodes one frame through the controller (base plus labels when Choosing), waits for
// successful GPU completion, reports the token once and returns the pixels.
render :: proc(t: ^testing.T, h: ^Harness, p: mv.Prepare_Params) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, hgt := p.pixels.x, p.pixels.y
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(hgt), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := h.renderer.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "target allocation") {
		return
	}
	defer tex->release()
	stride := (4 * w + 255) / 256 * 256
	buffer := h.renderer.device->newBufferWithLength(NS.UInteger(stride * hgt), MTL.ResourceOptions{})
	if !testing.expect(t, buffer != nil, "readback buffer") {
		return
	}
	defer buffer->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := h.renderer.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		return
	}
	tok, err, verr := hop.controller_encode(&h.ctl, cmd, rpd, tex, p)
	if !testing.expectf(t, err == .None, "controller_encode: %v (view %v)", err, verr) {
		return
	}
	blit := cmd->blitCommandEncoder()
	if !testing.expect(t, blit != nil, "blit encoder") {
		hop.controller_frame_complete(&h.ctl, tok, false)
		return
	}
	blit->copyFromTexture(tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(w), NS.UInteger(hgt), 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * hgt))
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	completed := cmd->status() == .Completed
	hop.controller_frame_complete(&h.ctl, tok, completed)
	if !testing.expectf(t, completed, "command status %v", cmd->status()) {
		return
	}
	src := ([^]byte)(buffer->contents())[:stride * hgt]
	pixels := make([]byte, w * hgt * 4)
	for y in 0 ..< hgt {
		copy(pixels[y * w * 4:(y + 1) * w * 4], src[y * stride:y * stride + w * 4])
	}
	return Image{pixels = pixels, w = w, h = hgt}, true
}

image_destroy :: proc(img: ^Image) {
	delete(img.pixels)
	img^ = {}
}

images_equal :: proc(a, b: Image) -> bool {
	if a.w != b.w || a.h != b.h || len(a.pixels) != len(b.pixels) {
		return false
	}
	for i in 0 ..< len(a.pixels) {
		if a.pixels[i] != b.pixels[i] {
			return false
		}
	}
	return true
}

// Pixels within tolerance of the badge fill colour (the labels in pixels).
count_fill :: proc(img: Image, fill: [4]f32) -> (n: int) {
	want := [3]int{c8(fill.r), c8(fill.g), c8(fill.b)}
	for i := 0; i + 3 < len(img.pixels); i += 4 {
		got := [3]int{int(img.pixels[i + 2]), int(img.pixels[i + 1]), int(img.pixels[i + 0])}
		if abs(got.r - want.r) <= 3 && abs(got.g - want.g) <= 3 && abs(got.b - want.b) <= 3 {
			n += 1
		}
	}
	return
}

c8 :: proc(x: f32) -> int {
	return int(math.floor(f64(x) * 255 + 0.5))
}

FIXTURE :: "one two three\nfour five six\nseven eight nine\n"

@(test)
test_route_start_feed_cancel_in_pixels_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h := new(Harness)
		defer free(h)
		if !harness_init(t, h, FIXTURE) {
			return
		}
		defer harness_destroy(h)
		p := params_for(360, 200, scale)
		if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {
			return
		}
		fill := h.ctl.style.fill

		base, ok := render(t, h, p)
		if !ok {
			return
		}
		defer image_destroy(&base)
		testing.expectf(t, count_fill(base, fill) == 0, "%dx: the base frame has no badge pixels", scale)

		// Word start shows labels in pixels.
		st := apply(&h.ctl, .Start, .Word, 0, p)
		testing.expect_value(t, st.err, hop.Error.None)
		testing.expect(t, st.consumed && st.changed, "start consumed and visible")
		testing.expect_value(t, st.after.phase, hop.Phase.Choosing)
		testing.expect(t, st.after.live > 1, "several labels")
		labels, lok := render(t, h, p)
		if !lok {
			return
		}
		defer image_destroy(&labels)
		testing.expectf(t, !images_equal(base, labels), "%dx: labels change pixels", scale)
		testing.expectf(t, count_fill(labels, fill) > 0, "%dx: badge fill pixels are drawn", scale)

		// Cancellation restores the base pixels and leaves the selection untouched.
		sel0 := editor.engine_selection(&h.eng)
		cs := cancel(&h.ctl)
		testing.expect(t, cs.changed && cs.after.phase == .Idle, "cancel removes the labels")
		testing.expect_value(t, editor.engine_selection(&h.eng), sel0)
		again := cancel(&h.ctl)
		testing.expect(t, !again.changed, "cancellation is idempotent")
		cancelled, cok := render(t, h, p)
		if !cok {
			return
		}
		defer image_destroy(&cancelled)
		testing.expectf(t, images_equal(base, cancelled), "%dx: cancelled frame equals the base", scale)

		// Char: the pending state is observable, no labels yet, then a query shows labels.
		st = apply(&h.ctl, .Start, .Char, 0, p)
		testing.expect_value(t, st.after.phase, hop.Phase.Await_Query)
		testing.expect_value(t, prompt_text(st.after), PROMPT_CHAR)
		await, aok := render(t, h, p)
		if !aok {
			return
		}
		defer image_destroy(&await)
		testing.expectf(t, images_equal(base, await), "%dx: awaiting a character draws no labels", scale)
		st = apply(&h.ctl, .Feed, .None, 'e', p)
		testing.expect_value(t, st.after.phase, hop.Phase.Choosing)
		testing.expect(t, st.changed, "query reveals labels")

		// Row-only restart replaces the session and reports the row prompt.
		st = apply(&h.ctl, .Start, .Char_Row, 0, p)
		testing.expect_value(t, prompt_text(st.after), PROMPT_ROW)
		testing.expect(t, st.after.row_only, "row restriction")
		cancel(&h.ctl)

		// A fresh Word hop jumps through its first label: exactly one selection change, no
		// edit, and no badge pixel survives.
		rev := editor.engine_revision(&h.eng)
		text0 := editor.engine_text(&h.eng)
		apply(&h.ctl, .Start, .Word, 0, p)
		testing.expect(t, h.ctl.s.depth >= 1 && len(h.ctl.s.targets) > 0, "targets ranked")
		want := h.ctl.s.targets[0].byte
		for j in 0 ..< h.ctl.s.depth {
			key := h.ctl.s.keys[0]
			st = apply(&h.ctl, .Feed, .None, key, p)
			_ = j
		}
		testing.expect_value(t, st.after.phase, hop.Phase.Idle)
		sel := editor.engine_selection(&h.eng)
		testing.expect(t, sel.anchor == want && sel.head == want, "collapsed at the first target")
		testing.expect_value(t, editor.engine_revision(&h.eng), rev)
		testing.expect(t, editor.engine_text(&h.eng) == text0, "text unchanged")
		jumped, jok := render(t, h, p)
		if !jok {
			return
		}
		defer image_destroy(&jumped)
		testing.expectf(t, count_fill(jumped, fill) == 0, "%dx: no badge survives the jump", scale)
		testing.expect_value(t, h.ctl.outstanding, 0)
	}
}

// Encodes and finishes one frame on the GPU but does NOT report its token: the frame stays
// outstanding on the controller, as a host frame whose completion has not been drained yet.
render_hold :: proc(t: ^testing.T, h: ^Harness, p: mv.Prepare_Params) -> (tok: mv.Frame_Token, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(p.pixels.x), NS.UInteger(p.pixels.y), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := h.renderer.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "target allocation") {
		return
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := h.renderer.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		return
	}
	token, err, verr := hop.controller_encode(&h.ctl, cmd, rpd, tex, p)
	if !testing.expectf(t, err == .None, "controller_encode: %v (view %v)", err, verr) {
		return
	}
	cmd->commit()
	cmd->waitUntilCompleted()
	if !testing.expectf(t, cmd->status() == .Completed, "command status %v", cmd->status()) {
		hop.controller_frame_complete(&h.ctl, token, false)
		return
	}
	return token, true
}

// Scale churn with a frame in flight: the host defers instead of retiring more sprites, and
// the retirement list drains to empty once the outstanding frames complete.
@(test)
test_route_retirement_is_bounded_under_scale_churn :: proc(t: ^testing.T) {
	h := new(Harness)
	defer free(h)
	if !harness_init(t, h, FIXTURE) {
		return
	}
	defer harness_destroy(h)
	p1 := params_for(360, 200, 1)
	if !testing.expect_value(t, mv.prepare(&h.view, p1), mv.Error.None) {
		return
	}
	testing.expect(t, !retirement_blocked(&h.ctl, &h.view), "idle controller never blocks")
	apply(&h.ctl, .Start, .Word, 0, p1)
	testing.expect_value(t, observe(&h.ctl).phase, hop.Phase.Choosing)
	a, aok := render_hold(t, h, p1)
	if !aok {
		return
	}
	testing.expect_value(t, h.ctl.outstanding, 1)
	testing.expect(t, len(h.ctl.glyphs) > 0, "labels are cached")
	testing.expect(t, !retirement_blocked(&h.ctl, &h.view), "same raster key: no rebuild, no block")

	// The scale changes while frame A is still in flight; the user starts a new session at the
	// new scale. Its first encode would rebuild the cache against the old raster key.
	p2 := params_for(360, 200, 2)
	if !testing.expect_value(t, mv.prepare(&h.view, p2), mv.Error.None) {
		hop.controller_frame_complete(&h.ctl, a, true)
		return
	}
	sync(&h.ctl, p2)
	apply(&h.ctl, .Start, .Word, 0, p2)
	testing.expect_value(t, observe(&h.ctl).phase, hop.Phase.Choosing)
	testing.expect(t, retirement_blocked(&h.ctl, &h.view), "scale churn with a frame in flight must defer")
	testing.expect_value(t, len(h.ctl.retired), 0) // deferral kept the retirement list empty

	// Frame A drains: nothing blocks any more and the rebuild may proceed.
	hop.controller_frame_complete(&h.ctl, a, true)
	testing.expect_value(t, h.ctl.outstanding, 0)
	testing.expect(t, !retirement_blocked(&h.ctl, &h.view), "drained: the rebuild may proceed")
	b, bok := render_hold(t, h, p2)
	if !bok {
		return
	}
	testing.expect_value(t, h.ctl.cache_scale, h.view.scale) // rebuilt for the new raster key
	testing.expect_value(t, h.ctl.outstanding, 1)

	// A second churn while B is in flight is deferred as well, so the sprites B retired are
	// freed first: at most one generation is ever retired.
	p3 := params_for(360, 200, 3)
	if mv.prepare(&h.view, p3) == .None {
		sync(&h.ctl, p3)
		apply(&h.ctl, .Start, .Word, 0, p3)
		testing.expect(t, retirement_blocked(&h.ctl, &h.view), "second churn also blocks")
	}
	hop.controller_frame_complete(&h.ctl, b, true)
	testing.expect_value(t, h.ctl.outstanding, 0)
	testing.expect_value(t, len(h.ctl.retired), 0) // drained to zero frees every retired sprite
	testing.expect(t, !retirement_blocked(&h.ctl, &h.view), "drained again")
}

// More targets than label keys: two-digit labels, a narrowed suffix after the first digit and a
// reverse selection that must survive cancellation and collapse on the jump, at 1x and 2x.
MANY_ROWS :: 12
MANY_WORDS :: 8

many_fixture :: proc() -> string {
	b: [dynamic]byte
	defer delete(b)
	for _ in 0 ..< MANY_ROWS {
		for w in 0 ..< MANY_WORDS {
			append(&b, byte('a'), byte('a'))
			append(&b, byte(' ') if w + 1 < MANY_WORDS else byte('\n'))
		}
	}
	return string(clone_bytes(b[:]))
}

clone_bytes :: proc(b: []byte) -> []byte {
	out := make([]byte, len(b))
	copy(out, b)
	return out
}

// Brings the view up to date the way the host does before it encodes.
refresh :: proc(t: ^testing.T, h: ^Harness, p: mv.Prepare_Params) -> bool {
	if !h.view.committed || mv.needs_redraw(&h.view, p) {
		return testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None)
	}
	return true
}

@(test)
test_route_narrowed_suffix_and_reverse_selection_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		src := many_fixture()
		defer delete(src)
		h := new(Harness)
		defer free(h)
		if !harness_init(t, h, src) {
			return
		}
		defer harness_destroy(h)
		p := params_for(360, 240, scale)
		if !refresh(t, h, p) {
			return
		}
		fill := h.ctl.style.fill
		reverse := document.Selection{anchor = 40, head = 10}
		editor.engine_set_selection(&h.eng, reverse)
		if !refresh(t, h, p) {
			return
		}
		base, ok := render(t, h, p)
		if !ok {
			return
		}
		defer image_destroy(&base)

		// Start: two-digit labels (more targets than keys).
		st := apply(&h.ctl, .Start, .Word, 0, p)
		testing.expect_value(t, st.err, hop.Error.None)
		testing.expect_value(t, st.after.phase, hop.Phase.Choosing)
		testing.expectf(t, h.ctl.s.depth >= 2, "%dx: more targets than keys need two digits (depth %d)", scale, h.ctl.s.depth)
		total := st.after.live
		testing.expect(t, total > uint(len(hop.DEFAULT_KEYS)), "more than 26 live labels")
		full, fok := render(t, h, p)
		if !fok {
			return
		}
		defer image_destroy(&full)
		full_fill := count_fill(full, fill)
		testing.expectf(t, full_fill > 0, "%dx: depth-2 badges are drawn", scale)

		// The first digit narrows to the matching suffixes: fewer labels, one digit consumed,
		// remaining suffix badges still drawn, and the picture differs from the full set.
		st = apply(&h.ctl, .Feed, .None, rune(hop.DEFAULT_KEYS[0]), p)
		testing.expect_value(t, st.err, hop.Error.None)
		testing.expect_value(t, st.after.phase, hop.Phase.Choosing)
		testing.expect_value(t, st.after.used, uint(1))
		testing.expect(t, st.after.live > 0 && st.after.live < total, "narrowed to a strict subset")
		sel := editor.engine_selection(&h.eng)
		testing.expect_value(t, sel, reverse) // narrowing never moves the selection
		narrowed, nok := render(t, h, p)
		if !nok {
			return
		}
		defer image_destroy(&narrowed)
		nfill := count_fill(narrowed, fill)
		testing.expectf(t, nfill > 0 && nfill < full_fill, "%dx: suffix badges remain but fewer (%d < %d)", scale, nfill, full_fill)
		testing.expectf(t, !images_equal(narrowed, full), "%dx: narrowing changes pixels", scale)

		// Cancellation keeps both endpoints of the reverse selection and restores the pixels.
		cs := cancel(&h.ctl)
		testing.expect(t, cs.changed && cs.after.phase == .Idle, "cancel removes the suffixes")
		testing.expect_value(t, editor.engine_selection(&h.eng), reverse)
		restored, rok := render(t, h, p)
		if !rok {
			return
		}
		defer image_destroy(&restored)
		testing.expectf(t, images_equal(base, restored), "%dx: cancel restores the reverse-selection pixels", scale)

		// Complete a label: the selection collapses at the target, no badge survives, and the
		// frame equals a base frame of an editor whose selection was placed there directly.
		apply(&h.ctl, .Start, .Word, 0, p)
		testing.expect(t, len(h.ctl.s.targets) > 0, "targets ranked")
		want := h.ctl.s.targets[0].byte
		for _ in 0 ..< h.ctl.s.depth {
			st = apply(&h.ctl, .Feed, .None, h.ctl.s.keys[0], p)
		}
		testing.expect_value(t, st.after.phase, hop.Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = want, head = want})
		if !refresh(t, h, p) {
			return
		}
		jumped, jok := render(t, h, p)
		if !jok {
			return
		}
		defer image_destroy(&jumped)
		testing.expectf(t, count_fill(jumped, fill) == 0, "%dx: no badge survives the jump", scale)
		editor.engine_set_selection(&h.eng, document.selection_cursor(want))
		if !refresh(t, h, p) {
			return
		}
		reference, fok2 := render(t, h, p)
		if !fok2 {
			return
		}
		defer image_destroy(&reference)
		testing.expectf(t, images_equal(jumped, reference), "%dx: the jumped frame equals a directly placed caret", scale)
		testing.expect_value(t, h.ctl.outstanding, 0)
	}
}

@(test)
test_route_sync_drops_stale_session_and_feed_is_consumed :: proc(t: ^testing.T) {
	h := new(Harness)
	defer free(h)
	if !harness_init(t, h, FIXTURE) {
		return
	}
	defer harness_destroy(h)
	p := params_for(360, 200, 1)
	if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {
		return
	}
	apply(&h.ctl, .Start, .Word, 0, p)
	testing.expect_value(t, observe(&h.ctl).phase, hop.Phase.Choosing)

	// An external selection change makes the labels stale: sync removes them, a late feed is
	// consumed as a cancellation and never moves the selection.
	editor.engine_set_selection(&h.eng, document.selection_cursor(4))
	st := sync(&h.ctl, p)
	testing.expect(t, st.changed && st.after.phase == .Idle, "stale session dropped")
	sel := editor.engine_selection(&h.eng)
	fs := apply(&h.ctl, .Feed, .None, 'a', p)
	testing.expect(t, !fs.outcome.selection_changed, "no jump")
	testing.expect_value(t, editor.engine_selection(&h.eng), sel)

	// A resize (new logical size) makes the labels stale as well.
	apply(&h.ctl, .Start, .Line, 0, p)
	testing.expect_value(t, observe(&h.ctl).phase, hop.Phase.Choosing)
	p2 := params_for(300, 180, 1)
	st = sync(&h.ctl, p2)
	testing.expect(t, st.changed && st.after.phase == .Idle, "resize drops the session")
}
