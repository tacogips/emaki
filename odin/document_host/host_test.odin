#+test
package document_host

import "core:testing"

import "../document"
import dv "../document_view"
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
}

record :: proc(user: rawptr, text: string) -> bool {
	r := (^Recorder)(user)
	r.calls += 1
	r.n = copy(r.last[:], text)
	if r.host != nil {
		r.reentry = dispatch(r.host, Focus(true)).err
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

head_of :: proc(h: ^Host) -> uint {
	s, _ := snapshot(h)
	return s.selection.head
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
	dispatch(&h, Key_Input{rune = 'a', cmd = true})
	dispatch(&h, Key_Input{rune = 'c', cmd = true})
	testing.expect_value(t, rec.reentry, Error.Busy)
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
