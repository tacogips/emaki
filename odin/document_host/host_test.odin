#+test
package document_host

import "core:testing"

import "../document"
import dv "../document_view"
import "../rich"
import "../stream"

dv_sel :: proc(a, h: uint) -> document.Selection {
	return document.Selection{a, h}
}

Recorder :: struct {
	calls: int,
	last:  [64]u8,
	n:     int,
	fail:  bool,
	host:  ^Host, // set to prove reentry is rejected
	reentry: Error,
	query_available: bool,
}

record :: proc(user: rawptr, value: string) -> bool {
	r := (^Recorder)(user)
	r.calls += 1
	r.n = copy(r.last[:], value)
	if r.host != nil {
		r.reentry = dispatch(r.host, Focus(true)).err
		_, has_snapshot := snapshot(r.host)
		_, has_text := text(r.host)
		_, has_selection := selected_text(r.host)
		r.query_available = has_snapshot || has_text || has_selection || lifetime(r.host) != 0
	}
	return !r.fail
}

recorded :: proc(r: ^Recorder) -> string {
	return string(r.last[:r.n])
}

open :: proc(t: ^testing.T, h: ^Host, rec: ^Recorder, body: string, vim_off := false) {
	testing.expect_value(t, host_init(h, Config{sink = {rec, record}, vim_disabled = vim_off}), Error.None)
	r := bind(h, dv.Text_Source{text = body})
	testing.expect_value(t, r.err, Error.None)
	testing.expect_value(t, dispatch(h, Focus(true)).err, Error.None)
}

press :: proc(h: ^Host, r: rune, shift := false, cmd := false) -> Result {
	return dispatch(h, Key_Input{rune = r, shift = shift, cmd = cmd})
}

// Reading geometry must not cancel the fresh-bind top policy or retire a generation.
@(test)
geometry_reads_keep_a_fresh_bind :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "one")
	defer host_destroy(&h)
	testing.expect_value(t, set_viewport(&h, 1000), Error.None)
	before, _ := snapshot(&h)
	testing.expect(t, h.s.initial_top)
	total, total_ok := total_height(&h)
	viewport, viewport_ok := viewport_height(&h)
	testing.expect(t, total_ok && viewport_ok)
	testing.expect_value(t, viewport, f32(1000))
	testing.expect(t, total > 0 && total < viewport, "the extent is the content and is not padded")
	after, _ := snapshot(&h)
	testing.expect_value(t, after.generation, before.generation)
	testing.expect(t, h.s.initial_top)
	_, total_ok = total_height(nil)
	_, viewport_ok = viewport_height(nil)
	testing.expect(t, !total_ok && !viewport_ok)
}

@(test)
focus_changes_request_redraw :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect(t, dispatch(&h, Focus(true)).redraw)
	testing.expect(t, !dispatch(&h, Focus(true)).redraw)
	testing.expect(t, dispatch(&h, Focus(false)).redraw)
	s, ok := snapshot(&h)
	testing.expect(t, ok && !s.focused)
	testing.expect(t, !dispatch(&h, Focus(false)).redraw)
}

head_of :: proc(h: ^Host) -> uint {
	s, _ := snapshot(h)
	return s.selection.head
}

@(test)
modified_shortcuts_clear_pending_operator :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abc")
	defer host_destroy(&h)
	modified_keys := [2]Key_Input{{rune = 'q', alt = true}, {rune = 'q', ctrl = true}}
	for modified in modified_keys {
		testing.expect_value(t, set_selection16(&h, {0, 0}, false).err, Error.None)
		testing.expect_value(t, press(&h, 'd').err, Error.Read_Only)
		dispatch(&h, modified)
		r := press(&h, 'l')
		testing.expect_value(t, r.err, Error.None)
		testing.expect_value(t, head_of(&h), uint(1))
	}
}

@(test)
visual_mode_toggle_requests_redraw_with_collapsed_selection :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abc")
	defer host_destroy(&h)
	expected_modes := [2]Mode{.Visual, .Normal}
	for expected in expected_modes {
		r := press(&h, 'v')
		s, ok := snapshot(&h)
		testing.expect(t, ok && r.consumed && r.redraw && !r.selection_changed)
		testing.expect_value(t, r.err, Error.None)
		testing.expect_value(t, s.mode, expected)
	}
}

