#+test
package workspace_options

import "core:testing"
import "core:fmt"
import "core:os"

@(test)
parse_workspace :: proc(t: ^testing.T) {
	defaults, valid := parse(nil)
	testing.expect(t, valid && defaults.mode == .Interactive && defaults.vim && defaults.path == "")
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
