#+build darwin
#+test
package emaki_diagram_presenter

import "base:runtime"
import "core:log"
import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import dg "../diagram"
import catalog "../diagram_catalog"
import edit "../diagram_edit"
import codec "../diagram_io"
import svg "../diagram_svg"
import view "../diagram_view"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

// ---------------------------------------------------------------------------------------
// Allocation harness: fault injection over a tracking allocator over the heap.
// ---------------------------------------------------------------------------------------

Fault :: struct {
	inner:   mem.Allocator,
	calls:   int, // acquiring calls seen since the last reset
	fail_at: int, // 1-based call that fails; 0 never
	failed:  int, // injected failures since the last reset
}

fault_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.fail_at != 0 && f.calls == f.fail_at {
			f.failed += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

Env :: struct {
	track: mem.Tracking_Allocator,
	fault: Fault,
	alloc: mem.Allocator,
}

// `e` must stay at one address.
env_init :: proc(e: ^Env) {
	mem.tracking_allocator_init(&e.track, runtime.heap_allocator())
	e.fault = Fault {
		inner = mem.tracking_allocator(&e.track),
	}
	e.alloc = mem.Allocator {
		procedure = fault_proc,
		data      = &e.fault,
	}
}

// Expects no live allocation and no invalid free, then releases the tracker.
env_check :: proc(t: ^testing.T, e: ^Env) {
	testing.expect_value(t, len(e.track.allocation_map), 0)
	testing.expect_value(t, len(e.track.bad_free_array), 0)
	mem.tracking_allocator_destroy(&e.track)
}

fail_next :: proc(e: ^Env, n: int) {
	e.fault.calls = 0
	e.fault.failed = 0
	e.fault.fail_at = n
}

fail_off :: proc(e: ^Env) {
	e.fault.fail_at = 0
}

// ---------------------------------------------------------------------------------------
// Sources.
// ---------------------------------------------------------------------------------------

Src :: struct {
	lib:  catalog.Load_Result,
	sess: edit.Session,
	open: bool,
}

DEFAULT_RECT_FILL :: "#ffffff"

// Builtin library, optionally overridden by a minimal `flowchart/rect` with the given
// `styleDefaults` JSON object (same ID, width 1.5 unless the text says otherwise).
load_catalog :: proc(t: ^testing.T, out: ^catalog.Load_Result, defaults: string) -> bool {
	if defaults == "" {
		return testing.expect(t, catalog.load_builtin(out, context.allocator), "builtin")
	}
	base: catalog.Load_Result
	if !testing.expect(t, catalog.load_builtin(&base, context.allocator), "builtin") {return false}
	defer catalog.load_result_destroy(&base)
	over := strings.concatenate(
		{
			`{"k":"lib","v":1,"namespace":"flowchart","name":"Override"}` + "\n",
			`{"k":"shape","v":1,"id":"flowchart/rect","name":"Rect","defaultSize":[160,100],"ports":[{"id":"only","x":1,"y":2}],"styleDefaults":`,
			defaults,
			`,"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":"w","y":"h"}],"fill":"norm","stroke":false}]}` + "\n",
		},
		context.allocator,
	)
	defer delete(over)
	return testing.expect(t, catalog.load_jsonl(&base.catalog, over, out, context.allocator), "override")
}

src_open_doc :: proc(t: ^testing.T, s: ^Src, doc: ^edit.Doc, defaults := "", alloc := context.allocator) -> bool {
	if !load_catalog(t, &s.lib, defaults) {return false}
	if !testing.expect_value(t, edit.session_init(&s.sess, doc, catalog.view(&s.lib.catalog), alloc), edit.Status.Ok) {
		catalog.load_result_destroy(&s.lib)
		return false
	}
	s.open = true
	return true
}

src_open_jsonl :: proc(t: ^testing.T, s: ^Src, jsonl: string, defaults := "", alloc := context.allocator) -> bool {
	p: codec.Parse_Result
	codec.parse_doc_jsonl(jsonl, &p, context.allocator)
	defer codec.parse_result_destroy(&p)
	if !testing.expect(t, p.ok, "parse") {return false}
	return src_open_doc(t, s, &p.doc.doc, defaults, alloc)
}

src_close :: proc(s: ^Src) {
	if !s.open {return}
	edit.session_destroy(&s.sess)
	catalog.load_result_destroy(&s.lib)
	s.open = false
}

source :: proc(s: ^Src, session_epoch, catalog_epoch: u64) -> Source {
	return Source{session = &s.sess, catalog = &s.lib.catalog, session_epoch = session_epoch, catalog_epoch = catalog_epoch}
}

params :: proc(scene := "", family := "") -> Frame_Params {
	return Frame_Params {
		scene = scene,
		font_family = family,
		camera = dg.camera_make(0, 0, 10000),
		origin = {3.25, 2.5},
		size = {96, 64},
		clip = metal.Rect{0, 0, 100, 70},
		target = paths.Target{logical = {100, 70}, pixels = {200, 140}},
	}
}

GRAPH_TEXT :: `{"k":"doc","v":1,"id":"d","title":"T","libraries":["flowchart"]}` + "\n" +
	`{"k":"el","id":"a","shape":"flowchart/rect","x":0,"y":0,"w":40,"h":20,"z":"a","style":{"fill":"#ff0000"},"labels":{"main":"Hello <A>"}}` + "\n" +
	`{"k":"el","id":"b","shape":"flowchart/rect","x":80,"y":0,"w":40,"h":20,"z":"b"}` + "\n" +
	`{"k":"conn","id":"c","from":{"el":"a","port":"e"},"to":{"el":"b","port":"w"},"label":"x & y","z":"c"}` + "\n"

BOXES_ONE :: `{"k":"doc","v":1,"id":"d","title":"T","libraries":["flowchart"]}` + "\n" +
	`{"k":"el","id":"a","shape":"flowchart/rect","x":0,"y":0,"w":40,"h":20,"z":"a","labels":{"main":"one"}}` + "\n"

BOXES_TWO :: `{"k":"doc","v":1,"id":"d","title":"T","libraries":["flowchart"]}` + "\n" +
	`{"k":"el","id":"a","shape":"flowchart/rect","x":0,"y":0,"w":40,"h":20,"z":"a","labels":{"main":"two"}}` + "\n"

// ---------------------------------------------------------------------------------------
// Row lookups on the assembled sidecar descriptor.
// ---------------------------------------------------------------------------------------

row_fields :: proc(rows: []view.Style_Entry, id: string) -> (view.Style_Fields, bool) {
	for r in rows {
		if r.id == id {return r.fields, true}
	}
	return {}, false
}

fill_of_row :: proc(rows: []view.Style_Entry, id: string) -> (string, bool) {
	f, found := row_fields(rows, id)
	if !found {return "", false}
	s, has := f.fill.?
	return s, has
}

el_label :: proc(b: ^Bundle, id, slot: string) -> (string, bool) {
	for l in b.prepare.sidecar.element_labels {
		if l.id == id && l.slot == slot {return l.text, true}
	}
	return "", false
}

// Present and equal.
is_val :: proc(m: Maybe($T), want: T) -> bool {
	x, has := m.?
	return has && x == want
}

fields_empty :: proc(f: view.Style_Fields) -> bool {
	return(
		f.fill == nil &&
		f.stroke == nil &&
		f.opacity == nil &&
		f.cap == nil &&
		f.join == nil &&
		f.miter_limit == nil &&
		f.dash_preset == nil &&
		f.dash_array == nil &&
		f.dash_phase == nil &&
		f.font_size == nil \
	)
}

assemble_ok :: proc(t: ^testing.T, p: ^Presenter, s: ^Src, se, ce: u64, pm: Frame_Params, b: ^Bundle) -> bool {
	return testing.expect_value(t, presenter_assemble(p, source(s, se, ce), pm, b), Status.Ok)
}

// ---------------------------------------------------------------------------------------
// Pure helpers.
// ---------------------------------------------------------------------------------------

@(test)
dash_preset_decoding :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, json: string, want: view.Dash_Preset) {
		got := dash_preset_of(edit.Opaque{bytes = transmute([]byte)json})
		testing.expectf(t, got == want, "%q: got %v want %v", json, got, want)
	}
	check(t, `"dashed"`, .Dashed)
	check(t, `"dotted"`, .Dotted)
	check(t, `"dashed"`, .Dashed)
	check(t, `"dashed"`, .Dashed)
	check(t, `"dotted"`, .Dotted)
	check(t, " \t\"dotted\"\n", .Dotted)
	check(t, `"Dashed"`, .Solid)
	check(t, `"solid"`, .Solid)
	check(t, `""`, .Solid)
	check(t, `"dashed "`, .Solid)
	check(t, `"dashed"x`, .Solid)
	check(t, `"dashed`, .Solid)
	check(t, `"da\"shed"`, .Solid)
	check(t, `"dashed\u0000"`, .Solid)
	check(t, `"😀"`, .Solid)
	check(t, `{"a":"dashed"}`, .Solid)
	check(t, `["dashed"]`, .Solid)
	check(t, `123`, .Solid)
	check(t, `null`, .Solid)
	check(t, `true`, .Solid)
	check(t, ``, .Solid)
	check(t, `"dashed" "dotted"`, .Solid)
	check(t, `"\x"`, .Solid)
	check(t, `"\u00zz"`, .Solid)
}

