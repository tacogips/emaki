#+build darwin
package main

// Real Odin replay of odin/diagram_presenter/presenter.qnt ITF traces.
//
// Every trace runs against a fresh production catalog, session and presenter. The only
// inputs are the decoded action fields (op, input):
//
//   present(scene, family, fail)  scene/family selector 0 = "" and 1 = "main" / "Menlo";
//                                 fail = 1 makes the first presenter allocation fail
//   edit(v)                       Update_Element label "L<v>" on element "a"
//   undo, redo                    real session history
//   replace_session(v)            session_destroy + session_init at the same address, a fresh
//                                 host epoch, generation 1, label "L<v>"
//   swap_catalog(p, fail)         a catalog with the same shape IDs and widths but default
//                                 fill "#0000<p>", installed through real replace_catalog;
//                                 fail = 1 makes the first session allocation fail
//
// Host epochs are assigned here by the same rule the model states (fresh, never recycled).
// Nothing in the expected state is copied into the implementation: status, hit, reuse,
// generation, epochs, content, stacks, cached identities, revision, descriptor and the
// published label and default paint are all read back from the real objects. The pre-state is
// captured from the real objects before each step.

import pres ".."
import catalog "../../diagram_catalog"
import edit "../../diagram_edit"
import codec "../../diagram_io"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import q "../../../vendor/raven/quint-odin"

VARS := []string {
	"op", "input", "status", "hit", "reused",
	"gen", "sess_epoch", "cat_epoch", "next_epoch", "content", "paint", "undo", "redo",
	"has", "ck_s", "ck_g", "ck_c", "scene", "family", "rev", "label", "pshade",
	"pre_gen", "pre_rev", "pre_has", "pre_ck_s", "pre_ck_g", "pre_ck_c",
	"pre_scene", "pre_family", "pre_label", "pre_paint",
}

Action :: struct {
	op:    string,
	input: []int,
}

Expected :: struct {
	op:         string,
	input:      []int,
	status:     string,
	hit:        bool,
	reused:     bool,
	gen:        int,
	sess_epoch: int,
	cat_epoch:  int,
	next_epoch: int,
	content:    int,
	paint:      int,
	undo:       []int,
	redo:       []int,
	has:        bool,
	ck_s:       int,
	ck_g:       int,
	ck_c:       int,
	scene:      int,
	family:     int,
	rev:        int,
	label:      int,
	pshade:     int,
	pre_gen:    int,
	pre_rev:    int,
	pre_has:    bool,
	pre_ck_s:   int,
	pre_ck_g:   int,
	pre_ck_c:   int,
	pre_scene:  int,
	pre_family: int,
	pre_label:  int,
	pre_paint:  int,
}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.input = decode_int_list(q.field_value(row, "input"), a) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	str :: proc(row: q.Record, name: string) -> (string, q.Decode_Error) {
		return q.expect_string(q.field_value(row, name))
	}
	num :: proc(row: q.Record, name: string) -> (int, q.Decode_Error) {
		return q.expect_int(q.field_value(row, name), int)
	}
	flag :: proc(row: q.Record, name: string) -> (bool, q.Decode_Error) {
		return q.expect_bool(q.field_value(row, name))
	}
	r.op = str(row, "op") or_return
	r.input = decode_int_list(q.field_value(row, "input"), a) or_return
	r.status = str(row, "status") or_return
	r.hit = flag(row, "hit") or_return
	r.reused = flag(row, "reused") or_return
	r.gen = num(row, "gen") or_return
	r.sess_epoch = num(row, "sess_epoch") or_return
	r.cat_epoch = num(row, "cat_epoch") or_return
	r.next_epoch = num(row, "next_epoch") or_return
	r.content = num(row, "content") or_return
	r.paint = num(row, "paint") or_return
	r.undo = decode_int_list(q.field_value(row, "undo"), a) or_return
	r.redo = decode_int_list(q.field_value(row, "redo"), a) or_return
	r.has = flag(row, "has") or_return
	r.ck_s = num(row, "ck_s") or_return
	r.ck_g = num(row, "ck_g") or_return
	r.ck_c = num(row, "ck_c") or_return
	r.scene = num(row, "scene") or_return
	r.family = num(row, "family") or_return
	r.rev = num(row, "rev") or_return
	r.label = num(row, "label") or_return
	r.pshade = num(row, "pshade") or_return
	r.pre_gen = num(row, "pre_gen") or_return
	r.pre_rev = num(row, "pre_rev") or_return
	r.pre_has = flag(row, "pre_has") or_return
	r.pre_ck_s = num(row, "pre_ck_s") or_return
	r.pre_ck_g = num(row, "pre_ck_g") or_return
	r.pre_ck_c = num(row, "pre_ck_c") or_return
	r.pre_scene = num(row, "pre_scene") or_return
	r.pre_family = num(row, "pre_family") or_return
	r.pre_label = num(row, "pre_label") or_return
	r.pre_paint = num(row, "pre_paint") or_return
	return r, nil
}

