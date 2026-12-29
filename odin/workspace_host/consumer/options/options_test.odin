#+test
package workspace_options

import "core:testing"
import "core:fmt"
import "core:os"

@(test)
parse_workspace :: proc(t: ^testing.T) {
	defaults, valid := parse(nil)
	testing.expect(t, valid && defaults.mode == .Interactive && !defaults.vim && defaults.path == "")
	args, ok := parse([]string{"--focus", "Canvas", "--vim", "--offscreen", "--", "-日本.md"})
	testing.expect(t, ok && args.focus == "Draw" && args.mode == .Offscreen && args.path == "-日本.md")
	for bad in ([][]string{
		{"--smoke", "--offscreen"}, {"--smoke", "--smoke"}, {"--invalid"}, {"--focus"},
		{"--focus", "--vim"}, {"--focus", "Code", "--focus", "Draw"}, {"a","b"},
		{"--vim", "--vim"}, {"--"}, {"--", "a", "b"}, {""},
	}) {
		_, accepted := parse(bad)
		testing.expect(t, !accepted)
	}
}

@(test)
bounded_file :: proc(t: ^testing.T) {
	dir, err := os.make_directory_temp("", "workspace-options-*", context.allocator)
	if !testing.expect(t, err == nil) {return}
	defer delete(dir)
	defer os.remove(dir)
	path := fmt.aprintf("%s/本文.rs", dir)
	defer delete(path)
	scratch := make([]u8, MAX_BYTES+1)
	defer delete(scratch)
	_, missing := read_source(path, scratch)
	testing.expect_value(t, missing, Read_Error.Read)
	defer os.remove(path)
	for size in ([4]int{0, 1, MAX_BYTES, MAX_BYTES+1}) {
		scratch[0] = 255 if size == 1 else 'A'
		if !testing.expect(t, os.write_entire_file(path, scratch[:size]) == nil) {return}
		scratch[0] = 0
		text, code := read_source(path, scratch)
		switch size {
		case 1: testing.expect_value(t, code, Read_Error.Encoding)
		case MAX_BYTES+1: testing.expect_value(t, code, Read_Error.Too_Large)
		case:
			testing.expect_value(t, code, Read_Error.None)
			testing.expect(t, len(text) == size && (size == 0 || text[0] == 'A'))
		}
	}
}

// A too-small caller buffer is rejected before opening even a missing path.
@(test)
source_buffer_precedes_io :: proc(t: ^testing.T) {
	text, err := read_source("/nonexistent/workspace-host-source", nil)
	testing.expect_value(t, err, Read_Error.Buffer)
	testing.expect_value(t, text, "")
}

@(test)
video_option :: proc(t: ^testing.T) {
	for args in ([][]string{
		{"--video", "/a/clip.mov", "--focus", "Rich", "n.odin"},
		{"n.odin", "--offscreen", "--video", "/a/CLIP.MP4"},
		{"--video", "/a/b.Mov", "--offscreen", "--focus", "Code"},
		{"--focus", "Reader", "--video", "/a/clip.mov"},
		{"--video", "/a/clip.mov", "--", "-notes.md"},
		{"--video", "/a.mov", "--offscreen", "--focus", "Reader"},
		{"--focus", "Catalog", "--offscreen", "--video", "/a.mov"},
	}) {
		opts, ok := parse(args)
		testing.expect(t, ok && movie_path(opts.video))
	}
	long := make([]u8, 4097)
	defer delete(long)
	for &c in long {c = 'a'}
	long[0] = '/'
	copy(long[4093:], ".mov")
	_, too_long := parse([]string{"--video", string(long)})
	testing.expect(t, !too_long)
	copy(long[4092:], ".mov")
	at_limit, fits := parse([]string{"--video", string(long[:4096])})
	testing.expect(t, fits && len(at_limit.video) == 4096)
	for bad in ([][]string{
		{"--video"}, {"--video", ""}, {"--video", "--vim"}, {"--video", "-x.mov"},
		{"--video", "/a.mov", "--video", "/b.mov"}, {"--video", "//h/a.mov"},
		{"--video", "file:///a.mov"}, {"--video", "/a.m3u8"}, {"--video", "/a.avi"},
		{"--video", "/a\x00.mov"}, {"--video", "/a\xff.mov"}, {"--video", "/mov"},
		{"--video", "/a.mov", "--smoke"}, {"--smoke", "--video", "/a.mov"},
		{"--video", "/a.mov", "--offscreen", "--focus", "Reader", "--smoke"},
		{"--smoke", "--video", "/a.mov", "--focus", "Catalog", "--offscreen"},
	}) {
		_, accepted := parse(bad)
		testing.expect(t, !accepted)
	}
	literal, ok := parse([]string{"--", "--video"})
	testing.expect(t, ok && literal.path == "--video" && literal.video == "")
}