@(test)
cap_and_join_names :: proc(t: ^testing.T) {
	testing.expect_value(t, cap_of("round"), view.Cap.Round)
	testing.expect_value(t, cap_of("square"), view.Cap.Square)
	testing.expect_value(t, cap_of("butt"), view.Cap.Butt)
	testing.expect_value(t, cap_of("Round"), view.Cap.Butt)
	testing.expect_value(t, cap_of(""), view.Cap.Butt)
	testing.expect_value(t, join_of("round"), view.Join.Round)
	testing.expect_value(t, join_of("bevel"), view.Join.Bevel)
	testing.expect_value(t, join_of("miter"), view.Join.Miter)
	testing.expect_value(t, join_of("other"), view.Join.Miter)
}

@(test)
checked_counts_and_revisions :: proc(t: ^testing.T) {
	testing.expect(t, !count_fits(-1, 8))
	testing.expect(t, !count_fits(1, 0))
	testing.expect(t, !count_fits(max(int) / 2, 8))
	testing.expect(t, !count_fits(max(int) / 8, 8))
	testing.expect(t, count_fits(0, 8))
	testing.expect(t, count_fits(1024, 64))
	_, ok := add_count(max(int), 1)
	testing.expect(t, !ok)
	_, ok = add_count(-1, 1)
	testing.expect(t, !ok)
	sum, ok2 := add_count(max(int) - 1, 1)
	testing.expect(t, ok2 && sum == max(int))
	rows, st := alloc_rows(view.Style_Entry, max(int) / 8, runtime.nil_allocator())
	testing.expect_value(t, st, Status.Capacity)
	testing.expect(t, rows == nil)
	none, st0 := alloc_rows(view.Style_Entry, 0, runtime.nil_allocator())
	testing.expect_value(t, st0, Status.Ok)
	testing.expect(t, none == nil)
	n, sok := succ_u64(max(u64) - 1)
	testing.expect(t, sok && n == max(u64))
	_, sok = succ_u64(max(u64))
	testing.expect(t, !sok)
}

// ---------------------------------------------------------------------------------------
// Offscreen Metal rig (no window, no encoder).
// ---------------------------------------------------------------------------------------

Mrig :: struct {
	renderer: metal.Renderer,
	pp:       paths.Painter,
	tp:       text.Painter,
	v:        view.View,
}

mrig_init :: proc(r: ^Mrig) -> bool {
	if err := metal.renderer_init(&r.renderer); err != "" {
		if len(err) > 0 {delete(err)}
		return false
	}
	if e := paths.painter_init(&r.pp, &r.renderer); e != .None {
		metal.renderer_destroy(&r.renderer)
		return false
	}
	if e := text.painter_init(&r.tp, &r.renderer); e != .None {
		paths.painter_destroy(&r.pp)
		metal.renderer_destroy(&r.renderer)
		return false
	}
	if e := view.view_init(&r.v, &r.renderer, &r.pp, &r.tp); e != .None {
		text.painter_destroy(&r.tp)
		paths.painter_destroy(&r.pp)
		metal.renderer_destroy(&r.renderer)
		return false
	}
	return true
}

mrig_destroy :: proc(r: ^Mrig) {
	view.view_destroy(&r.v)
	text.painter_destroy(&r.tp)
	paths.painter_destroy(&r.pp)
	metal.renderer_destroy(&r.renderer)
}

// ---------------------------------------------------------------------------------------
// Native end to end.
// ---------------------------------------------------------------------------------------