// ---------------------------------------------------------------------------------------
// Real objects.
// ---------------------------------------------------------------------------------------

// Fails the `fail_at`-th acquiring call (1 based) since the last reset.
Fault :: struct {
	inner:   mem.Allocator,
	calls:   int,
	fail_at: int,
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
			return nil, .Out_Of_Memory
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

Pre :: struct {
	gen:    int,
	rev:    int,
	has:    bool,
	ck_s:   int,
	ck_g:   int,
	ck_c:   int,
	scene:  int,
	family: int,
	label:  int,
	paint:  int,
}

State :: struct {
	fault:      Fault,
	alloc:      mem.Allocator, // fault injecting; used by the presenter and the session
	libs:       [dynamic]^catalog.Load_Result, // every installed catalog, kept alive to the end
	cur:        ^catalog.Load_Result,
	sess:       edit.Session,
	sess_open:  bool,
	pr:         pres.Presenter,
	ready:      bool,
	sess_epoch: u64,
	cat_epoch:  u64,
	next_epoch: u64,
	op:         string,
	input:      [dynamic]int,
	status:     string,
	hit:        bool,
	reused:     bool,
	pre:        Pre,
}

SCENE_NAMES := [2]string{"", "main"}
FAMILY_NAMES := [2]string{"", "Menlo"}

selector_of :: proc(s: string, names: [2]string) -> int {
	for n, i in names {
		if s == n {return i}
	}
	return -1
}

fail_next :: proc(st: ^State, n: int) {
	st.fault.calls = 0
	st.fault.fail_at = n
}

fail_off :: proc(st: ^State) {
	st.fault.fail_at = 0
}

doc_text :: proc(v: int) -> string {
	return strings.concatenate(
		{
			`{"k":"doc","v":1,"id":"d","title":"T","libraries":["flowchart"]}` + "\n",
			`{"k":"el","id":"a","shape":"flowchart/rect","x":0,"y":0,"w":40,"h":20,"z":"a","labels":{"main":"L`,
			fmt.tprintf("%d", v),
			`"}}` + "\n",
		},
		context.temp_allocator,
	)
}

// A catalog with the same shape ID and width and a paint that encodes `p`.
make_catalog :: proc(p: int) -> ^catalog.Load_Result {
	base: catalog.Load_Result
	if !catalog.load_builtin(&base, context.allocator) {return nil}
	defer catalog.load_result_destroy(&base)
	text := strings.concatenate(
		{
			`{"k":"lib","v":1,"namespace":"flowchart","name":"Override"}` + "\n",
			`{"k":"shape","v":1,"id":"flowchart/rect","name":"Rect","defaultSize":[160,100],"ports":[{"id":"only","x":1,"y":2}],"styleDefaults":{"fill":"#0000`,
			fmt.tprintf("%02x", p),
			`","stroke":"#333333","strokeWidth":1.5},"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":"w","y":"h"}],"fill":"none","stroke":false}]}` + "\n",
		},
		context.temp_allocator,
	)
	out := new(catalog.Load_Result)
	if !catalog.load_jsonl(&base.catalog, text, out, context.allocator) {
		catalog.load_result_destroy(out)
		free(out)
		return nil
	}
	return out
}

free_catalog :: proc(l: ^catalog.Load_Result) {
	catalog.load_result_destroy(l)
	free(l)
}

open_session :: proc(st: ^State, v: int) -> bool {
	parsed: codec.Parse_Result
	codec.parse_doc_jsonl(doc_text(v), &parsed, context.allocator)
	defer codec.parse_result_destroy(&parsed)
	if !parsed.ok {return false}
	if edit.session_init(&st.sess, &parsed.doc.doc, catalog.view(&st.cur.catalog), st.alloc) != .Ok {return false}
	st.sess_open = true
	return true
}

label_value :: proc(s: string) -> int {
	if len(s) < 2 || s[0] != 'L' {return -1}
	v, ok := strconv.parse_int(s[1:], 10)
	return v if ok else -1
}

paint_value :: proc(fill: string) -> int {
	if len(fill) != 7 || fill[0] != '#' {return -1}
	v, ok := strconv.parse_int(fill[5:], 16)
	return v if ok else -1
}

// Content of one revision's document: the label of element "a".
doc_content :: proc(d: ^edit.Doc) -> int {
	if len(d.elements) != 1 || len(d.elements[0].labels) != 1 {return -1}
	return label_value(d.elements[0].labels[0].value)
}

stack_contents :: proc(top: ^edit.Revision, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 4, allocator)
	for r := top; r != nil; r = r.link {
		append(&out, doc_content(&r.doc))
	}
	return out
}

