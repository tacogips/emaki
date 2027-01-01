#+test
#+build darwin
package diagram_recovery

import "core:strings"
import "core:testing"

import cat "../diagram_catalog"
import edit "../diagram_edit"
import input "../diagram_input"
import codec "../diagram_io"
import "../recovery"

LABEL_FIXTURE :: `{"k":"doc","v":1,"id":"label","title":"Label","libraries":["flowchart"]}` + "\n" +
	`{"k":"el","id":"first","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a","labels":{"main":"Start"}}` + "\n" +
	`{"k":"el","id":"other","shape":"flowchart/rect","x":200,"y":40,"w":100,"h":100,"z":"b"}` + "\n" +
	`{"k":"conn","id":"edge","from":{"el":"first","port":"e"},"to":{"el":"other","port":"w"},"routing":"straight","z":"c"}` + "\n"

label_event :: proc(t: ^testing.T, c: ^input.Controller, ev: input.Event) -> bool {
	out: input.Outcome
	defer input.outcome_destroy(&out)
	return testing.expect_value(t, input.handle_event(c, ev, &out, context.allocator), input.Status.Ok)
}

label_work_bytes :: proc(t: ^testing.T, c: ^input.Controller, s: ^edit.Session) -> string {
	before, history := stamp(c, s), edit.history_info(s, false)
	draft := c.draft
	snap: recovery.Snapshot
	if !testing.expect_value(t, snapshot(c, s, 1, &snap, context.allocator), recovery.Capture.Ready) do return ""
	defer recovery.snapshot_destroy(&snap, context.allocator)
	body, ok := snap.encode(snap.data, context.temp_allocator)
	if !testing.expect(t, ok) do return ""
	testing.expect_value(t, stamp(c, s), before)
	testing.expect_value(t, edit.history_info(s, false), history)
	testing.expect(t, c.draft.active == draft.active && c.draft.id == draft.id &&
		c.draft.slot == draft.slot && raw_data(c.draft.text) == raw_data(draft.text))
	return body
}

@(test)
label_is_work :: proc(t: ^testing.T) {
	catalog: cat.Load_Result
	if !testing.expect(t, cat.load_builtin(&catalog, context.allocator)) do return
	defer cat.load_result_destroy(&catalog)
	parsed: codec.Parse_Result
	defer codec.parse_result_destroy(&parsed)
	codec.parse_doc_jsonl(LABEL_FIXTURE, &parsed, context.allocator)
	if !testing.expect(t, parsed.ok, parsed.err.message) do return
	s: edit.Session
	if !testing.expect_value(t, edit.session_init(&s, &parsed.doc.doc, cat.view(&catalog.catalog), context.allocator), edit.Status.Ok) do return
	defer edit.session_destroy(&s)
	c: input.Controller
	if !testing.expect_value(t, input.controller_init(&c, context.allocator), input.Status.Ok) do return
	defer input.controller_destroy(&c)
	c.editable = true
	binding := input.Binding{session = &s, catalog = &catalog.catalog, session_epoch = 1, catalog_epoch = 1}
	if !testing.expect_value(t, input.controller_bind(&c, binding), input.Status.Ok) do return
	plain := label_work_bytes(t, &c, &s)
	for at, i in ([2][2]f64{{90, 90}, {170, 90}}) {
		if !label_event(t, &c, input.Double_Click{pos = at}) do return
		if !testing.expect(t, c.draft.active && c.draft.is_connector == (i == 1)) do return
		testing.expect_value(t, label_work_bytes(t, &c, &s), plain)
		if !label_event(t, &c, input.Text_Input{text = "日"}) do return
		typed := label_work_bytes(t, &c, &s)
		testing.expect(t, typed != plain && strings.contains(typed, "日"), typed)
		if !label_event(t, &c, input.Key_Event{cmd = .Backspace}) do return
		testing.expect_value(t, label_work_bytes(t, &c, &s), plain)
		if !label_event(t, &c, input.Text_Input{text = "日"}) do return
		if !label_event(t, &c, input.Key_Event{cmd = .Escape}) do return
		testing.expect_value(t, label_work_bytes(t, &c, &s), plain)
		if !label_event(t, &c, input.Double_Click{pos = at}) do return
		if !label_event(t, &c, input.Text_Input{text = "日"}) do return
		pinned: recovery.Snapshot
		if !testing.expect_value(t, snapshot(&c, &s, 1, &pinned, context.allocator), recovery.Capture.Ready) do return
		defer recovery.snapshot_destroy(&pinned, context.allocator)
		if !label_event(t, &c, input.Key_Event{cmd = .Enter}) do return
		saved, ok := pinned.encode(pinned.data, context.temp_allocator)
		testing.expect(t, ok)
		testing.expect_value(t, saved, typed)
		testing.expect_value(t, label_work_bytes(t, &c, &s), typed)
		_ = edit.undo(&s)
	}
}