@(test)
native_end_to_end :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)

	s: Src
	if !src_open_jsonl(t, &s, GRAPH_TEXT) {return}
	defer src_close(&s)

	pr: Presenter
	testing.expect_value(t, presenter_init(&pr, env.alloc), Status.Ok)
	defer presenter_destroy(&pr)

	b: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect_value(t, b.revision, u64(1))
	testing.expect(t, !b.reused)
	testing.expect(t, b.prepare.sidecar != nil && b.prepare.doc == b.snapshot.geo && b.prepare.catalog == b.snapshot.catalog)
	testing.expect_value(t, b.prepare.scene_id, "")
	_, has_scene := b.options.scene.?
	testing.expect(t, !has_scene)

	sc := b.prepare.sidecar
	fill, hs := fill_of_row(sc.shapes, "flowchart/rect")
	testing.expect(t, hs && fill == DEFAULT_RECT_FILL)
	af, ha := fill_of_row(sc.elements, "a")
	testing.expect(t, ha && af == "#ff0000")
	_, hb := row_fields(sc.elements, "b")
	testing.expect(t, !hb)
	lbl, hl := el_label(&b, "a", "main")
	testing.expect(t, hl && lbl == "Hello <A>")
	testing.expect_value(t, len(sc.connector_labels), 1)
	testing.expect_value(t, sc.connector_labels[0].text, "x & y")
	testing.expect_value(t, sc.connector_labels[0].slot, "")

	// SVG with complete default styles; deterministic bytes; escaped text.
	first, st1 := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&first)
	if !testing.expect_value(t, st1, svg.Status.Ok) {return}
	second, st2 := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&second)
	testing.expect_value(t, st2, svg.Status.Ok)
	testing.expect_value(t, string(first.bytes), string(second.bytes))
	out := string(first.bytes)
	testing.expect(t, strings.contains(out, "#ff0000"))
	testing.expect(t, strings.contains(out, "Hello &lt;A&gt;"))
	testing.expect(t, strings.contains(out, "x &amp; y"))

	// Pure sidecar build and lookup through the view's own builder (no device needed).
	built: view.Sidecar
	defer view.sidecar_destroy(&built)
	testing.expect_value(t, view.sidecar_build(&built, sc, view.DEFAULT_LIMITS, context.allocator), view.Error.None)
	got, gok := view.sidecar_element_label(&built, "a", "main")
	testing.expect(t, gok && got == "Hello <A>")
	got, gok = view.sidecar_connector_label(&built, "c")
	testing.expect(t, gok && got == "x & y")

	// Real Metal preparation. A missing device leaves this part unverified, not failed.
	rig: Mrig
	have := mrig_init(&rig)
	if !have {
		log.warn("Metal unavailable: native view_prepare is unverified")
		return
	}
	defer mrig_destroy(&rig)
	if !testing.expect_value(t, view.view_prepare(&rig.v, &b.prepare), view.Error.None) {return}
	testing.expect(t, view.view_item_count(&rig.v) > 0)
	scene_builds := rig.v.stats.scene_builds

	// A rejected candidate keeps the old frame; the same assembled revision retries.
	bad := params()
	bad.size = {math.nan_f64(), 64}
	var_b: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, bad, &var_b) {return}
	testing.expect_value(t, var_b.revision, u64(1))
	testing.expect(t, var_b.reused)
	testing.expect(t, view.view_prepare(&rig.v, &var_b.prepare) != view.Error.None)
	testing.expect_value(t, rig.v.stats.scene_builds, scene_builds)
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect_value(t, b.revision, u64(1))
	testing.expect_value(t, view.view_prepare(&rig.v, &b.prepare), view.Error.None)
	testing.expect_value(t, rig.v.stats.reuses, u64(1))
	testing.expect_value(t, rig.v.stats.scene_builds, scene_builds)

	// An edit advances the revision; the view rebuilds the scene.
	res: edit.Batch_Result
	edit.apply_batch(&s.sess, []edit.Reducer_Op{edit.Update_Element{id = "a", labels = []edit.Label_Entry{{"main", "Edited"}}}}, &res, context.allocator)
	defer edit.batch_result_destroy(&res)
	if !testing.expect(t, res.ok) {return}
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect_value(t, b.revision, u64(2))
	testing.expect_value(t, view.view_prepare(&rig.v, &b.prepare), view.Error.None)
	testing.expect_value(t, rig.v.stats.scene_builds, scene_builds + 1)
}

// ---------------------------------------------------------------------------------------
// Fidelity: a hand built document with every optional shape.
// ---------------------------------------------------------------------------------------

op_of :: proc(s: string) -> edit.Opaque {
	return edit.Opaque{bytes = transmute([]byte)s}
}

Rich :: struct {
	dash: [2]f64,
	styles: [3]edit.Style_Class,
	els:    [3]edit.Element,
	cns:    [2]edit.Connector,
	labels: [2]edit.Label_Entry,
	doc:    edit.Doc,
}

rich_init :: proc(r: ^Rich) {
	r.dash = {2, 3}
	r.styles[0] = edit.Style_Class {
		id = "k",
		style = edit.Visual_Style{fill = "#aa0000", dash = op_of(`"dashed"`), stroke_dash_array = r.dash[:]},
	}
	r.styles[1] = edit.Style_Class {
		id = "k",
		style = edit.Visual_Style{fill = "#bb0000"},
	}
	r.styles[2] = edit.Style_Class {
		id = "plain",
	}
	r.labels[0] = edit.Label_Entry{"main", "Hi"}
	r.labels[1] = edit.Label_Entry{"z", ""}
	r.els[0] = edit.Element {
		id = "a",
		shape = "flowchart/rect",
		w = 40,
		h = 20,
		z = "a",
		labels = r.labels[:],
		style = edit.Visual_Style {
			fill = "",
			opacity = 0.0,
			stroke_dash_offset = -2.5,
			stroke_dash_array = []f64{},
			stroke_cap = "round",
			stroke_join = "bevel",
			stroke_miter_limit = 3.0,
			dash = op_of(`"dotted"`),
			font_size = 0.0,
			font_family = "Mono",
			color = "#123",
		},
	}
	r.els[1] = edit.Element {
		id = "b",
		shape = "nope/shape",
		w = 10,
		h = 10,
		z = "b",
		hidden = true,
		scene = "off",
		style = edit.Visual_Style{},
	}
	r.els[2] = edit.Element {
		id = "c",
		shape = "flowchart/rect",
		w = 10,
		h = 10,
		z = "c",
	}
	r.cns[0] = edit.Connector {
		id = "k1",
		from = edit.Free_Ep{pt = {0, 0}},
		to = edit.Free_Ep{pt = {5, 5}},
		z = "a",
		label = "",
		style = edit.Visual_Style{dash = op_of(`{"x":"dashed"}`), stroke_cap = "square", stroke_join = "weird"},
	}
	r.cns[1] = edit.Connector {
		id = "k2",
		from = edit.Free_Ep{pt = {0, 0}},
		to = edit.Free_Ep{pt = {5, 5}},
		z = "b",
	}
	r.doc = edit.Doc {
		v          = 1,
		id         = "rich",
		title      = "Rich",
		styles     = r.styles[:],
		elements   = r.els[:],
		connectors = r.cns[:],
	}
}

