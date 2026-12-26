#+build darwin
#+test
package emaki_window_commands

// One request is decoded once: none before admission, one when it is denied or malformed and
// one when it executes, also when its bytes are borrowed from the revision it replaces.

import "core:testing"
import cmd "../diagram_command"
import edit "../diagram_edit"
import win "../diagram_window"

// The document title is itself a command.
ALIAS_DOC ::
	`{"k":"doc","v":1,"id":"d","title":"{\"cmd\":\"apply_ops\",\"ops\":[{\"op\":\"move_elements\",\"ids\":[\"box\"],\"dx\":5,\"dy\":0}]}","libraries":["flowchart"]}` +
	"\n" +
	`{"k":"el","id":"box","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a"}` +
	"\n"

decodes_of :: proc(t: ^testing.T, h: ^win.Host, text: string, want: int, disposition: Disposition, why: Reason) {
	rep: Reply
	defer reply_destroy(&rep)
	start := cmd.decode_calls
	run_json(h, text, &rep)
	testing.expectf(t, cmd.decode_calls - start == want, "%s: %d decodes, want %d", text, cmd.decode_calls - start, want)
	testing.expect_value(t, rep.disposition, disposition)
	testing.expect_value(t, rep.reason, why)
}

@(test)
test_each_admitted_request_is_decoded_once :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {
		return
	}
	defer win.host_free(h)
	decodes_of(t, h, MOVE_5, 1, .Succeeded, .None)
	decodes_of(t, h, EXPORT, 1, .Succeeded, .None)
	decodes_of(t, h, `{"cmd":`, 1, .Failed, .Decode_Error)
	decodes_of(t, h, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["gone"],"dx":1,"dy":0}]}`, 1, .Failed, .Command_Error)

	ro := open(t, BOX_DOC, true)
	if ro == nil {
		return
	}
	defer win.host_free(ro)
	decodes_of(t, ro, MOVE_5, 1, .Rejected, .Denied_Read_Only)

	h.busy = true
	decodes_of(t, h, MOVE_5, 0, .Rejected, .Busy)
	h.busy = false
}

@(test)
test_request_borrowed_from_the_replaced_revision :: proc(t: ^testing.T) {
	aliased := open(t, ALIAS_DOC)
	if aliased == nil {
		return
	}
	defer win.host_free(aliased)
	literal := open(t, ALIAS_DOC)
	if literal == nil {
		return
	}
	defer win.host_free(literal)

	borrowed := edit.snapshot(&aliased.sess).doc.title
	a, b: Reply
	defer reply_destroy(&a)
	defer reply_destroy(&b)
	start := cmd.decode_calls
	run_json(aliased, borrowed, &a)
	testing.expect_value(t, cmd.decode_calls - start, 1)
	run_json(literal, MOVE_5, &b)
	testing.expect_value(t, a.disposition, Disposition.Succeeded)
	testing.expect_value(t, string(a.result.bytes), string(b.result.bytes))
	testing.expect(t, shot_of(aliased) == shot_of(literal))
}