catalog_paint :: proc(l: ^catalog.Load_Result) -> int {
	m := catalog.get_meta(&l.catalog, "flowchart/rect")
	if m == nil {return -1}
	sd, has := m.style_defaults.?
	if !has {return -1}
	fill, hf := sd.fill.?
	if !hf {return -1}
	return paint_value(fill)
}

observe_pre :: proc(st: ^State) -> Pre {
	pre := Pre {
		gen = int(edit.generation(&st.sess)),
		rev = int(pres.presenter_revision(&st.pr)),
	}
	if k, ok := pres.presenter_key(&st.pr); ok {
		pre.has = true
		pre.ck_s = int(k.session_epoch)
		pre.ck_g = int(k.generation)
		pre.ck_c = int(k.catalog_epoch)
	}
	if pub, ok := pres.presenter_published(&st.pr); ok {
		pre.scene = selector_of(pub.scene, SCENE_NAMES)
		pre.family = selector_of(pub.family, FAMILY_NAMES)
		pre.label = published_label(pub)
		pre.paint = published_paint(pub)
	}
	return pre
}

published_label :: proc(pub: pres.Published) -> int {
	for l in pub.element_labels {
		if l.id == "a" && l.slot == "main" {return label_value(l.text)}
	}
	return -1
}

published_paint :: proc(pub: pres.Published) -> int {
	for s in pub.shapes {
		if s.id == "flowchart/rect" {
			if f, ok := s.fields.fill.?; ok {return paint_value(f)}
		}
	}
	return -1
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || len(a.input) != 0 {return false}
	st.fault.inner = runtime.heap_allocator()
	st.alloc = mem.Allocator {
		procedure = fault_proc,
		data      = &st.fault,
	}
	st.cur = make_catalog(1)
	if st.cur == nil {return false}
	append(&st.libs, st.cur)
	if !open_session(st, 1) {return false}
	if pres.presenter_init(&st.pr, st.alloc) != .Ok {return false}
	st.ready = true
	st.sess_epoch = 1
	st.cat_epoch = 1
	st.next_epoch = 2
	st.op = "init"
	st.status = "ok"
	st.hit = false
	st.reused = false
	st.input = make([dynamic]int, 0, 4, context.allocator)
	st.pre = observe_pre(st)
	return true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {return false}
	st.pre = observe_pre(st)
	clear(&st.input)
	for v in a.input {
		append(&st.input, v)
	}
	st.op = a.op
	st.status = "ok"
	st.hit = false
	st.reused = false
	switch a.op {
	case "present":
		if len(a.input) != 3 {return false}
		sc, fam := a.input[0], a.input[1]
		if sc < 0 || sc > 1 || fam < 0 || fam > 1 {return false}
		hits := st.pr.stats.hits
		if a.input[2] == 1 {fail_next(st, 1)}
		b: pres.Bundle
		res := pres.presenter_assemble(
			&st.pr,
			pres.Source{session = &st.sess, catalog = &st.cur.catalog, session_epoch = st.sess_epoch, catalog_epoch = st.cat_epoch},
			pres.Frame_Params{scene = SCENE_NAMES[sc], font_family = FAMILY_NAMES[fam]},
			&b,
		)
		fail_off(st)
		#partial switch res {
		case .Ok:
			st.status = "ok"
			st.hit = st.pr.stats.hits == hits + 1
			st.reused = b.reused
		case .Allocation:
			st.status = "alloc"
		case:
			return false
		}
	case "edit":
		if len(a.input) != 1 {return false}
		text := fmt.tprintf("L%d", a.input[0])
		res: edit.Batch_Result
		edit.apply_batch(&st.sess, []edit.Reducer_Op{edit.Update_Element{id = "a", labels = []edit.Label_Entry{{"main", text}}}}, &res, context.allocator)
		defer edit.batch_result_destroy(&res)
		if !res.ok {return false}
	case "undo":
		if len(a.input) != 0 {return false}
		if edit.undo(&st.sess).status != .Ok {return false}
	case "redo":
		if len(a.input) != 0 {return false}
		if edit.redo(&st.sess).status != .Ok {return false}
	case "replace_session":
		if len(a.input) != 1 {return false}
		edit.session_destroy(&st.sess)
		st.sess_open = false
		if !open_session(st, a.input[0]) {return false}
		st.sess_epoch = st.next_epoch
		st.next_epoch += 1
	case "swap_catalog":
		if len(a.input) != 2 {return false}
		fresh := make_catalog(a.input[0])
		if fresh == nil {return false}
		res: edit.Catalog_Result
		if a.input[1] == 1 {fail_next(st, 1)}
		edit.replace_catalog(&st.sess, catalog.view(&fresh.catalog), &res, context.allocator)
		fail_off(st)
		defer edit.catalog_result_destroy(&res)
		#partial switch res.status {
		case .Ok:
			append(&st.libs, fresh)
			st.cur = fresh
			st.cat_epoch = st.next_epoch
			st.next_epoch += 1
		case .Out_Of_Memory:
			st.status = "alloc"
			free_catalog(fresh) // a failed replacement never borrowed it
		case:
			free_catalog(fresh)
			return false
		}
	case:
		return false
	}
	return true
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, st.op) && ok
	ok = q.check_list(diffs, "input", e.input, st.input[:]) && ok
	ok = q.check_field(diffs, "status", e.status, st.status) && ok
	ok = q.check_field(diffs, "hit", e.hit, st.hit) && ok
	ok = q.check_field(diffs, "reused", e.reused, st.reused) && ok

	ok = q.check_field(diffs, "gen", e.gen, int(edit.generation(&st.sess))) && ok
	ok = q.check_field(diffs, "sess_epoch", e.sess_epoch, int(st.sess_epoch)) && ok
	ok = q.check_field(diffs, "cat_epoch", e.cat_epoch, int(st.cat_epoch)) && ok
	ok = q.check_field(diffs, "next_epoch", e.next_epoch, int(st.next_epoch)) && ok
	ok = q.check_field(diffs, "content", e.content, doc_content(&st.sess.current.doc)) && ok
	ok = q.check_field(diffs, "paint", e.paint, catalog_paint(st.cur)) && ok
	undo := stack_contents(st.sess.undo_top, context.temp_allocator)
	redo := stack_contents(st.sess.redo_top, context.temp_allocator)
	ok = q.check_list(diffs, "undo", e.undo, undo[:]) && ok
	ok = q.check_list(diffs, "redo", e.redo, redo[:]) && ok

	now := observe_pre(st)
	ok = q.check_field(diffs, "has", e.has, now.has) && ok
	ok = q.check_field(diffs, "ck_s", e.ck_s, now.ck_s) && ok
	ok = q.check_field(diffs, "ck_g", e.ck_g, now.ck_g) && ok
	ok = q.check_field(diffs, "ck_c", e.ck_c, now.ck_c) && ok
	ok = q.check_field(diffs, "rev", e.rev, now.rev) && ok
	// Before the first publication the model holds selector 0 and zero content; the real
	// presenter reports "no entry" through `has`, so only compare published values.
	if now.has {
		ok = q.check_field(diffs, "scene", e.scene, now.scene) && ok
		ok = q.check_field(diffs, "family", e.family, now.family) && ok
		ok = q.check_field(diffs, "label", e.label, now.label) && ok
		ok = q.check_field(diffs, "pshade", e.pshade, now.paint) && ok
	} else {
		ok = q.check_field(diffs, "scene", e.scene, 0) && ok
		ok = q.check_field(diffs, "family", e.family, 0) && ok
		ok = q.check_field(diffs, "label", e.label, 0) && ok
		ok = q.check_field(diffs, "pshade", e.pshade, 0) && ok
	}

	pre := st.pre
	ok = q.check_field(diffs, "pre_gen", e.pre_gen, pre.gen) && ok
	ok = q.check_field(diffs, "pre_rev", e.pre_rev, pre.rev) && ok
	ok = q.check_field(diffs, "pre_has", e.pre_has, pre.has) && ok
	ok = q.check_field(diffs, "pre_ck_s", e.pre_ck_s, pre.ck_s) && ok
	ok = q.check_field(diffs, "pre_ck_g", e.pre_ck_g, pre.ck_g) && ok
	ok = q.check_field(diffs, "pre_ck_c", e.pre_ck_c, pre.ck_c) && ok
	if pre.has {
		ok = q.check_field(diffs, "pre_scene", e.pre_scene, pre.scene) && ok
		ok = q.check_field(diffs, "pre_family", e.pre_family, pre.family) && ok
		ok = q.check_field(diffs, "pre_label", e.pre_label, pre.label) && ok
		ok = q.check_field(diffs, "pre_paint", e.pre_paint, pre.paint) && ok
	} else {
		ok = q.check_field(diffs, "pre_scene", e.pre_scene, 0) && ok
		ok = q.check_field(diffs, "pre_family", e.pre_family, 0) && ok
		ok = q.check_field(diffs, "pre_label", e.pre_label, 0) && ok
		ok = q.check_field(diffs, "pre_paint", e.pre_paint, 0) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	delete(st.input)
	if st.ready {
		pres.presenter_destroy(&st.pr)
	}
	if st.sess_open {
		edit.session_destroy(&st.sess)
	}
	for l in st.libs {
		free_catalog(l)
	}
	delete(st.libs)
	st^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "diagram_presenter_cache",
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