@(test)
fidelity_every_field :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	r: Rich
	rich_init(&r)
	s: Src
	// Width, font, color and an opaque extra on the shape default.
	defaults := `{"fill":"#abcdef","stroke":"#012345","strokeWidth":2,"strokeCap":"round","strokeDashArray":[],"dash":"dotted","opacity":0,"fontFamily":"Serif","fontSize":11,"weird":{"z":[1]}}`
	if !src_open_doc(t, &s, &r.doc, defaults) {return}
	defer src_close(&s)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)
	b: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	sc := b.prepare.sidecar

	// Shapes: one row per default in catalog order; the overridden rect carries it all.
	n_defaults := 0
	for m in s.lib.catalog.meta {
		if _, has := m.style_defaults.?; has {n_defaults += 1}
	}
	testing.expect_value(t, len(sc.shapes), n_defaults)
	testing.expect_value(t, len(b.options.shape_styles), n_defaults)
	sf, found := row_fields(sc.shapes, "flowchart/rect")
	if !testing.expect(t, found) {return}
	fill, _ := sf.fill.?
	testing.expect_value(t, fill, "#abcdef")
	stroke, _ := sf.stroke.?
	testing.expect_value(t, stroke, "#012345")
	testing.expect(t, is_val(sf.cap, view.Cap.Round))
	testing.expect(t, is_val(sf.opacity, 0.0))
	testing.expect(t, is_val(sf.font_size, 11.0))
	testing.expect(t, is_val(sf.dash_preset, view.Dash_Preset.Dotted))
	arr, has_arr := sf.dash_array.?
	testing.expect(t, has_arr && len(arr) == 0)
	full: svg.Shape_Style
	for ss in b.options.shape_styles {
		if ss.shape == "flowchart/rect" {full = ss}
	}
	testing.expect(t, is_val(full.style.stroke_width, 2.0))
	family, _ := full.style.font_family.?
	testing.expect_value(t, family, "Serif")
	if testing.expect_value(t, len(full.style.extra), 1) {
		testing.expect_value(t, full.style.extra[0].key, "weird")
		testing.expect_value(t, string(full.style.extra[0].value.bytes), `{"z":[1]}`)
	}
	// Deep copy: nothing aliases the catalog.
	meta := catalog.get_meta(&s.lib.catalog, "flowchart/rect")
	src_fill, _ := meta.style_defaults.?.fill.?
	copy_fill, _ := full.style.fill.?
	testing.expect(t, raw_data(src_fill) != raw_data(copy_fill))
	testing.expect_value(t, copy_fill, src_fill)

	// Classes: duplicates collapse to the first occurrence.
	testing.expect_value(t, len(sc.classes), 2)
	kf, kok := row_fields(sc.classes, "k")
	testing.expect(t, kok)
	kfill, _ := kf.fill.?
	testing.expect_value(t, kfill, "#aa0000")
	testing.expect(t, is_val(kf.dash_preset, view.Dash_Preset.Dashed))
	ka, _ := kf.dash_array.?
	testing.expect(t, len(ka) == 2 && ka[0] == 2 && ka[1] == 3)
	pf, pok := row_fields(sc.classes, "plain")
	testing.expect(t, pok && fields_empty(pf))

	// Elements: presence, empty values and every enum, hidden and off-scene rows included.
	testing.expect_value(t, len(sc.elements), 2)
	ea, _ := row_fields(sc.elements, "a")
	efill, efhas := ea.fill.?
	testing.expect(t, efhas && efill == "")
	_, strokes := ea.stroke.?
	testing.expect(t, !strokes)
	testing.expect(t, is_val(ea.opacity, 0.0))
	testing.expect(t, is_val(ea.cap, view.Cap.Round))
	testing.expect(t, is_val(ea.join, view.Join.Bevel))
	testing.expect(t, is_val(ea.miter_limit, 3.0))
	testing.expect(t, is_val(ea.dash_preset, view.Dash_Preset.Dotted))
	ear, earp := ea.dash_array.?
	testing.expect(t, earp && len(ear) == 0)
	testing.expect(t, is_val(ea.dash_phase, -2.5))
	testing.expect(t, is_val(ea.font_size, 0.0))
	eb, ebok := row_fields(sc.elements, "b")
	testing.expect(t, ebok && fields_empty(eb))
	_, ecok := row_fields(sc.elements, "c")
	testing.expect(t, !ecok)

	// Connectors: opaque non-string dash is Solid; unknown join is Miter.
	testing.expect_value(t, len(sc.connectors), 1)
	ck := sc.connectors[0]
	testing.expect_value(t, ck.id, "k1")
	testing.expect(t, is_val(ck.fields.dash_preset, view.Dash_Preset.Solid))
	testing.expect(t, is_val(ck.fields.cap, view.Cap.Square))
	testing.expect(t, is_val(ck.fields.join, view.Join.Miter))

	// Labels: separate item ID, slot and value; present empty connector text is kept.
	testing.expect_value(t, len(sc.element_labels), 2)
	l0, ok0 := el_label(&b, "a", "main")
	testing.expect(t, ok0 && l0 == "Hi")
	l1, ok1 := el_label(&b, "a", "z")
	testing.expect(t, ok1 && l1 == "")
	testing.expect_value(t, len(sc.connector_labels), 1)
	testing.expect_value(t, sc.connector_labels[0].id, "k1")
	testing.expect_value(t, sc.connector_labels[0].text, "")

	// The real view builder accepts the complete input.
	built: view.Sidecar
	defer view.sidecar_destroy(&built)
	testing.expect_value(t, view.sidecar_build(&built, sc, view.DEFAULT_LIMITS, context.allocator), view.Error.None)

	// The retained metadata outlives the catalog's own storage.
	catalog.load_result_destroy(&s.lib)
	s.lib = {}
	s.open = false
	edit.session_destroy(&s.sess)
	copy2, _ := b.options.shape_styles[0].style.fill.?
	testing.expect(t, len(copy2) > 0)
}

// ---------------------------------------------------------------------------------------
// Arbitrary keys.
// ---------------------------------------------------------------------------------------