// A relative movie name stays a usage error. --images is covered by
// images_switch below.
@(test)
unported_switches_are_usage_errors :: proc(t: ^testing.T) {
	for bad in ([][]string{
		{"--version"}, {"-h"},
		{"--focus=Draw"}, {"--smoke", "--focus"}, {"--offscreen", "--offscreen"},
	}) {
		_, accepted := parse(bad)
		testing.expect(t, !accepted)
	}
	// After the literal marker the same text is a path, not a switch.
	opts, ok := parse([]string{"--focus", "Code", "--", "--images"})
	testing.expect(t, ok && opts.path == "--images" && opts.focus == "Code")
}

// One borrowed scans directory. Switch-like values, duplicates and empty or missing
// values are usage errors, and the switch never reinterprets a positional path.
@(test)
images_switch :: proc(t: ^testing.T) {
	opts, ok := parse([]string{"--images", "scans dir", "--focus", "Scans", "main.rs"})
	testing.expect(t, ok && opts.images == "scans dir" && opts.focus == "Scans" && opts.path == "main.rs")
	plain, plain_ok := parse([]string{"scans"})
	testing.expect(t, plain_ok && plain.images == "" && plain.path == "scans")
	literal, literal_ok := parse([]string{"--images", "a", "--", "--images"})
	testing.expect(t, literal_ok && literal.images == "a" && literal.path == "--images")
	// Video and scans are independent, in either order.
	for args in ([][]string{
		{"--video", "/a.mov", "--images", "a", "--offscreen"},
		{"--offscreen", "--images", "a", "--video", "/a.mov"},
	}) {
		both, both_ok := parse(args)
		testing.expect(t, both_ok && both.video == "/a.mov" && both.images == "a" && both.mode == .Offscreen)
	}
	for bad in ([][]string{
		{"--images"}, {"--images", ""}, {"--images", "--vim"}, {"--images", "a", "--images", "b"},
		{"--images", "-a"}, {"--images=a"}, {"--images", "a", "--video", "/a.mov", "--smoke"},
	}) {
		_, accepted := parse(bad)
		testing.expect(t, !accepted)
	}
	_, invalid := parse([]string{"--images", "\xff"})
	testing.expect(t, !invalid)
}

// Each mode choice stands alone and leaves the path and the Vim default alone.
@(test)
mode_and_focus_choices :: proc(t: ^testing.T) {
	smoke, smoke_ok := parse([]string{"--smoke", "main.rs"})
	testing.expect(t, smoke_ok && smoke.mode == .Smoke && smoke.path == "main.rs" && !smoke.vim && smoke.focus == "")
	off, off_ok := parse([]string{"--offscreen"})
	testing.expect(t, off_ok && off.mode == .Offscreen && off.path == "" && !off.vim)
	// Titles pass through byte for byte. Only the exact historical Canvas is
	// renamed, so the caller's case-sensitive lookup decides the rest.
	lower, lower_ok := parse([]string{"--focus", "diagram"})
	testing.expect(t, lower_ok && lower.focus == "diagram")
	canvas, canvas_ok := parse([]string{"--focus", "canvas"})
	testing.expect(t, canvas_ok && canvas.focus == "Draw")
}