@(test)
unready_rich_source_preserves_previous_source :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "original")
	defer host_destroy(&h)
	testing.expect_value(t, set_selection16(&h, {1, 3}, false).err, Error.None)
	before, _ := snapshot(&h)
	store: rich.Rich_Store
	sources := [2]dv.Rich_Source{{text = "replacement"}, {text = "replacement", store = &store}}
	for source in sources {
		testing.expect_value(t, bind(&h, source).err, Error.Invalid_Data)
		after, ok := snapshot(&h)
		body, text_ok := text(&h)
		testing.expect(t, ok && text_ok)
		testing.expect_value(t, body, "original")
		testing.expect_value(t, after.source_epoch, before.source_epoch)
		testing.expect_value(t, after.generation, before.generation)
		testing.expect_value(t, after.selection, before.selection)
	}
}

@(test)
last_source_epoch_commits_once_and_preserves_cached_index :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "old")
	defer host_destroy(&h)
	h.s.epoch = max(u64) - 1
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "a😀"}).err, Error.None)
	before, ok := snapshot(&h)
	testing.expect(t, ok)
	testing.expect_value(t, before.source_epoch, max(u64))
	n, err := length16(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, u64(3))
	for _ in 0 ..< 2 {
		testing.expect_value(t, bind(&h, dv.Text_Source{text = "different"}).err, Error.Overflow)
		after, snapshot_ok := snapshot(&h)
		body, text_ok := text(&h)
		again, index_err := length16(&h)
		testing.expect(t, snapshot_ok && text_ok)
		testing.expect_value(t, after.source_epoch, before.source_epoch)
		testing.expect_value(t, after.generation, before.generation)
		testing.expect_value(t, body, "a😀")
		testing.expect_value(t, index_err, Error.None)
		testing.expect_value(t, again, u64(3))
	}
}

@(test)
source_epoch_exhaustion_preserves_source_and_selection :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "original")
	defer host_destroy(&h)
	testing.expect_value(t, set_selection16(&h, {1, 3}, false).err, Error.None)
	h.s.epoch = max(u64)
	before, _ := snapshot(&h)
	for _ in 0 ..< 2 {
		testing.expect_value(t, bind(&h, dv.Text_Source{text = "replacement"}).err, Error.Overflow)
		after, _ := snapshot(&h)
		body, ok := text(&h)
		testing.expect(t, ok)
		testing.expect_value(t, body, "original")
		testing.expect_value(t, after.source_epoch, before.source_epoch)
		testing.expect_value(t, after.selection, before.selection)
		testing.expect_value(t, after.generation, before.generation)
	}
}

@(test)
exhausted_epoch_rejects_new_feed_but_allows_equal_version :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, []stream.Entry_View{}).err, Error.None)
	h.s.epoch = max(u64)
	before, _ := snapshot(&h)
	testing.expect_value(t, refresh_entries(&h, nil, 0).err, Error.None)
	testing.expect_value(t, refresh_entries(&h, nil, 1).err, Error.Overflow)
	testing.expect_value(t, refresh_stream(&h, nil, 1).err, Error.Wrong_Source)
	after, _ := snapshot(&h)
	testing.expect_value(t, after.source_epoch, before.source_epoch)
	testing.expect_value(t, after.version, before.version)
	testing.expect_value(t, after.generation, before.generation)
}