@(test)
arbitrary_ids_and_nul_pairs :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)

	l_a := [1]edit.Label_Entry{{"b\x00c", "v1"}}
	l_b := [1]edit.Label_Entry{{"c", "v2"}}
	l_e := [1]edit.Label_Entry{{"", ""}}
	l_u := [1]edit.Label_Entry{{"スロット", "検索"}}
	els := [5]edit.Element {
		{id = "a", shape = "flowchart/rect", w = 1, h = 1, z = "a", labels = l_a[:]},
		{id = "a\x00b", shape = "flowchart/rect", w = 1, h = 1, z = "b", labels = l_b[:]},
		{id = "e", shape = "flowchart/rect", w = 1, h = 1, z = "c", labels = l_e[:]},
		{id = "図", shape = "flowchart/rect", w = 1, h = 1, z = "d", labels = l_u[:]},
		{id = "flowchart/rect", shape = "flowchart/rect", w = 1, h = 1, z = "e", style = edit.Visual_Style{fill = "#010101"}},
	}
	cns := [1]edit.Connector {
		{id = "図c", from = edit.Free_Ep{}, to = edit.Free_Ep{pt = {1, 1}}, z = "a", label = "検索 \x01 ctl"},
	}
	styles := [1]edit.Style_Class{{id = "flowchart/rect", style = edit.Visual_Style{fill = "#020202"}}}
	doc := edit.Doc {
		v          = 1,
		id         = "keys",
		title      = "",
		styles     = styles[:],
		elements   = els[:],
		connectors = cns[:],
	}
	s: Src
	if !src_open_doc(t, &s, &doc) {return}
	defer src_close(&s)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)
	b: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}

	built: view.Sidecar
	defer view.sidecar_destroy(&built)
	if !testing.expect_value(t, view.sidecar_build(&built, b.prepare.sidecar, view.DEFAULT_LIMITS, context.allocator), view.Error.None) {return}
	v1, ok1 := view.sidecar_element_label(&built, "a", "b\x00c")
	testing.expect(t, ok1 && v1 == "v1")
	v2, ok2 := view.sidecar_element_label(&built, "a\x00b", "c")
	testing.expect(t, ok2 && v2 == "v2")
	_, no1 := view.sidecar_element_label(&built, "a", "c")
	_, no2 := view.sidecar_element_label(&built, "a\x00b", "b\x00c")
	_, no3 := view.sidecar_element_label(&built, "a\x00b\x00c", "")
	testing.expect(t, !no1 && !no2 && !no3)
	ve, oke := view.sidecar_element_label(&built, "e", "")
	testing.expect(t, oke && ve == "")
	vu, oku := view.sidecar_element_label(&built, "図", "スロット")
	testing.expect(t, oku && vu == "検索")
	vc, okc := view.sidecar_connector_label(&built, "図c")
	testing.expect(t, okc && vc == "検索 \x01 ctl")

	// The same ID may appear in the class, element and shape namespaces.
	cf, cok := fill_of_row(b.prepare.sidecar.classes, "flowchart/rect")
	testing.expect(t, cok && cf == "#020202")
	ef, eok := fill_of_row(b.prepare.sidecar.elements, "flowchart/rect")
	testing.expect(t, eok && ef == "#010101")
	sf, sok := fill_of_row(b.prepare.sidecar.shapes, "flowchart/rect")
	testing.expect(t, sok && sf == DEFAULT_RECT_FILL)

	// An XML-invalid emitted character fails the export only, never the cache.
	bytes_before, _ := presenter_retained(&pr)
	out, st := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&out)
	testing.expect_value(t, st, svg.Status.Invalid_XML)
	testing.expect(t, out.bytes == nil)
	again: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &again) {return}
	testing.expect(t, again.reused)
	testing.expect_value(t, again.revision, b.revision)
	bytes_after, _ := presenter_retained(&pr)
	testing.expect_value(t, bytes_after, bytes_before)
}

// ---------------------------------------------------------------------------------------
// Reuse and independent invalidation.
// ---------------------------------------------------------------------------------------

@(test)
reuse_without_work :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	s: Src
	if !src_open_jsonl(t, &s, GRAPH_TEXT) {return}
	defer src_close(&s)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)

	b1, b2: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b1) {return}
	// Exact hit: no presenter allocation even if the next one would fail.
	fail_next(&env, 1)
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b2) {return}
	fail_off(&env)
	testing.expect_value(t, env.fault.calls, 0)
	testing.expect_value(t, env.fault.failed, 0)
	testing.expect(t, b2.reused)
	testing.expect_value(t, b2.revision, b1.revision)
	testing.expect(t, raw_data(b2.prepare.sidecar.elements) == raw_data(b1.prepare.sidecar.elements))
	testing.expect(t, raw_data(b2.prepare.sidecar.element_labels) == raw_data(b1.prepare.sidecar.element_labels))
	testing.expect(t, b2.prepare.sidecar == b1.prepare.sidecar)
	testing.expect_value(t, pr.stats.hits, u64(1))
	testing.expect_value(t, pr.stats.builds, u64(1))

	// Frame inputs refresh freely and never move the revision.
	pm := params()
	pm.camera = dg.camera_make(500, -300, 20000)
	pm.origin = {9, 9}
	pm.overlay_revision = 77
	ov: view.Overlay
	pm.overlay = &ov
	pm.svg_padding = 4.0
	pm.svg_background = "#fafafa"
	fail_next(&env, 1)
	if !assemble_ok(t, &pr, &s, 1, 1, pm, &b2) {return}
	fail_off(&env)
	testing.expect_value(t, env.fault.calls, 0)
	testing.expect_value(t, b2.revision, b1.revision)
	testing.expect_value(t, b2.prepare.camera, pm.camera)
	testing.expect_value(t, b2.prepare.origin, [2]f64{9, 9})
	testing.expect_value(t, b2.prepare.overlay_revision, u64(77))
	testing.expect(t, b2.prepare.overlay == &ov)
	pad, _ := b2.options.padding.?
	testing.expect_value(t, pad, 4.0)
	bg, _ := b2.options.background.?
	testing.expect_value(t, bg, "#fafafa")

	// Scene change: one advance, rows reused, descriptor replaced.
	rows := raw_data(b1.prepare.sidecar.elements)
	if !assemble_ok(t, &pr, &s, 1, 1, params("main"), &b2) {return}
	testing.expect_value(t, b2.revision, u64(2))
	testing.expect(t, b2.reused)
	testing.expect_value(t, b2.prepare.scene_id, "main")
	sc, has_sc := b2.options.scene.?
	testing.expect(t, has_sc && sc == "main")
	testing.expect(t, raw_data(b2.prepare.sidecar.elements) == rows)
	testing.expect_value(t, pr.stats.descriptors, u64(1))
	testing.expect_value(t, pr.stats.builds, u64(1))

	// Family change: one advance, rows reused.
	if !assemble_ok(t, &pr, &s, 1, 1, params("main", "Menlo"), &b2) {return}
	testing.expect_value(t, b2.revision, u64(3))
	testing.expect_value(t, b2.prepare.sidecar.font_family, "Menlo")
	testing.expect(t, raw_data(b2.prepare.sidecar.elements) == rows)
	// Going back to the empty scene is a change too and keeps the revision monotone.
	if !assemble_ok(t, &pr, &s, 1, 1, params("", "Menlo"), &b2) {return}
	testing.expect_value(t, b2.revision, u64(4))
	_, has_sc = b2.options.scene.?
	testing.expect(t, !has_sc)
	// Repeating it is a hit.
	if !assemble_ok(t, &pr, &s, 1, 1, params("", "Menlo"), &b2) {return}
	testing.expect_value(t, b2.revision, u64(4))

	// Catalog epoch alone changes the key even with the same pairing.
	if !assemble_ok(t, &pr, &s, 1, 2, params("", "Menlo"), &b2) {return}
	testing.expect_value(t, b2.revision, u64(5))
	testing.expect(t, !b2.reused)
	k, kok := presenter_key(&pr)
	testing.expect(t, kok && k == Key{1, 1, 2})
}