// Vim starts off, as in the Rust app, and only --vim turns it on.
@(test)
vim_is_off_by_default :: proc(t: ^testing.T) {
	for args in ([][]string{{}, {"main.rs"}, {"--offscreen"}, {"--smoke", "--focus", "Code"}}) {
		opts, ok := parse(args)
		testing.expect(t, ok && !opts.vim)
	}
	on, ok := parse([]string{"--vim", "main.rs"})
	testing.expect(t, ok && on.vim && on.path == "main.rs")
	_, twice := parse([]string{"--vim", "--vim"})
	testing.expect(t, !twice)
}

// Soft wrap is off unless --wrap is given, once.
@(test)
wrap_switch :: proc(t: ^testing.T) {
	plain, plain_ok := parse([]string{"main.rs"})
	testing.expect(t, plain_ok && !plain.wrap)
	on, ok := parse([]string{"--wrap", "main.rs"})
	testing.expect(t, ok && on.wrap && on.path == "main.rs")
	_, twice := parse([]string{"--wrap", "--wrap"})
	testing.expect(t, !twice)
	literal, literal_ok := parse([]string{"--", "--wrap"})
	testing.expect(t, literal_ok && !literal.wrap && literal.path == "--wrap")
}

// A relative movie path is taken as written; schemes, other containers and hosts stay refused.
@(test)
relative_video :: proc(t: ^testing.T) {
	for path in ([]string{"a.mov", "clips/b.MP4", "./c.mov", "../d.mp4"}) {
		opts, ok := parse([]string{"--video", path})
		testing.expectf(t, ok && opts.video == path, "%q", path)
	}
	for path in ([]string{"", "-a.mov", "http://h/a.mov", "file:a.mov://x.mov", "a.avi", ".mov/"}) {
		_, ok := parse([]string{"--video", path})
		testing.expectf(t, !ok, "%q", path)
	}
}

// --focus ignores ASCII case only: full width letters are different titles.
@(test)
focus_ignores_ascii_case :: proc(t: ^testing.T) {
	testing.expect(t, equal_ascii_fold("rEaDeR", "Reader"))
	testing.expect(t, !equal_ascii_fold("ＲＥＡＤＥＲ", "Reader"))
	testing.expect(t, !equal_ascii_fold("Reader ", "Reader"))
	for spelled in ([]string{"CANVAS", "Canvas", "cAnVaS"}) {
		opts, ok := parse([]string{"--focus", spelled})
		testing.expect(t, ok && opts.focus == "Draw")
	}
	wide, wide_ok := parse([]string{"--focus", "ＲＥＡＤＥＲ"})
	testing.expect(t, wide_ok && wide.focus == "ＲＥＡＤＥＲ")
}

@(test)
library_switch :: proc(t: ^testing.T) {
	opts, ok := parse({"--library", "one.jsonl", "--library", "two.jsonl", "file.md"})
	testing.expect(t, ok && opts.library_count == 2 && opts.path == "file.md")
	testing.expect_value(t, string(opts.libraries[0]), "one.jsonl")
	testing.expect_value(t, string(opts.libraries[1]), "two.jsonl")
	for bad in ([][]string{{"--library"}, {"--library", ""}, {"--library", "--vim"}, {"--library", "bad\x00file"}}) {
		_, accepted := parse(bad)
		testing.expect(t, !accepted)
	}
	args: [2 * len(opts.libraries) + 2]string
	for i in 0 ..< len(args) / 2 {
		args[2*i], args[2*i + 1] = "--library", "shapes.jsonl"
	}
	_, accepted := parse(args[:])
	testing.expect(t, !accepted)
}
