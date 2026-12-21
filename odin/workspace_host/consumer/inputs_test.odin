#+test
#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:testing"
import hl "emaki:highlight"
import opt "./options"

// Writes `name` under a private directory and returns the Code pane seed for
// it. The text is copied because the pane seed aliases the scratch buffer.
@(private = "file")
seed_for :: proc(t: ^testing.T, name: string, body: string) -> (text: string, lang: hl.Language_Id, err: opt.Read_Error, ok: bool) {
	dir, dir_err := os.make_directory_temp("", "workspace-inputs-*", context.allocator)
	if !testing.expect(t, dir_err == nil) {return}
	defer delete(dir)
	defer os.remove(dir)
	path := fmt.aprintf("%s/%s", dir, name)
	defer delete(path)
	if !testing.expect(t, os.write_entire_file(path, transmute([]u8)body) == nil) {return}
	defer os.remove(path)
	scratch := make([]u8, opt.MAX_BYTES + 1)
	defer delete(scratch)
	specs, read_err := pane_inputs(opt.Options{path = path, vim = true}, scratch)
	err = read_err
	if err == .None {
		text = fmt.aprintf("%s", specs[0].code_text)
		lang = specs[0].language
	}
	return text, lang, err, true
}

@(test)
code_pane_language_follows_the_file_name :: proc(t: ^testing.T) {
	Case :: struct {
		name: string,
		want: hl.Language_Id,
	}
	cases := []Case{{"本文.RS", .Rust}, {"notes.Markdown", .Markdown}, {"a.json", .Json}, {"app.TSX", .TypeScript}, {"plain.txt", .PlainText}, {"noext", .PlainText}}
	for c in cases {
		text, lang, err, ok := seed_for(t, c.name, "x\n")
		if !ok {return}
		defer delete(text)
		testing.expect_value(t, err, opt.Read_Error.None)
		testing.expect_value(t, lang, c.want)
		testing.expect_value(t, text, "x\n")
	}
}

// Without a path the Rust demo used its welcome text and Rust. The Odin sample
// is the documented replacement. It is still highlighted as Rust, takes Vim
// from the options and seeds the five panes in order.
@(test)
default_seed_without_a_path_is_rust_sample_in_five_panes :: proc(t: ^testing.T) {
	specs, err := pane_inputs(opt.Options{vim = true}, nil)
	testing.expect_value(t, err, opt.Read_Error.None)
	testing.expect_value(t, specs[0].code_text, SAMPLE)
	testing.expect_value(t, specs[0].language, hl.Language_Id.Rust)
	testing.expect(t, specs[0].vim)
	titles := [5]string{"Code", "Document", "Rich", "Draw", "Diagram"}
	for title, index in titles {
		testing.expect_value(t, specs[index].title, title)
	}
	novim, novim_err := pane_inputs(opt.Options{}, nil)
	testing.expect_value(t, novim_err, opt.Read_Error.None)
	testing.expect(t, !novim[0].vim)
}

// The Rust demo fell back to its welcome text when the file was unreadable. The
// Odin consumer reports the failure before any window opens.
@(test)
unreadable_or_invalid_path_is_reported_not_replaced :: proc(t: ^testing.T) {
	scratch := make([]u8, opt.MAX_BYTES + 1)
	defer delete(scratch)
	_, missing := pane_inputs(opt.Options{path = "/nonexistent/workspace-host-source.rs"}, scratch)
	testing.expect_value(t, missing, opt.Read_Error.Read)
	_, small := pane_inputs(opt.Options{path = "/nonexistent/workspace-host-source.rs"}, nil)
	testing.expect_value(t, small, opt.Read_Error.Buffer)
	_, _, bad_err, ok := seed_for(t, "bad.rs", "\xff\xfe")
	if ok {
		testing.expect_value(t, bad_err, opt.Read_Error.Encoding)
	}
}