// ---------------------------------------------------------------------------------------
// Edit history.
// ---------------------------------------------------------------------------------------

@(test)
edits_undo_redo_and_failed_edit :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	s: Src
	if !src_open_jsonl(t, &s, GRAPH_TEXT) {return}
	defer src_close(&s)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)

	b: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	rev0 := b.revision
	l0, _ := el_label(&b, "a", "main")
	testing.expect_value(t, l0, "Hello <A>")
	f0, _ := fill_of_row(b.prepare.sidecar.elements, "a")
	testing.expect_value(t, f0, "#ff0000")
	svg0, st0 := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&svg0)
	testing.expect_value(t, st0, svg.Status.Ok)

	res: edit.Batch_Result
	edit.apply_batch(&s.sess, []edit.Reducer_Op{edit.Update_Element{id = "a", labels = []edit.Label_Entry{{"main", "Edited"}}}}, &res, context.allocator)
	if !testing.expect(t, res.ok) {
		edit.batch_result_destroy(&res)
		return
	}
	edit.batch_result_destroy(&res)
	edit.apply_batch(&s.sess, []edit.Reducer_Op{edit.Update_Element{id = "a", style = edit.Visual_Style{fill = "#00ff00"}}}, &res, context.allocator)
	if !testing.expect(t, res.ok) {
		edit.batch_result_destroy(&res)
		return
	}
	edit.batch_result_destroy(&res)

	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	rev2 := b.revision
	testing.expect(t, rev2 > rev0)
	l2, _ := el_label(&b, "a", "main")
	testing.expect_value(t, l2, "Edited")
	f2, _ := fill_of_row(b.prepare.sidecar.elements, "a")
	testing.expect_value(t, f2, "#00ff00")
	svg2, st2 := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&svg2)
	testing.expect_value(t, st2, svg.Status.Ok)
	testing.expect(t, strings.contains(string(svg2.bytes), "#00ff00") && strings.contains(string(svg2.bytes), "Edited"))
	testing.expect(t, string(svg0.bytes) != string(svg2.bytes))

	// A failed edit keeps the generation and therefore the reuse.
	gen := edit.generation(&s.sess)
	edit.apply_batch(&s.sess, []edit.Reducer_Op{edit.Move_Elements{ids = []string{"missing"}, dx = 1}}, &res, context.allocator)
	testing.expect(t, !res.ok)
	edit.batch_result_destroy(&res)
	testing.expect_value(t, edit.generation(&s.sess), gen)
	fail_next(&env, 1)
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	fail_off(&env)
	testing.expect_value(t, env.fault.calls, 0)
	testing.expect(t, b.reused)
	testing.expect_value(t, b.revision, rev2)

	// Undo twice restores the original content at a newer revision; redo moves forward.
	testing.expect(t, edit.undo(&s.sess).changed)
	testing.expect(t, edit.undo(&s.sess).changed)
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect(t, b.revision > rev2)
	rev_undo := b.revision
	l3, _ := el_label(&b, "a", "main")
	testing.expect_value(t, l3, "Hello <A>")
	f3, _ := fill_of_row(b.prepare.sidecar.elements, "a")
	testing.expect_value(t, f3, "#ff0000")
	svg3, st3 := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&svg3)
	testing.expect_value(t, st3, svg.Status.Ok)
	testing.expect_value(t, string(svg3.bytes), string(svg0.bytes))

	testing.expect(t, edit.redo(&s.sess).changed)
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect(t, b.revision > rev_undo)
	l4, _ := el_label(&b, "a", "main")
	testing.expect_value(t, l4, "Edited")
	f4, _ := fill_of_row(b.prepare.sidecar.elements, "a")
	testing.expect_value(t, f4, "#ff0000")

	// A geometry edit rebuilds too (the key moved) with equal sidecar rows.
	rev_before := b.revision
	edit.apply_batch(&s.sess, []edit.Reducer_Op{edit.Move_Elements{ids = []string{"a"}, dx = 7}}, &res, context.allocator)
	testing.expect(t, res.ok)
	edit.batch_result_destroy(&res)
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect_value(t, b.revision, rev_before + 1)
	testing.expect_value(t, b.snapshot.generation, edit.generation(&s.sess))
}

// ---------------------------------------------------------------------------------------
// Replacement.
// ---------------------------------------------------------------------------------------

@(test)
session_replacement_needs_a_fresh_epoch :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	s: Src
	if !src_open_jsonl(t, &s, BOXES_ONE) {return}
	defer src_close(&s)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)
	b: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	l, _ := el_label(&b, "a", "main")
	testing.expect_value(t, l, "one")
	gen_before := b.snapshot.generation

	// Same address, document ID, generation and counts; different text.
	edit.session_destroy(&s.sess)
	p2: codec.Parse_Result
	codec.parse_doc_jsonl(BOXES_TWO, &p2, context.allocator)
	defer codec.parse_result_destroy(&p2)
	if !testing.expect(t, p2.ok) {return}
	if !testing.expect_value(t, edit.session_init(&s.sess, &p2.doc.doc, catalog.view(&s.lib.catalog), context.allocator), edit.Status.Ok) {
		s.open = false
		catalog.load_result_destroy(&s.lib)
		return
	}
	testing.expect_value(t, edit.generation(&s.sess), gen_before)

	// Violating the host contract (same epoch) is indistinguishable from the old source.
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect(t, b.reused)
	// A fresh epoch rebuilds and the content follows.
	if !assemble_ok(t, &pr, &s, 2, 1, params(), &b) {return}
	testing.expect(t, !b.reused)
	l2, _ := el_label(&b, "a", "main")
	testing.expect_value(t, l2, "two")
	testing.expect_value(t, b.revision, u64(2))
	svg_out, st := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&svg_out)
	testing.expect_value(t, st, svg.Status.Ok)
	testing.expect(t, strings.contains(string(svg_out.bytes), "two"))
}