// A live producer may change before the Host is refreshed. The committed view
// and its UTF-16 index must remain stable until a newer version is accepted.
@(test)
live_stream_refresh_commits_only_newer_versions :: proc(t: ^testing.T) {
	producer: stream.Stream
	stream.stream_init(&producer)
	defer stream.stream_destroy(&producer)
	id, start_err := stream.stream_start_stream(&producer)
	testing.expect_value(t, start_err, stream.Error.None)
	applied, append_err := stream.stream_append_by_id(&producer, id, "日😀")
	testing.expect(t, applied)
	testing.expect_value(t, append_err, stream.Error.None)

	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, &producer).err, Error.None)
	before, _ := snapshot(&h)
	n, err := length16(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, u64(3))

	applied, append_err = stream.stream_append_by_id(&producer, id, "本")
	testing.expect(t, applied)
	testing.expect_value(t, append_err, stream.Error.None)
	testing.expect_value(t, refresh_stream(&h, &producer, before.version).err, Error.None)
	body, ok := text(&h)
	testing.expect(t, ok)
	testing.expect_value(t, body, "日😀")
	n, err = length16(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, u64(3))

	testing.expect_value(t, refresh_stream(&h, &producer, before.version + 1).err, Error.None)
	after, _ := snapshot(&h)
	body, ok = text(&h)
	testing.expect(t, ok)
	testing.expect_value(t, body, "日😀本")
	testing.expect_value(t, after.source_epoch, before.source_epoch + 1)
	n, err = length16(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, u64(4))
	testing.expect_value(t, refresh_stream(&h, &producer, before.version).err, Error.Obsolete)
	body, ok = text(&h)
	testing.expect(t, ok)
	testing.expect_value(t, body, "日😀本")
}

@(test)
utf16_queries_floor_to_scalars :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "a😀é́こ\nz")
	defer host_destroy(&h)
	n, err := length16(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, u64(1 + 2 + 1 + 1 + 1 + 1 + 1)) // a, 😀(2), é, U+0301, こ, LF, z
	// An interior surrogate floors down to the start of the pair.
	str, actual, e2 := substring(&h, Range16{2, 0})
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, str, "")
	testing.expect_value(t, actual, Range16{1, 0})
	str, actual, _ = substring(&h, Range16{1, 2})
	testing.expect_value(t, str, "😀")
	testing.expect_value(t, actual, Range16{1, 2})
	// A combining mark is separately addressable.
	str, _, _ = substring(&h, Range16{4, 1})
	testing.expect_value(t, str, "́")
	// Oversized ranges clamp to the end.
	str, actual, _ = substring(&h, Range16{7, 100})
	testing.expect_value(t, str, "z")
	testing.expect_value(t, actual, Range16{7, 1})
}

@(test)
utf16_rejects_not_found_and_overflow :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abc")
	defer host_destroy(&h)
	_, _, err := substring(&h, Range16{NS_NOT_FOUND, 0})
	testing.expect_value(t, err, Error.Invalid_Data)
	_, _, err = substring(&h, Range16{max(u64), 1})
	testing.expect_value(t, err, Error.Overflow)
	_, _, err = substring(&h, Range16{1, max(u64)})
	testing.expect_value(t, err, Error.Overflow)
}

@(test)
reversed_platform_selection :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "こんにちは")
	defer host_destroy(&h)
	r := set_selection16(&h, Range16{1, 2}, true)
	testing.expect(t, r.selection_changed)
	s, _ := snapshot(&h)
	testing.expect_value(t, s.selection.anchor, uint(9))
	testing.expect_value(t, s.selection.head, uint(3))
	picked, _ := selected_text(&h)
	testing.expect_value(t, picked, "んに")
	sel16, _ := selection16(&h)
	testing.expect_value(t, sel16, Range16{1, 2})
}

@(test)
copy_sends_exact_bytes_once :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "héllo")
	defer host_destroy(&h)
	r := dispatch(&h, Key_Input{rune = 'c', cmd = true})
	testing.expect(t, !r.copied) // empty selection
	testing.expect_value(t, rec.calls, 0)
	testing.expect(t, dispatch(&h, Key_Input{rune = 'a', cmd = true}).selection_changed)
	r = dispatch(&h, Key_Input{rune = 'c', cmd = true})
	testing.expect(t, r.copied)
	testing.expect_value(t, rec.calls, 1)
	testing.expect_value(t, recorded(&rec), "héllo")
	// Sink failure reports Copy_Failed without Copied.
	rec.fail = true
	r = dispatch(&h, Key_Input{rune = 'c', cmd = true})
	testing.expect_value(t, r.err, Error.Copy_Failed)
	testing.expect(t, !r.copied)
}

