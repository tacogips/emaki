#+build darwin
package main

// Independent real-implementation replay of odin/metalview/styles.qnt ITF traces.
//
// Each trace gets a fresh editor.Engine, a real Metal renderer, a scene window, a private
// BGRA target and a metalview.View built from the decoded `init` language and revision
// offset over a 12-row document. The only inputs are the decoded action fields; nothing
// from the expected state ever initializes or repairs the implementation. Before every
// step the actual pre-state is captured from the engine and the view, the action is
// dispatched through the production operations (syntax_bind, load_path, prepare, encode,
// frame_complete, syntax_hold_progress, engine edits, store setters and scrolling) and the
// post-state is derived from engine and view queries only: counters, the decoration copy
// key, the painted probe-row ink and the pending frame tokens all come from production
// fields. The runner keeps the tokens production returned (to hand them back), never a
// second state machine.
//
// A failing pass (`prepare_fail`, `hold_fail`) uses the production Test_Hooks: a non-empty
// selection on a visible row makes the first measure callback of the scene build fail,
// which happens after the syntax advance and row staging and before the commit.
//
// The model revision r maps to the real engine revision max(u64) - MAX + r, so the
// headroom branches run against the real overflow checks.
//
// Memory: values decoded for a step live in the driver's per-step arena. The engine,
// renderer, scene, texture and view live on context.allocator, which run_cli wraps in a
// tracking allocator; cleanup releases them in dependency order.

import "core:fmt"
import "core:mem"
import "core:os"
import editor "../../editor"
import decor "../../decor"
import document "../../document"
import hl "../../highlight"
import mv ".."
import metal "../../../vendor/gekko/metal"
import ui "../../../vendor/gekko/ui"
import q "../../../vendor/raven/quint-odin"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

MAX :: 5 // model maximum revision (stands for max(u64))
DOC :: "aaa\naaa\naaa\naaa\naaa\naaa\naaa\naaa\naaa\naaa\naaa\naaa\n" // 12 rows, 48 bytes
MARK_FROM :: 4 // both owners color rows 1..4
MARK_TO :: 20
PROBE_ROW :: 1
SCROLL_STEP :: 20 // one row

// The model state in the implementation's terms.
Snap :: struct {
	rev:       int,
	lang:      int,
	tl:        int,
	gen:       int,
	store:     int,
	oa:        int,
	ob:        int,
	win:       int,
	cwin:      int,
	phase:     int,
	refine:    bool,
	hold:      bool,
	committed: bool,
	susp:      bool,
	cvalid:    bool,
	crev:      int,
	clang:     int,
	cstore:    int,
	dw:        int,
	ds:        int,
	dr:        int,
	ink:       int,
	reqs:      int,
	cups:      int,
	reused:    int,
	dgen:      int,
	clean:     bool,
	fser:      int,
	pend:      int,
	tk0:       int,
	tk1:       int,
	tk2:       int,
	td0:       int,
	td1:       int,
	td2:       int,
}

Action :: struct {
	op: string,
	lg: int,
	r0: int,
	cl: int,
	sl: int,
	gd: bool,
}

Expected :: struct {
	action: Action,
	st:     Snap,
	pre:    Snap,
	ok:     bool,
}

VARS := []string{"op", "lg", "r0", "cl", "sl", "gd", "st", "pre", "ok"}
S_FIELDS := []string {
	"rev", "lang", "tl", "gen", "store", "oa", "ob", "win", "cwin", "phase", "refine", "hold", "committed", "susp",
	"cvalid", "crev", "clang", "cstore", "dw", "ds", "dr", "ink", "reqs", "cups", "reused", "dgen", "clean", "fser",
	"pend", "tk0", "tk1", "tk2", "td0", "td1", "td2",
}