@(test)
catalog_replacement_and_stale_pairing :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	s: Src
	// The session allocator can fail, so a replacement can fail too.
	if !src_open_jsonl(t, &s, BOXES_ONE, "", env.alloc) {return}
	defer src_close(&s)
	lib2: catalog.Load_Result
	if !load_catalog(t, &lib2, `{"fill":"#abcdef","stroke":"#333333","strokeWidth":1.5}`) {return}
	defer catalog.load_result_destroy(&lib2)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)

	b: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	f0, _ := fill_of_row(b.prepare.sidecar.shapes, "flowchart/rect")
	testing.expect_value(t, f0, DEFAULT_RECT_FILL)
	rev := b.revision

	// The new catalog is not installed yet: stale pairing, even though the key would hit.
	stale := Source{session = &s.sess, catalog = &lib2.catalog, session_epoch = 1, catalog_epoch = 1}
	testing.expect_value(t, presenter_assemble(&pr, stale, params(), &b), Status.Invalid_Binding)
	testing.expect(t, b.snapshot.doc == nil && b.prepare.sidecar == nil)
	testing.expect_value(t, pr.revision, rev)

	// A failed replacement keeps the old binding.
	res: edit.Catalog_Result
	fail_next(&env, 1)
	edit.replace_catalog(&s.sess, catalog.view(&lib2.catalog), &res, context.allocator)
	fail_off(&env)
	testing.expect_value(t, res.status, edit.Status.Out_Of_Memory)
	edit.catalog_result_destroy(&res)
	testing.expect_value(t, presenter_assemble(&pr, Source{&s.sess, &lib2.catalog, 1, 2}, params(), &b), Status.Invalid_Binding)
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect(t, b.reused)
	testing.expect_value(t, b.revision, rev)

	// Retry succeeds; same IDs and widths, changed paint; both outputs change.
	edit.replace_catalog(&s.sess, catalog.view(&lib2.catalog), &res, context.allocator)
	testing.expect_value(t, res.status, edit.Status.Ok)
	edit.catalog_result_destroy(&res)
	testing.expect_value(t, presenter_assemble(&pr, source(&s, 1, 1), params(), &b), Status.Invalid_Binding)
	if !testing.expect_value(t, presenter_assemble(&pr, Source{&s.sess, &lib2.catalog, 1, 2}, params(), &b), Status.Ok) {return}
	testing.expect(t, !b.reused)
	testing.expect_value(t, b.revision, rev + 1)
	f1, _ := fill_of_row(b.prepare.sidecar.shapes, "flowchart/rect")
	testing.expect_value(t, f1, "#abcdef")
	svg_new, st := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&svg_new)
	testing.expect_value(t, st, svg.Status.Ok)
	testing.expect(t, strings.contains(string(svg_new.bytes), "#abcdef"))
	// The session still borrows lib2 and lib2 outlives it; restore the original binding
	// before the Src destroys its own catalog.
	edit.replace_catalog(&s.sess, catalog.view(&s.lib.catalog), &res, context.allocator)
	edit.catalog_result_destroy(&res)
}

@(test)
invalid_bindings :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	s: Src
	if !src_open_jsonl(t, &s, BOXES_ONE) {return}
	defer src_close(&s)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)
	b: Bundle
	good := source(&s, 1, 1)
	for bad in ([]Source{
			{nil, good.catalog, 1, 1},
			{good.session, nil, 1, 1},
			{good.session, good.catalog, 0, 1},
			{good.session, good.catalog, 1, 0},
		}) {
		testing.expect_value(t, presenter_assemble(&pr, bad, params(), &b), Status.Invalid_Binding)
		testing.expect(t, b.snapshot.doc == nil)
	}
	testing.expect_value(t, presenter_assemble(nil, good, params(), &b), Status.Invalid_Argument)
	testing.expect_value(t, presenter_assemble(&pr, good, params(), nil), Status.Invalid_Argument)
	zero: Presenter
	testing.expect_value(t, presenter_assemble(&zero, good, params(), &b), Status.Invalid_Argument)
	testing.expect_value(t, pr.revision, u64(0))
	_, has := presenter_key(&pr)
	testing.expect(t, !has)
}

@(test)
empty_document_and_catalog :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	cat: catalog.Load_Result
	if !testing.expect(t, catalog.load_jsonl(nil, "", &cat, context.allocator)) {return}
	defer catalog.load_result_destroy(&cat)
	doc := edit.Doc {
		v     = 1,
		id    = "empty",
		title = "",
	}
	sess: edit.Session
	if !testing.expect_value(t, edit.session_init(&sess, &doc, catalog.view(&cat.catalog), context.allocator), edit.Status.Ok) {return}
	defer edit.session_destroy(&sess)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)
	b: Bundle
	src := Source{&sess, &cat.catalog, 1, 1}
	if !testing.expect_value(t, presenter_assemble(&pr, src, params(), &b), Status.Ok) {return}
	sc := b.prepare.sidecar
	testing.expect(t, len(sc.shapes) + len(sc.classes) + len(sc.elements) + len(sc.connectors) == 0)
	testing.expect(t, len(sc.element_labels) + len(sc.connector_labels) == 0)
	testing.expect_value(t, len(b.options.shape_styles), 0)
	out, st := svg.export_svg(b.snapshot, b.options, context.allocator)
	defer svg.svg_destroy(&out)
	testing.expect_value(t, st, svg.Status.Ok)
}

// ---------------------------------------------------------------------------------------
// Faults and lifetime.
// ---------------------------------------------------------------------------------------