@(test)
shifted_command_shortcuts_preserve_read_only_text :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "héllo")
	defer host_destroy(&h)
	testing.expect(t, press(&h, 'A', true, true).selection_changed)
	testing.expect(t, press(&h, 'C', true, true).copied)
	testing.expect_value(t, rec.calls, 1)
	testing.expect_value(t, recorded(&rec), "héllo")
	for r in ([3]rune{'X', 'V', 'Z'}) {
		result := press(&h, r, true, true)
		testing.expect_value(t, result.err, Error.Read_Only)
		testing.expect(t, result.consumed && result.read_only)
	}
	text, ok := selected_text(&h)
	testing.expect(t, ok)
	testing.expect_value(t, text, "héllo")
	testing.expect_value(t, rec.calls, 1)
}

@(test)
units_at_handles_unavailable_index :: proc(t: ^testing.T) {
	testing.expect_value(t, units_at({}, 0), u64(0))
	bytes := [1]uint{0}
	testing.expect_value(t, units_at(Index16{bytes = bytes[:]}, 1), u64(0))
}

@(test)
normalize16_rejects_incomplete_index :: proc(t: ^testing.T) {
	units := [2]u64{0, 1}
	bytes := [1]uint{0}
	_, err := normalize16(Index16{units = units[:]}, Range16{0, 1})
	testing.expect_value(t, err, Error.Unavailable)
	_, err = normalize16(Index16{units = units[:], bytes = bytes[:]}, Range16{0, 1})
	testing.expect_value(t, err, Error.Unavailable)
}

@(test)
copy_sink_reentry_is_busy :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abc")
	defer host_destroy(&h)
	rec.host = &h
	id := lifetime(&h)
	testing.expect(t, id != 0)
	dispatch(&h, Key_Input{rune = 'a', cmd = true})
	dispatch(&h, Key_Input{rune = 'c', cmd = true})
	testing.expect_value(t, rec.reentry, Error.Busy)
	testing.expect(t, !rec.query_available)
	testing.expect_value(t, lifetime(&h), id)
	_, available := text(&h)
	testing.expect(t, available)
}

@(test)
copy_sink_failure_releases_read_guard :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abc")
	defer host_destroy(&h)
	rec.host = &h
	rec.fail = true
	dispatch(&h, Key_Input{rune = 'a', cmd = true})
	before, before_ok := snapshot(&h)
	testing.expect(t, before_ok)
	r := dispatch(&h, Key_Input{rune = 'c', cmd = true})
	testing.expect_value(t, r.err, Error.Copy_Failed)
	testing.expect(t, !r.copied && !rec.query_available)
	testing.expect_value(t, rec.reentry, Error.Busy)
	testing.expect_value(t, rec.calls, 1)
	after, snapshot_ok := snapshot(&h)
	body, text_ok := text(&h)
	selection, selection_ok := selected_text(&h)
	testing.expect(t, snapshot_ok && text_ok && selection_ok)
	testing.expect_value(t, after.selection, before.selection)
	testing.expect_value(t, after.source_epoch, before.source_epoch)
	testing.expect_value(t, body, "abc")
	testing.expect_value(t, selection, "abc")
	rec.fail = false
	r = dispatch(&h, Key_Input{rune = 'c', cmd = true})
	testing.expect(t, r.copied && r.err == Error.None)
	testing.expect_value(t, rec.calls, 2)
	testing.expect_value(t, recorded(&rec), "abc")
}

@(test)
edits_are_rejected_without_change :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abc def")
	defer host_destroy(&h)
	before, _ := snapshot(&h)
	for kind in Edit_Kind {
		r := dispatch(&h, kind)
		testing.expect_value(t, r.err, Error.Read_Only)
		testing.expect(t, r.consumed && r.read_only)
	}
	for k in "iaAoOrRxXpPuDCJ:~sS" {
		r := press(&h, k)
		testing.expect_value(t, r.err, Error.Read_Only)
	}
	for k in "xvz" {
		testing.expect_value(t, press(&h, k, cmd = true).err, Error.Read_Only)
	}
	after, _ := snapshot(&h)
	body, _ := text(&h)
	testing.expect_value(t, body, "abc def")
	testing.expect_value(t, after.selection, before.selection)
	testing.expect_value(t, after.generation, before.generation)
	testing.expect_value(t, rec.calls, 0)
}

