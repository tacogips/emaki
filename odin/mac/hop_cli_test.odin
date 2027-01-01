#+build darwin
#+test
package main

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
@(require) import "../editor" // used by the smoke-enabled tests

// The title keeps file identity and feedback when the Hop prompt is added: the file name
// alone absorbs a long title and no scalar is split.
@(test)
test_title_reserves_space_for_the_hop_segment :: proc(t: ^testing.T) {
	h, h_err := new(Host)
	if !testing.expect(t, h_err == nil && h != nil, "setup: host allocation") {return}
	defer free(h)
	// A 3-byte-scalar name far longer than the title buffer, a dirty marker, a modal
	// segment and host feedback, with the Hop prompt in front.
	h.path = strings.repeat("猫", 150, context.temp_allocator)
	h.dirty = true
	h.hop_seg_len = copy(h.hop_seg[:], "Hop · type a character")
	h.vim_seg_len = copy(h.vim_seg[:], "-- NORMAL --")
	h.status_len = copy(h.status[:], "read-only")
	title := compose_title(h)
	testing.expect(t, len(title) <= len(h.title), "fits the title buffer")
	testing.expect(t, utf8.valid_string(title), "valid UTF-8 after truncation")
	testing.expect(t, strings.has_prefix(title, "Emaki — Hop · type a character — "), "the prompt leads")
	testing.expect(t, strings.has_suffix(title, " • — -- NORMAL -- — read-only"),"dirty marker, modal segment and feedback survive")
	testing.expect(t, strings.contains(title, "猫"), "the name is truncated, not dropped")

	// Without the prompt the title is exactly the previous format.
	h.hop_seg_len = 0
	h.path = "notes.txt"
	h.dirty = false
	h.vim_seg_len = 0
	h.status_len = 0
	testing.expect_value(t, compose_title(h), "Emaki — notes.txt")
	h.status_len = copy(h.status[:], "saved")
	testing.expect_value(t, compose_title(h), "Emaki — notes.txt — saved")
	h.path = ""
}

when EMAKI_SMOKE {
	@(test)
	test_cli_smoke_hop_is_standalone_and_distinct :: proc(t: ^testing.T) {
		c := parse_cli([]string{"emaki", "--smoke-hop"})
		testing.expect(t, c.ok && c.smoke_hop && c.mode == .Smoke && !c.vim && !c.smoke_vim && c.path == "", "--smoke-hop")
		// The existing forms are untouched.
		c = parse_cli([]string{"emaki", "--smoke"})
		testing.expect(t, c.ok && !c.smoke_hop && c.mode == .Smoke, "--smoke")
		c = parse_cli([]string{"emaki", "--smoke-vim"})
		testing.expect(t, c.ok && !c.smoke_hop && c.smoke_vim && c.vim, "--smoke-vim")
		c = parse_cli([]string{"emaki", "--vim", "notes.txt"})
		testing.expect(t, c.ok && !c.smoke_hop && c.vim, "--vim PATH")
		// A literal path after -- keeps the name.
		c = parse_cli([]string{"emaki", "--", "--smoke-hop"})
		testing.expect(t, c.ok && !c.smoke_hop && c.mode == .Edit && c.path == "--smoke-hop", "literal -- --smoke-hop")
	}

	@(test)
	test_cli_smoke_hop_rejections_before_io :: proc(t: ^testing.T) {
		cases := [][]string {
			{"emaki", "--smoke-hop", "file"},
			{"emaki", "file", "--smoke-hop"},
			{"emaki", "--smoke-hop", "--smoke"},
			{"emaki", "--smoke", "--smoke-hop"},
			{"emaki", "--smoke-hop", "--smoke-vim"},
			{"emaki", "--smoke-vim", "--smoke-hop"},
			{"emaki", "--vim", "--smoke-hop"},
			{"emaki", "--smoke-hop", "--vim"},
			{"emaki", "--smoke-hop", "--smoke-hop"},
			{"emaki", "--smoke-hop", "--"},
			{"emaki", "--smoke-hop=1"},
			{"emaki", "--SMOKE-HOP"},
		}
		for args in cases {
			c := parse_cli(args)
			testing.expectf(t, !c.ok && c.msg != "", "%v must be rejected", args)
			testing.expectf(t, !c.smoke_hop && !c.vim && !c.smoke_vim && c.path == "", "%v must carry nothing", args)
		}
	}

	@(test)
	test_hop_smoke_fixture_has_many_words_and_a_row_unique_char :: proc(t: ^testing.T) {
		f, made := hop_smoke_fixture()
		testing.expect(t, made)
		defer delete(f)
		rows := strings.count(f, "\n")
		testing.expect_value(t, rows, HOP_SMOKE_LINES)
		testing.expect(t, utf8.valid_string(f), "valid UTF-8")
		// Every row has exactly one x (the immediate row-only jump) and several o.
		testing.expect_value(t, strings.count(HOP_SMOKE_ROW, "x"), 1)
		testing.expect(t, strings.count(HOP_SMOKE_ROW, "o") > 1, "several o")
		// The word count exceeds one label digit so the first key narrows.
		words := len(strings.fields(f, context.temp_allocator))
		testing.expect(t, words > 26 * 8, "enough words in any viewport for two label digits")
		e: editor.Engine
		testing.expect_value(t, editor.engine_init(&e, f, editor.config_default()), editor.Error.None)
		editor.engine_destroy(&e)
	}

	@(test)
	test_hop_smoke_replays_only_one_interrupted_chord :: proc(t: ^testing.T) {
		for step, i in ([]Hop_Step{.Word_Open, .Word_Narrow, .Line_Open, .Char_Prompt, .Char_Query,
		                            .Row_Prompt, .Pointer_Open, .Wheel_Open, .Resize_Open}) {
			previous := [9]Hop_Step{.Start, .Start, .Word_Jump, .Line_Escape, .Line_Escape,
			                         .Char_Escape, .Row_Jump, .Pointer_Done, .Wheel_Done}
			v := Hop_Smoke{step = step, want = {phase = .Choosing, live = 2}}
			hop_smoke_interrupted(&v, {})
			hop_smoke_interrupted(&v, {phase = .Choosing, live = 1})
			testing.expect(t, !v.placement_cancel)
			hop_smoke_interrupted(&v, v.want)
			testing.expect(t, v.placement_cancel)
			testing.expect(t, hop_smoke_resume(&v))
			testing.expect_value(t, v.step, previous[i])
			v.step = step
			hop_smoke_interrupted(&v, v.want)
			testing.expect(t, !v.placement_cancel && v.placement_replays == 1)
		}
		v := Hop_Smoke{step = .Resize_Settle, want = {phase = .Choosing}}
		hop_smoke_interrupted(&v, v.want)
		testing.expect(t, !v.placement_cancel)
	}

	@(test)
	test_hop_smoke_resize_requires_fresh_completion :: proc(t: ^testing.T) {
		h: Host
		h.view.committed = true
		h.frames_encoded = 5
		h.smoke.base_enc = 4
		testing.expect(t, smoke_ready(&h))
		hop_smoke_resize(&h)
		testing.expect(t, !smoke_ready(&h))
		h.frames_encoded += 1
		h.pending_frames = 1
		testing.expect(t, !smoke_ready(&h))
		h.pending_frames = 0
		testing.expect(t, smoke_ready(&h))
		hop_smoke_resize(&h)
		testing.expect(t, !smoke_ready(&h))
		v := Hop_Smoke{step = .Resize_Settle, placement_cancel = true}
		testing.expect(t, !hop_smoke_resume(&v))
		testing.expect_value(t, v.placement_replays, 0)
	}
}