// Fails the n-th presenter allocation for n = 1, 2, ... until a run injects nothing.
// `setup` readies a presenter in some published state; `act` performs the call under test.
@(test)
fault_sweep_cold_build :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	r: Rich
	rich_init(&r)
	s: Src
	if !src_open_doc(t, &s, &r.doc) {return}
	defer src_close(&s)

	finished := false
	for n in 1 ..< 600 {
		pr: Presenter
		presenter_init(&pr, env.alloc)
		fail_next(&env, n)
		b: Bundle
		st := presenter_assemble(&pr, source(&s, 1, 1), params("main", "Menlo"), &b)
		fail_off(&env)
		if env.fault.failed == 0 {
			testing.expect_value(t, st, Status.Ok)
			presenter_destroy(&pr)
			finished = true
			break
		}
		testing.expectf(t, st == .Allocation, "n=%d status %v", n, st)
		testing.expect(t, b.snapshot.doc == nil && b.prepare.sidecar == nil && b.options.shape_styles == nil)
		_, has := presenter_key(&pr)
		testing.expect(t, !has)
		testing.expect_value(t, pr.revision, u64(0))
		testing.expect_value(t, env.track.current_memory_allocated, i64(0))
		testing.expect_value(t, presenter_assemble(&pr, source(&s, 1, 1), params("main", "Menlo"), &b), Status.Ok)
		testing.expect_value(t, b.revision, u64(1))
		presenter_destroy(&pr)
	}
	testing.expect(t, finished, "sweep did not reach a clean run")
}

@(test)
fault_sweep_replacement_and_descriptor :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	s: Src
	if !src_open_jsonl(t, &s, GRAPH_TEXT) {return}
	defer src_close(&s)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)
	b: Bundle
	if !assemble_ok(t, &pr, &s, 1, 1, params("main", "A"), &b) {return}

	// Descriptor change sweep.
	finished := false
	for n in 1 ..< 20 {
		held := env.track.current_memory_allocated
		fail_next(&env, n)
		st := presenter_assemble(&pr, source(&s, 1, 1), params("other", "B"), &b)
		fail_off(&env)
		if env.fault.failed == 0 {
			testing.expect_value(t, st, Status.Ok)
			finished = true
			break
		}
		testing.expect_value(t, st, Status.Allocation)
		testing.expect(t, b.snapshot.doc == nil)
		testing.expect_value(t, pr.revision, u64(1))
		testing.expect_value(t, env.track.current_memory_allocated, held)
		k, _ := presenter_key(&pr)
		testing.expect_value(t, k, Key{1, 1, 1})
		// The old published descriptor still hits.
		testing.expect_value(t, presenter_assemble(&pr, source(&s, 1, 1), params("main", "A"), &b), Status.Ok)
		testing.expect(t, b.reused && b.revision == 1)
		testing.expect_value(t, pr.revision, u64(1))
	}
	testing.expect(t, finished)
	rev := pr.revision

	// Rebuild sweep after a real edit; the displaced source is released before the retry.
	res: edit.Batch_Result
	edit.apply_batch(&s.sess, []edit.Reducer_Op{edit.Update_Element{id = "a", labels = []edit.Label_Entry{{"main", "Next"}}}}, &res, context.allocator)
	testing.expect(t, res.ok)
	edit.batch_result_destroy(&res)
	old_key, _ := presenter_key(&pr)
	finished = false
	for n in 1 ..< 600 {
		held := env.track.current_memory_allocated
		fail_next(&env, n)
		st := presenter_assemble(&pr, source(&s, 1, 1), params("other", "B"), &b)
		fail_off(&env)
		if env.fault.failed == 0 {
			testing.expect_value(t, st, Status.Ok)
			finished = true
			break
		}
		testing.expect_value(t, st, Status.Allocation)
		testing.expect(t, b.snapshot.doc == nil && b.prepare.sidecar == nil)
		k, _ := presenter_key(&pr)
		testing.expect_value(t, k, old_key)
		testing.expect_value(t, pr.revision, rev)
		testing.expect_value(t, env.track.current_memory_allocated, held)
	}
	testing.expect(t, finished)
	testing.expect_value(t, pr.revision, rev + 1)
	l, _ := el_label(&b, "a", "main")
	testing.expect_value(t, l, "Next")
}

@(test)
survivor_cache_outlives_dead_source :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	pr: Presenter
	presenter_init(&pr, env.alloc)
	defer presenter_destroy(&pr)
	{
		s: Src
		if !src_open_jsonl(t, &s, GRAPH_TEXT) {return}
		b: Bundle
		if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
		src_close(&s)
	}
	// The source is gone; a failed assemble against a new one leaves the cache destroyable.
	s2: Src
	if !src_open_jsonl(t, &s2, BOXES_ONE) {return}
	defer src_close(&s2)
	b2: Bundle
	fail_next(&env, 1)
	st := presenter_assemble(&pr, source(&s2, 2, 1), params(), &b2)
	fail_off(&env)
	testing.expect_value(t, st, Status.Allocation)
	testing.expect_value(t, pr.revision, u64(1))
	k, _ := presenter_key(&pr)
	testing.expect_value(t, k.session_epoch, u64(1))
}

@(test)
revision_ceiling_and_continuation :: proc(t: ^testing.T) {
	env: Env
	env_init(&env)
	defer env_check(t, &env)
	s: Src
	if !src_open_jsonl(t, &s, BOXES_ONE) {return}
	defer src_close(&s)

	// At the maximum nothing can advance; no allocation is attempted.
	full: Presenter
	presenter_init(&full, env.alloc, max(u64))
	b: Bundle
	fail_next(&env, 0)
	testing.expect_value(t, presenter_assemble(&full, source(&s, 1, 1), params(), &b), Status.Revision_Exhausted)
	testing.expect_value(t, env.fault.calls, 0)
	testing.expect(t, b.snapshot.doc == nil)
	_, has := presenter_key(&full)
	testing.expect(t, !has)
	presenter_destroy(&full)

	// One below: the last advance succeeds, exact hits stay legal, further advances fail.
	pr: Presenter
	presenter_init(&pr, env.alloc, max(u64) - 1)
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect_value(t, b.revision, max(u64))
	if !assemble_ok(t, &pr, &s, 1, 1, params(), &b) {return}
	testing.expect(t, b.reused)
	testing.expect_value(t, b.revision, max(u64))
	testing.expect_value(t, presenter_assemble(&pr, source(&s, 1, 1), params("x"), &b), Status.Revision_Exhausted)
	testing.expect_value(t, presenter_assemble(&pr, source(&s, 2, 1), params(), &b), Status.Revision_Exhausted)
	testing.expect_value(t, pr.revision, max(u64))
	k, _ := presenter_key(&pr)
	testing.expect_value(t, k, Key{1, 1, 1})
	// Destruction zeroes everything; a continuation starts above the issued revision.
	last := pr.revision
	presenter_destroy(&pr)
	presenter_destroy(&pr)
	testing.expect_value(t, pr.revision, u64(0))
	cont: Presenter
	presenter_init(&cont, env.alloc, 41)
	if !assemble_ok(t, &cont, &s, 1, 1, params(), &b) {return}
	testing.expect_value(t, b.revision, u64(42))
	presenter_destroy(&cont)
	testing.expect(t, last == max(u64))
}