@(test)
pending_operators_swallow_motions :: proc(t: ^testing.T) {
	// d2w, dgg, 2dd, c$, yw and d Escape leave the head unchanged.
	cases := [?]string{"d2w", "dgg", "2dd", "c$", "yw", "d\x1b"}
	for c in cases {
		h: Host
		rec: Recorder
		open(t, &h, &rec, "one two three")
		for k in c {
			if k == 0x1b {
				dispatch(&h, Key_Input{special = .Escape})
			} else {
				press(&h, k)
			}
		}
		testing.expect_value(t, head_of(&h), uint(0))
		s, _ := snapshot(&h)
		testing.expect_value(t, s.vim, Vim_State{})
		host_destroy(&h)
	}
}

@(test)
vim_motions_with_counts :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "ab cd\nef")
	defer host_destroy(&h)
	press(&h, 'l')
	testing.expect_value(t, head_of(&h), uint(1))
	press(&h, '2')
	press(&h, 'l')
	testing.expect_value(t, head_of(&h), uint(3))
	press(&h, '$')
	testing.expect_value(t, head_of(&h), uint(5)) // before LF
	press(&h, '0')
	testing.expect_value(t, head_of(&h), uint(0))
	press(&h, 'w')
	testing.expect_value(t, head_of(&h), uint(3))
	press(&h, 'e')
	testing.expect_value(t, head_of(&h), uint(4))
	press(&h, 'b')
	testing.expect_value(t, head_of(&h), uint(3))
	press(&h, 'G')
	testing.expect_value(t, head_of(&h), uint(8))
	press(&h, 'g')
	press(&h, 'g')
	testing.expect_value(t, head_of(&h), uint(0))
	// j and k need published visual rows.
	r := press(&h, 'j')
	testing.expect_value(t, r.err, Error.Needs_Layout)
}

@(test)
visual_mode_extends_and_exits :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abcdef")
	defer host_destroy(&h)
	press(&h, 'l')
	press(&h, 'v')
	press(&h, 'l')
	press(&h, 'l')
	s, _ := snapshot(&h)
	testing.expect_value(t, s.selection, dv_sel(1, 3))
	testing.expect_value(t, s.mode, Mode.Visual)
	press(&h, 'v')
	s, _ = snapshot(&h)
	testing.expect_value(t, s.selection, dv_sel(3, 3))
	testing.expect_value(t, s.mode, Mode.Normal)
	// Escape exits Visual preserving the selection.
	press(&h, 'v')
	press(&h, 'h')
	dispatch(&h, Key_Input{special = .Escape})
	s, _ = snapshot(&h)
	testing.expect_value(t, s.mode, Mode.Normal)
	testing.expect_value(t, s.selection, dv_sel(3, 2))
}

@(test)
vim_off_denies_printables_but_keeps_shortcuts :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "abc", vim_off = true)
	defer host_destroy(&h)
	testing.expect_value(t, press(&h, 'l').err, Error.Read_Only)
	testing.expect_value(t, head_of(&h), uint(0))
	r := dispatch(&h, Key_Input{special = .Right})
	testing.expect(t, r.selection_changed)
	testing.expect_value(t, head_of(&h), uint(1))
}

@(test)
arrow_keys_collapse_and_extend :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "あいう")
	defer host_destroy(&h)
	dispatch(&h, Key_Input{special = .Right, shift = true})
	dispatch(&h, Key_Input{special = .Right, shift = true})
	s, _ := snapshot(&h)
	testing.expect_value(t, s.selection, dv_sel(0, 6))
	dispatch(&h, Key_Input{special = .Left}) // collapses to the minimum
	testing.expect_value(t, head_of(&h), uint(0))
	dispatch(&h, Key_Input{special = .Down, cmd = true})
	testing.expect_value(t, head_of(&h), uint(9))
	r := dispatch(&h, Key_Input{special = .Up})
	testing.expect_value(t, r.err, Error.Needs_Layout)
}