decode_snap :: proc(v: q.Value, a: mem.Allocator) -> (s: Snap, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	s.lang = q.expect_int(q.field_value(rec, "lang"), int) or_return
	s.tl = q.expect_int(q.field_value(rec, "tl"), int) or_return
	s.gen = q.expect_int(q.field_value(rec, "gen"), int) or_return
	s.store = q.expect_int(q.field_value(rec, "store"), int) or_return
	s.oa = q.expect_int(q.field_value(rec, "oa"), int) or_return
	s.ob = q.expect_int(q.field_value(rec, "ob"), int) or_return
	s.win = q.expect_int(q.field_value(rec, "win"), int) or_return
	s.cwin = q.expect_int(q.field_value(rec, "cwin"), int) or_return
	s.phase = q.expect_int(q.field_value(rec, "phase"), int) or_return
	s.refine = q.expect_bool(q.field_value(rec, "refine")) or_return
	s.hold = q.expect_bool(q.field_value(rec, "hold")) or_return
	s.committed = q.expect_bool(q.field_value(rec, "committed")) or_return
	s.susp = q.expect_bool(q.field_value(rec, "susp")) or_return
	s.cvalid = q.expect_bool(q.field_value(rec, "cvalid")) or_return
	s.crev = q.expect_int(q.field_value(rec, "crev"), int) or_return
	s.clang = q.expect_int(q.field_value(rec, "clang"), int) or_return
	s.cstore = q.expect_int(q.field_value(rec, "cstore"), int) or_return
	s.dw = q.expect_int(q.field_value(rec, "dw"), int) or_return
	s.ds = q.expect_int(q.field_value(rec, "ds"), int) or_return
	s.dr = q.expect_int(q.field_value(rec, "dr"), int) or_return
	s.ink = q.expect_int(q.field_value(rec, "ink"), int) or_return
	s.reqs = q.expect_int(q.field_value(rec, "reqs"), int) or_return
	s.cups = q.expect_int(q.field_value(rec, "cups"), int) or_return
	s.reused = q.expect_int(q.field_value(rec, "reused"), int) or_return
	s.dgen = q.expect_int(q.field_value(rec, "dgen"), int) or_return
	s.clean = q.expect_bool(q.field_value(rec, "clean")) or_return
	s.fser = q.expect_int(q.field_value(rec, "fser"), int) or_return
	s.pend = q.expect_int(q.field_value(rec, "pend"), int) or_return
	s.tk0 = q.expect_int(q.field_value(rec, "tk0"), int) or_return
	s.tk1 = q.expect_int(q.field_value(rec, "tk1"), int) or_return
	s.tk2 = q.expect_int(q.field_value(rec, "tk2"), int) or_return
	s.td0 = q.expect_int(q.field_value(rec, "td0"), int) or_return
	s.td1 = q.expect_int(q.field_value(rec, "td1"), int) or_return
	s.td2 = q.expect_int(q.field_value(rec, "td2"), int) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.lg = q.expect_int(q.field_value(row, "lg"), int) or_return
	r.r0 = q.expect_int(q.field_value(row, "r0"), int) or_return
	r.cl = q.expect_int(q.field_value(row, "cl"), int) or_return
	r.sl = q.expect_int(q.field_value(row, "sl"), int) or_return
	r.gd = q.expect_bool(q.field_value(row, "gd")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st"), a) or_return
	r.pre = decode_snap(q.field_value(row, "pre"), a) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state: the production objects, nothing else.

State :: struct {
	eng:      editor.Engine,
	scene:    ui.Window,
	renderer: metal.Renderer,
	view:     mv.View, // keeps a stable address inside State
	tex:      ^MTL.Texture, // private BGRA target of the encoded frames
	slots:    [3]mv.Frame_Token, // tokens production returned and the model has not retired
	used:     [3]bool,
	base:     u64, // real revision of model revision 0
	up:       bool,
	op:       string, // literal from the dispatch table
	ok:       bool, // status derived from production return values
	pre:      Snap, // captured before dispatch
}

lang_code :: proc(l: hl.Language_Id) -> int {
	#partial switch l {
	case .PlainText:
		return 0
	case .Rust:
		return 1
	}
	return -1 // not representable in the bounded model
}

color_of :: proc(code: int) -> [4]f32 {
	if code == 2 {
		return {0, 1, 0, 1}
	}
	return {1, 0, 0, 1}
}

// 0 = none, 1 = red, 2 = green, -1 = anything else.
color_code :: proc(c: [4]f32) -> int {
	if c == color_of(1) {
		return 1
	}
	if c == color_of(2) {
		return 2
	}
	return -1
}

model_rev :: proc(s: ^State, real: u64) -> int {
	if real < s.base {
		return -1
	}
	return int(real - s.base)
}

// The color of owner `name` in the actual store (0 when the owner is absent or empty).
owner_code :: proc(store: ^decor.Decor_Store, name: string) -> int {
	for o in store.marks {
		if string(o.key) == name {
			if len(o.marks) == 0 {
				return 0
			}
			if c, has := o.marks[0].style.color.?; has {
				return color_code(c)
			}
			return -1
		}
	}
	return 0
}

snapshot :: proc(s: ^State) -> Snap {
	v := &s.view
	store := editor.engine_decor(&s.eng)
	out: Snap
	out.rev = model_rev(s, editor.engine_revision(&s.eng))
	out.lang = lang_code(editor.engine_language(&s.eng))
	out.tl = len(editor.engine_text(&s.eng))
	out.gen = int(v.syntax.binding_gen)
	out.store = int(decor.store_revision(store))
	out.oa = owner_code(store, "a")
	out.ob = owner_code(store, "b")
	out.win = 1 if editor.engine_scroll_top(&s.eng) >= f32(SCROLL_STEP) else 0
	out.phase = int(v.syntax.phase)
	out.refine = v.syntax.refine
	out.hold = v.syntax.hold
	out.committed = v.committed
	out.susp = v.suspended
	c := v.syntax.commit
	out.cvalid = c.valid
	if c.valid {
		out.crev = model_rev(s, c.revision)
		out.clang = lang_code(c.lang)
		out.cstore = int(c.store_rev)
		out.cwin = int(c.win.first)
	}
	d := v.syntax.dwin
	out.dw = 2
	if d.valid {
		out.dw = int(d.win.first)
		out.ds = int(d.store_rev)
		out.dr = model_rev(s, d.revision)
	}
	// the ink painted on the probe row by the committed frame
	runs := mv.row_runs(v, PROBE_ROW)
	if len(runs) == 1 && runs[0].from == 0 && runs[0].to == 3 {
		if code := color_code(runs[0].rgba); code > 0 {
			out.ink = code
		}
	}
	out.reqs = v.syntax.stats.requests
	out.cups = v.syntax.stats.catchups
	out.reused = v.syntax.stats.reused_frames
	out.dgen = int(v.damage_gen)
	out.clean = !v.present_dirty
	out.fser = int(v.frame_serial)
	out.pend = v.outstanding
	if s.used[0] {
		out.tk0, out.td0 = int(s.slots[0].serial), int(s.slots[0].damage)
	}
	if s.used[1] {
		out.tk1, out.td1 = int(s.slots[1].serial), int(s.slots[1].damage)
	}
	if s.used[2] {
		out.tk2, out.td2 = int(s.slots[2].serial), int(s.slots[2].damage)
	}
	return out
}

cleanup :: proc(s: ^State) {
	if s.up {
		mv.destroy(&s.view)
		if s.tex != nil {
			s.tex->release()
		}
		ui.window_close(&s.scene)
		editor.engine_destroy(&s.eng)
		metal.renderer_destroy(&s.renderer)
	}
	s^ = {}
}

window_params :: proc() -> mv.Prepare_Params {
	return mv.Prepare_Params {
		logical = {240, 100},
		pixels = {240, 100},
		viewport = ui.Rect{0, 0, 240, 100},
		bounds = ui.Rect{0, 0, 240, 100},
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.lg < 0 || a.lg > 1 || a.r0 < 0 || a.r0 > MAX || a.cl != 0 || a.sl != 0 || a.gd {
		return false
	}
	cfg := editor.config_default()
	cfg.language = .Rust if a.lg == 1 else .PlainText
	if editor.engine_init(&s.eng, DOC, cfg, context.allocator) != .None {
		return false
	}
	// A scroll must clamp against the real pane height even before the first prepare.
	editor.engine_set_viewport_height(&s.eng, 100)
	ui.window_init(&s.scene)
	if rerr := metal.renderer_init(&s.renderer); rerr != "" {
		delete(rerr)
		ui.window_close(&s.scene)
		editor.engine_destroy(&s.eng)
		s^ = {}
		return false
	}
	id, idok := ui.window_allocate_id(&s.scene)
	if !idok || mv.init(&s.view, &s.eng, &s.scene, id, &s.renderer, mv.style_default(), "", {}, context.allocator) != .None {
		metal.renderer_destroy(&s.renderer)
		ui.window_close(&s.scene)
		editor.engine_destroy(&s.eng)
		s^ = {}
		return false
	}
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, 240, 100, false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	s.tex = s.renderer.device->newTextureWithDescriptor(td)
	if s.tex == nil {
		mv.destroy(&s.view)
		metal.renderer_destroy(&s.renderer)
		ui.window_close(&s.scene)
		editor.engine_destroy(&s.eng)
		s^ = {}
		return false
	}
	s.up = true
	s.base = max(u64) - u64(MAX)
	s.eng.revision = s.base + u64(a.r0) // place the real engine at the model revision
	s.op = "init"
	s.ok = true
	s.pre = snapshot(s)
	return true
}

// The arguments of each operation: unused ones must be zero (the model resets them).
args_ok :: proc(a: Action) -> bool {
	if a.r0 != 0 || a.lg < 0 || a.lg > 1 {
		return false
	}
	switch a.op {
	case "bind", "load":
		return a.cl == 0 && a.sl == 0 && !a.gd
	case "set_a", "set_b":
		return a.lg == 0 && (a.cl == 1 || a.cl == 2) && a.sl == 0 && !a.gd
	case "scroll":
		return a.lg == 0 && a.cl == 0 && (a.sl == 0 || a.sl == 1) && !a.gd
	case "complete":
		return a.lg == 0 && a.cl == 0 && a.sl >= 0 && a.sl <= 2
	case "edit", "clear_a", "clear_b", "prepare", "hold_prepare", "prepare_fail", "hold_fail", "suspend", "encode":
		return a.lg == 0 && a.cl == 0 && a.sl == 0 && !a.gd
	}
	return false // unknown operation
}

set_owner :: proc(s: ^State, owner: string, code: int) -> bool {
	marks := []decor.Mark{{from = MARK_FROM, to = MARK_TO, style = decor.Mark_Style{color = color_of(code)}}}
	return editor.engine_set_marks(&s.eng, owner, marks) == .None
}

// A prepare whose scene build fails after the syntax advance and the row staging: a
// non-empty selection on a visible row makes the first measure callback fail. The
// selection is restored afterwards (it is not part of the model).
failing_prepare :: proc(s: ^State) -> bool {
	saved := editor.engine_selection(&s.eng)
	editor.engine_set_selection(&s.eng, document.Selection{anchor = MARK_FROM, head = MARK_FROM + 2})
	s.view.hooks.fail_measure_at = 1
	err := mv.prepare(&s.view, window_params())
	s.view.hooks.fail_measure_at = 0
	editor.engine_set_selection(&s.eng, saved)
	return err == .None
}

encode_frame :: proc(s: ^State) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(s.tex)
	cmd := s.renderer.queue->commandBuffer()
	if cmd == nil {
		return false
	}
	tok, err := mv.encode(&s.view, cmd, rpd, s.tex)
	if err != .None {
		return false // the command buffer is discarded, nothing was committed
	}
	cmd->commit()
	cmd->waitUntilCompleted()
	for i in 0 ..< 3 {
		if !s.used[i] {
			s.slots[i], s.used[i] = tok, true
			return true
		}
	}
	return false // unreachable: the pending limit equals the slot count
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.up || !args_ok(a) {
		return false
	}
	s.pre = snapshot(s)
	v := &s.view
	path := "x.rs" if a.lg == 1 else "x.txt"
	status := true
	switch a.op {
	case "bind":
		status = mv.syntax_bind(v, path) == .None
	case "load":
		_, err := mv.load_path(v, DOC, path)
		status = err == .None
	case "edit":
		// The modeled edit appends outside all marks and restores the viewport
		// after the engine reveals the caret. Scroll actions own window changes.
		top := editor.engine_scroll_top(&s.eng)
		editor.engine_set_selection(&s.eng, document.selection_cursor(uint(len(editor.engine_text(&s.eng)))))
		applied, err := editor.engine_insert_text(&s.eng, "a")
		editor.engine_scroll_to(&s.eng, top)
		status = applied && err == .None
	case "set_a":
		status = set_owner(s, "a", a.cl)
	case "set_b":
		status = set_owner(s, "b", a.cl)
	case "clear_a":
		status = editor.engine_clear_marks(&s.eng, "a") == .None
	case "clear_b":
		status = editor.engine_clear_marks(&s.eng, "b") == .None
	case "scroll":
		editor.engine_scroll_to(&s.eng, f32(SCROLL_STEP * a.sl))
	case "prepare":
		status = mv.prepare(v, window_params()) == .None
	case "hold_prepare":
		mv.syntax_hold_progress(v)
		status = mv.prepare(v, window_params()) == .None
	case "prepare_fail":
		status = failing_prepare(s)
	case "hold_fail":
		mv.syntax_hold_progress(v)
		status = failing_prepare(s)
	case "suspend":
		status = mv.prepare(v, mv.Prepare_Params{}) == .Suspended
	case "encode":
		status = encode_frame(s)
	case "complete":
		if !s.used[a.sl] {
			return false // the model only completes a pending token
		}
		mv.frame_complete(v, s.slots[a.sl], a.gd)
		s.slots[a.sl], s.used[a.sl] = {}, false
	case:
		return false // unknown operation
	}
	s.op = op_literal(a.op) // static literal: never aliases the step arena
	s.ok = status
	return true
}

op_literal :: proc(op: string) -> string {
	switch op {
	case "bind":
		return "bind"
	case "load":
		return "load"
	case "edit":
		return "edit"
	case "set_a":
		return "set_a"
	case "set_b":
		return "set_b"
	case "clear_a":
		return "clear_a"
	case "clear_b":
		return "clear_b"
	case "scroll":
		return "scroll"
	case "prepare":
		return "prepare"
	case "hold_prepare":
		return "hold_prepare"
	case "prepare_fail":
		return "prepare_fail"
	case "hold_fail":
		return "hold_fail"
	case "suspend":
		return "suspend"
	case "encode":
		return "encode"
	case "complete":
		return "complete"
	}
	return "" // unreachable: the dispatch switch rejected every other op
}

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, prefix: string, e: Snap, a: Snap) -> bool {
	ok := true
	name :: proc(prefix, field: string) -> string {
		return fmt.tprintf("%s.%s", prefix, field)
	}
	ok = q.check_field(diffs, name(prefix, "rev"), e.rev, a.rev) && ok
	ok = q.check_field(diffs, name(prefix, "lang"), e.lang, a.lang) && ok
	ok = q.check_field(diffs, name(prefix, "tl"), e.tl, a.tl) && ok
	ok = q.check_field(diffs, name(prefix, "gen"), e.gen, a.gen) && ok
	ok = q.check_field(diffs, name(prefix, "store"), e.store, a.store) && ok
	ok = q.check_field(diffs, name(prefix, "oa"), e.oa, a.oa) && ok
	ok = q.check_field(diffs, name(prefix, "ob"), e.ob, a.ob) && ok
	ok = q.check_field(diffs, name(prefix, "win"), e.win, a.win) && ok
	ok = q.check_field(diffs, name(prefix, "cwin"), e.cwin, a.cwin) && ok
	ok = q.check_field(diffs, name(prefix, "phase"), e.phase, a.phase) && ok
	ok = q.check_field(diffs, name(prefix, "refine"), e.refine, a.refine) && ok
	ok = q.check_field(diffs, name(prefix, "hold"), e.hold, a.hold) && ok
	ok = q.check_field(diffs, name(prefix, "committed"), e.committed, a.committed) && ok
	ok = q.check_field(diffs, name(prefix, "susp"), e.susp, a.susp) && ok
	ok = q.check_field(diffs, name(prefix, "cvalid"), e.cvalid, a.cvalid) && ok
	ok = q.check_field(diffs, name(prefix, "crev"), e.crev, a.crev) && ok
	ok = q.check_field(diffs, name(prefix, "clang"), e.clang, a.clang) && ok
	ok = q.check_field(diffs, name(prefix, "cstore"), e.cstore, a.cstore) && ok
	ok = q.check_field(diffs, name(prefix, "dw"), e.dw, a.dw) && ok
	ok = q.check_field(diffs, name(prefix, "ds"), e.ds, a.ds) && ok
	ok = q.check_field(diffs, name(prefix, "dr"), e.dr, a.dr) && ok
	ok = q.check_field(diffs, name(prefix, "ink"), e.ink, a.ink) && ok
	ok = q.check_field(diffs, name(prefix, "reqs"), e.reqs, a.reqs) && ok
	ok = q.check_field(diffs, name(prefix, "cups"), e.cups, a.cups) && ok
	ok = q.check_field(diffs, name(prefix, "reused"), e.reused, a.reused) && ok
	ok = q.check_field(diffs, name(prefix, "dgen"), e.dgen, a.dgen) && ok
	ok = q.check_field(diffs, name(prefix, "clean"), e.clean, a.clean) && ok
	ok = q.check_field(diffs, name(prefix, "fser"), e.fser, a.fser) && ok
	ok = q.check_field(diffs, name(prefix, "pend"), e.pend, a.pend) && ok
	ok = q.check_field(diffs, name(prefix, "tk0"), e.tk0, a.tk0) && ok
	ok = q.check_field(diffs, name(prefix, "tk1"), e.tk1, a.tk1) && ok
	ok = q.check_field(diffs, name(prefix, "tk2"), e.tk2, a.tk2) && ok
	ok = q.check_field(diffs, name(prefix, "td0"), e.td0, a.td0) && ok
	ok = q.check_field(diffs, name(prefix, "td1"), e.td1, a.td1) && ok
	ok = q.check_field(diffs, name(prefix, "td2"), e.td2, a.td2) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	ok = compare_snap(diffs, "st", e.st, snapshot(s)) && ok
	ok = compare_snap(diffs, "pre", e.pre, s.pre) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "metalview-styles",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