@(test)
focus_gates_keys_and_blur_cancels :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	testing.expect_value(t, host_init(&h, Config{sink = {&rec, record}}), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect(t, !press(&h, 'l').consumed) // unfocused
	dispatch(&h, Focus(true))
	press(&h, 'l')
	press(&h, 'd')
	dispatch(&h, Focus(false))
	s, _ := snapshot(&h)
	testing.expect_value(t, s.vim, Vim_State{})
	testing.expect(t, !s.focused)
	testing.expect_value(t, s.selection, dv_sel(1, 1))
}

@(test)
refresh_rules_and_epochs :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	testing.expect_value(t, host_init(&h, Config{sink = {&rec, record}}), Error.None)
	defer host_destroy(&h)
	a := [1]stream.Entry_View{{id = 1, role = .User, content = "one"}}
	testing.expect_value(t, bind(&h, a[:]).err, Error.None)
	s0, _ := snapshot(&h)
	testing.expect_value(t, refresh_stream(&h, nil, 1).err, Error.Wrong_Source)
	b := [2]stream.Entry_View{{id = 1, role = .User, content = "one"}, {id = 2, role = .Assistant, content = "two"}}
	r := refresh_entries(&h, b[:], 1)
	testing.expect_value(t, r.err, Error.None)
	s1, _ := snapshot(&h)
	testing.expect_value(t, s1.source_epoch, s0.source_epoch+1)
	// Equal version is a no-op, lower is obsolete.
	testing.expect_value(t, refresh_entries(&h, b[:], 1).err, Error.None)
	s2, _ := snapshot(&h)
	testing.expect_value(t, s2.source_epoch, s1.source_epoch)
	testing.expect_value(t, refresh_entries(&h, a[:], 0).err, Error.Obsolete)
	body, _ := text(&h)
	testing.expect_value(t, body, "one\ntwo")
}

@(test)
lifetimes_are_never_reused :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	first := lifetime(&h)
	testing.expect(t, first != 0)
	testing.expect_value(t, host_init(&h), Error.Invalid_Config) // live reinit
	host_destroy(&h)
	host_destroy(&h) // harmless
	testing.expect_value(t, host_init(&h), Error.None)
	testing.expect(t, lifetime(&h) > first)
	host_destroy(&h)
	r := dispatch(&h, Focus(true))
	testing.expect_value(t, r.err, Error.Uninitialized)
}

@(test)
choose_stop_prefers_distance_then_byte_then_primary :: proc(t: ^testing.T) {
	stops := [?]Stop{{byte = 3, x = 10, secondary = true}, {byte = 3, x = 10}, {byte = 2, x = 12}, {byte = 9, x = 30}}
	i, ok := choose_stop(stops[:], 10.4)
	testing.expect(t, ok)
	testing.expect_value(t, i, 1) // primary before secondary at equal byte and distance
	i, _ = choose_stop(stops[:], 11) // 10 and 12 are equidistant: lower byte wins
	testing.expect_value(t, i, 2)
	i, _ = choose_stop(stops[:], 100)
	testing.expect_value(t, i, 3)
	_, ok = choose_stop(stops[:], 1e300)
	testing.expect(t, !ok)
	_, ok = choose_stop(nil, 1)
	testing.expect(t, !ok)
}

@(test)
row_window_and_intersection :: proc(t: ^testing.T) {
	bands := [?]Band{{0, 10}, {10, 10}, {20, 10}, {30, 10}}
	f, l := row_window(bands[:], 5, 25)
	testing.expect_value(t, f, 0)
	testing.expect_value(t, l, 3)
	f, l = row_window(bands[:], 10, 20) // touching edges are excluded
	testing.expect_value(t, f, 1)
	testing.expect_value(t, l, 2)
	f, l = row_window(bands[:], 20, 20)
	testing.expect_value(t, l-f, 0)
	_, ok := visible_intersection(Box{0, 0, 10, 10}, Box{10, 0, 20, 10})
	testing.expect(t, !ok)
	b, ok2 := visible_intersection(Box{0, 0, 10, 10}, Box{5, 5, 20, 20})
	testing.expect(t, ok2)
	testing.expect_value(t, b, Box{5, 5, 10, 10})
}

@(test)
admission_rejects_every_stale_field :: proc(t: ^testing.T) {
	cur := Identity{1, 2, 3, 4, 5, 6}
	testing.expect(t, admit(cur, cur, 6, false))
	testing.expect(t, !admit(cur, cur, 7, false)) // superseded ticket
	testing.expect(t, !admit(cur, cur, 6, true)) // duplicate
	for i in 0 ..< 6 {
		c := cur
		switch i {
		case 0: c.lifetime += 1
		case 1: c.source_epoch += 1
		case 2: c.generation += 1
		case 3: c.geometry += 1
		case 4: c.text_revision += 1
		case 5: c.serial += 1
		}
		testing.expect(t, !admit(cur, c, 6, false))
	}
}

@(test)
slot_fit_never_enlarges :: proc(t: ^testing.T) {
	w, h, ok := fit_slot(400, 200, 100, true)
	testing.expect(t, ok)
	testing.expect_value(t, [2]i64{w, h}, [2]i64{100, 50})
	w, h, _ = fit_slot(40, 20, 100, true)
	testing.expect_value(t, [2]i64{w, h}, [2]i64{40, 20})
	w, h, _ = fit_slot(400, 200, 100, false)
	testing.expect_value(t, [2]i64{w, h}, [2]i64{400, 200})
	w, h, _ = fit_slot(1000, 1, 1, true)
	testing.expect_value(t, [2]i64{w, h}, [2]i64{1, 1})
	_, _, ok = fit_slot(0, 5, 5, true)
	testing.expect(t, !ok)
}

// Lifetime exhaustion is permanent; a failed mint must never wrap to a reused ID.
@(test)
lifetime_counter_saturates_without_reuse :: proc(t: ^testing.T) {
	counter := max(u64) - 1
	id, ok := next_lifetime(&counter)
	testing.expect(t, ok)
	testing.expect_value(t, id, max(u64))
	for _ in 0 ..< 2 {
		id, ok = next_lifetime(&counter)
		testing.expect(t, !ok)
		testing.expect_value(t, id, u64(0))
		testing.expect_value(t, counter, max(u64))
	}
}

// UTF-16 queries must preserve separators, including an empty final line.
@(test)
empty_and_separator_text_round_trips :: proc(t: ^testing.T) {
	for body in ([4]string{"", "\n", "a\n", "a\r\nb\n"}) {
		h: Host
		rec: Recorder
		open(t, &h, &rec, body)
		n, err := length16(&h)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, n, u64(len(body))) // all cases are ASCII
		got, actual, sub_err := substring(&h, Range16{0, n})
		testing.expect_value(t, sub_err, Error.None)
		testing.expect_value(t, got, body)
		testing.expect_value(t, actual, Range16{0, n})
		end, end_range, end_err := substring(&h, Range16{n, 0})
		testing.expect_value(t, end_err, Error.None)
		testing.expect_value(t, end, "")
		testing.expect_value(t, end_range, Range16{n, 0})
		host_destroy(&h)
	}
}

@(test)
search_preserves_selection_and_retires_only_changed_query :: proc(t: ^testing.T) {
	h: Host
	rec: Recorder
	open(t, &h, &rec, "ab\ncd ab\ncd")
	defer host_destroy(&h)
	testing.expect_value(t, set_selection16(&h, {1, 3}, true).err, Error.None)
	before, _ := snapshot(&h)
	ticket, e := row_ticket(&h)
	testing.expect_value(t, e, Error.None)
	count, result := search(&h, "b\nc")
	testing.expect_value(t, result.err, Error.None)
	testing.expect(t, result.redraw)
	testing.expect_value(t, count, uint(2))
	after, _ := snapshot(&h)
	testing.expect_value(t, after.selection, before.selection)
	testing.expect_value(t, install_rows_ticketed(&h, ticket, nil), Error.Obsolete)
	current, _ := row_ticket(&h)
	count, result = search(&h, "b\nc")
	testing.expect_value(t, result.err, Error.None)
	testing.expect(t, !result.redraw)
	testing.expect_value(t, count, uint(2))
	again, _ := row_ticket(&h)
	testing.expect_value(t, again, current)
	count, result = search(&h, "")
	testing.expect_value(t, result.err, Error.None)
	testing.expect_value(t, count, uint(0))
	testing.expect(t, result.redraw)
}

@(test)
line_queries_follow_the_committed_source :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	_, available := line_count(&h)
	testing.expect(t, !available)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "a\nb\n"}).err, Error.None)
	count, ok := line_count(&h)
	testing.expect(t, ok)
	testing.expect_value(t, count, uint(3))
	first, found := line(&h, 0)
	testing.expect(t, found)
	testing.expect_value(t, first.range.from, uint(0))
	testing.expect_value(t, first.range.to, uint(1))
	last, found_last := line(&h, 2)
	testing.expect(t, found_last)
	testing.expect_value(t, last.range.from, uint(4))
	testing.expect_value(t, last.range.to, uint(4))
	_, missing := line(&h, 3)
	testing.expect(t, !missing)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "xy"}).err, Error.None)
	count, ok = line_count(&h)
	testing.expect(t, ok)
	testing.expect_value(t, count, uint(1))
	_, missing = line(&h, 2)
	testing.expect(t, !missing)
}

@(test)
rich_spans_and_blocks_are_validated_on_bind :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "ab\ncd￼"}).err, Error.None)
	before, _ := text(&h)
	make_store :: proc(spans: []rich.Rich_Span, blocks: []rich.Block_Entry) -> rich.Rich_Store {
		s: rich.Rich_Store
		rich.store_init(&s)
		for sp in spans { append(&s.spans, sp) }
		for b in blocks { append(&s.blocks, b) }
		return s
	}
	good_span := rich.Rich_Span{from = 0, to = 2, font_size = {true, 12}, color = {true, {0, 1, 0, 1}}}
	good_block := rich.Block_Entry{line = 1, layout = {align = .Center, indent = 1}}
	bad_spans := [][]rich.Rich_Span{
		{{from = 2, to = 2}},
		{{from = 0, to = 99}},
		{{from = 0, to = 2, font_size = {true, 0}}},
		{{from = 0, to = 2, font_size = {true, -1}}},
		{{from = 0, to = 2, color = {true, {0, transmute(f32)u32(0x7FC00000), 0, 1}}}},
	}
	bad_blocks := [][]rich.Block_Entry{
		{{line = 1, layout = {}}, {line = 0, layout = {}}},
		{{line = 9, layout = {}}},
		{{line = 0, layout = {indent = transmute(f32)u32(0x7FC00000)}}},
	}
	for spans in bad_spans {
		st := make_store(spans, nil)
		r := bind(&h, dv.Rich_Source{text = "ab\ncd￼", store = &st})
		rich.store_destroy(&st)
		testing.expect_value(t, r.err, Error.Invalid_Data)
	}
	for blocks in bad_blocks {
		st := make_store(nil, blocks)
		r := bind(&h, dv.Rich_Source{text = "ab\ncd￼", store = &st})
		rich.store_destroy(&st)
		testing.expect_value(t, r.err, Error.Invalid_Data)
	}
	after, _ := text(&h)
	testing.expect_value(t, after, before)
	// Valid spans/blocks bind and are exposed through the clone.
	st := make_store([]rich.Rich_Span{good_span}, []rich.Block_Entry{good_block})
	defer rich.store_destroy(&st)
	testing.expect_value(t, bind(&h, dv.Rich_Source{text = "ab\ncd￼", store = &st}).err, Error.None)
	spans, sok := rich_spans(&h)
	testing.expect(t, sok && len(spans) == 1 && spans[0].from == 0 && spans[0].to == 2)
	blocks, bok := rich_blocks(&h)
	testing.expect(t, bok && len(blocks) == 1 && blocks[0].line == 1)
}
